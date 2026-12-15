"""Online orders: Zomato, Swiggy and WhatsApp orders waiting at the counter.

Flow: an order arrives (aggregator webhook, WhatsApp agent, or the demo
buttons) with status "new". A counter accepts it, which creates a normal
takeaway order on that device and prints the KOT; then "ready" and
"picked_up". Accepting is atomic, so two counters never both take an order.

Bill numbers stay with the devices: the server never creates bills here.
"""
from __future__ import annotations

import json
import random
import uuid
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from . import agent, config
from .auth import Principal, get_principal, require_owner
from .billmath import LineIn, compute_bill
from .db import transaction
from .util import iso, jsonable, now_utc, parse_uuid

router = APIRouter(prefix="/api/v1")

CHANNELS = ("zomato", "swiggy", "whatsapp")
COLS = """id::text, outlet_id::text, channel, external_id, customer_name, customer_phone, address, fulfilment,
          items, note, subtotal_paise, total_paise, paid_online, status, reject_reason, order_id::text,
          accepted_device::text, is_demo, timeline, created_at, updated_at"""

# action -> (statuses it may start from, new status)
ACTIONS = {
    "accept": (("new",), "accepted"),
    "reject": (("new",), "rejected"),
    "ready": (("accepted",), "ready"),
    "picked_up": (("accepted", "ready"), "picked_up"),
}

# What the customer sees on WhatsApp when the counter moves the order on.
WA_MESSAGES = {
    "accepted": "✅ Order *{ref}* confirm ho gaya! Kitchen mein ban raha hai, lagbhag 20 minute.\n"
                "Your order is confirmed and being prepared (about 20 min).",
    "ready": "🍽️ Order *{ref}* taiyar hai! Counter se le lijiye.\nYour order is ready for pickup.",
    "picked_up": "🙏 Dhanyavaad! Order *{ref}* aapko mil gaya. Phir padhaariye!",
    "rejected": "😔 Maaf kijiye, order *{ref}* abhi nahi le paayenge ({reason}). Kripya restaurant ko call karein.",
}

# What the aggregator would be told (shown on the demo board).
AGGREGATOR_NOTES = {
    "accepted": "Accepted, food ready in 20 min (sent to {app})",
    "ready": "Marked ready; {app} rider {rider} is on the way",
    "picked_up": "Picked up by {app} rider {rider}",
    "rejected": "Rejected: {reason} ({app} refunds the customer)",
}
RIDERS = ["Ramesh", "Suresh", "Imran", "Mahendra", "Deepak", "Govind"]


def _out(r: Dict[str, Any]) -> Dict[str, Any]:
    return jsonable(dict(r))


def _event(status: str, note: str = "") -> str:
    return json.dumps([{"at": iso(now_utc()), "status": status, "note": note}])


def demo_allowed(cur) -> bool:
    """Test orders and the WhatsApp simulator: the demo restaurant only,
    unless MARWAR_ONLINE_DEMO=all (every restaurant) or off."""
    mode = config.ONLINE_DEMO
    if mode == "all":
        return True
    if mode == "off":
        return False
    cur.execute("SELECT code FROM clients")
    row = cur.fetchone()
    return bool(row) and row["code"] == config.DEMO_CLIENT_CODE


def _require_demo(cur) -> None:
    if not demo_allowed(cur):
        raise HTTPException(403, "the online-order demo is switched off for this restaurant")


# ----------------------------------------------------------------- counter API

@router.get("/online-orders")
def list_orders(p: Principal = Depends(get_principal)):
    """Orders still to handle plus those finished in the last 12 hours,
    newest first. A counter sees its own outlet only."""
    with transaction(p.client_id) as cur:
        outlet = None
        if p.device_id:
            cur.execute("SELECT outlet_id::text FROM devices WHERE id = %s", (p.device_id,))
            row = cur.fetchone()
            outlet = row["outlet_id"] if row else None
        cur.execute(f"""SELECT {COLS} FROM online_orders
                        WHERE (%(o)s::uuid IS NULL OR outlet_id = %(o)s::uuid)
                          AND (status IN ('new', 'accepted', 'ready') OR updated_at > now() - interval '12 hours')
                        ORDER BY created_at DESC LIMIT 100""", {"o": outlet})
        rows = cur.fetchall()
        demo = demo_allowed(cur)
    return {"orders": [_out(r) for r in rows], "demo": demo, "server_time": iso(now_utc())}


class ActionIn(BaseModel):
    order_id: Optional[str] = None   # accept: the takeaway order the counter creates
    reason: Optional[str] = None     # reject


@router.post("/online-orders/{oid}/{action}")
def act(oid: str, action: str, body: ActionIn, p: Principal = Depends(get_principal)):
    if action not in ACTIONS:
        raise HTTPException(404, "unknown action")
    try:
        oid = parse_uuid(oid)
        order_id = parse_uuid(body.order_id) if body.order_id else None
    except ValueError:
        raise HTTPException(400, "ids must be UUIDs")
    if action == "accept" and (not p.device_id or not order_id):
        raise HTTPException(400, "a counter accepts an order and sends the order_id it created")
    reason = (body.reason or "").strip()
    if action == "reject" and not reason:
        raise HTTPException(400, "a reason is required to reject an order")
    allowed_from, new_status = ACTIONS[action]
    with transaction(p.client_id) as cur:
        cur.execute("SELECT channel, external_id, chat_id, status FROM online_orders WHERE id = %s FOR UPDATE",
                    (oid,))
        cur_row = cur.fetchone()
        if not cur_row:
            raise HTTPException(404, "online order not found")
        if cur_row["status"] not in allowed_from:
            raise HTTPException(409, f"order is already {cur_row['status']}")
        note = _status_note(cur_row["channel"], new_status, reason)
        cur.execute(f"""UPDATE online_orders
                        SET status = %(s)s, updated_at = now(),
                            order_id = coalesce(%(order)s::uuid, order_id),
                            accepted_device = CASE WHEN %(s)s = 'accepted' THEN %(dev)s::uuid ELSE accepted_device END,
                            reject_reason = CASE WHEN %(s)s = 'rejected' THEN %(reason)s ELSE reject_reason END,
                            timeline = timeline || %(ev)s::jsonb
                        WHERE id = %(id)s RETURNING {COLS}""",
                    {"s": new_status, "order": order_id, "dev": p.device_id, "reason": reason or None,
                     "ev": _event(new_status, note), "id": oid})
        row = cur.fetchone()
        if cur_row["channel"] == "whatsapp" and cur_row["chat_id"]:
            text = WA_MESSAGES[new_status].format(ref=cur_row["external_id"], reason=reason or "kitchen busy")
            agent.append_transcript(cur, cur_row["chat_id"], [{"from": "bot", "text": text}])
    return _out(row)


def _status_note(channel: str, status: str, reason: str) -> str:
    if channel == "whatsapp":
        return "Customer told on WhatsApp"
    app = channel.capitalize()
    return AGGREGATOR_NOTES[status].format(app=app, rider=random.choice(RIDERS), reason=reason)


# ----------------------------------------------------------------- creating orders

def create_order(cur, client_id: str, *, channel: str, external_id: str, lines: List[Dict[str, Any]],
                 customer_name: str = "", customer_phone: str = "", address: str = "",
                 fulfilment: str = "delivery", note: str = "", paid_online: bool = False,
                 chat_id: Optional[str] = None, is_demo: bool = False) -> Dict[str, Any]:
    """Stores a new online order. lines: [{item_id, qty, note}] — names, prices
    and GST come from the restaurant's own menu (inactive dishes refused)."""
    if channel not in CHANNELS:
        raise ValueError("unknown channel")
    if not lines:
        raise ValueError("an order needs at least one dish")
    cur.execute("""SELECT id::text, name, price_paise, tax_rate_bp, is_veg FROM items
                   WHERE active AND id = ANY(%s::uuid[])""", ([str(l["item_id"]) for l in lines],))
    menu = {r["id"]: r for r in cur.fetchall()}
    items = []
    for l in lines:
        m = menu.get(str(l["item_id"]))
        if not m:
            raise ValueError("a dish in the order is not on the menu")
        qty = int(l["qty"])
        if not 1 <= qty <= 50:
            raise ValueError("quantity must be between 1 and 50")
        items.append({"item_id": m["id"], "name": m["name"], "qty": qty, "unit_price_paise": m["price_paise"],
                      "tax_rate_bp": m["tax_rate_bp"], "is_veg": m["is_veg"], "note": (l.get("note") or "")[:80]})
    totals = compute_bill([LineIn(i["qty"], i["unit_price_paise"], i["tax_rate_bp"]) for i in items])
    cur.execute("SELECT id::text FROM outlets ORDER BY name, id LIMIT 1")
    outlet = cur.fetchone()
    if not outlet:
        raise ValueError("this restaurant has no outlet")
    oid = str(uuid.uuid4())
    received = {"whatsapp": "Order placed on WhatsApp"}.get(channel, f"Received from {channel.capitalize()}")
    cur.execute(f"""INSERT INTO online_orders (id, client_id, outlet_id, channel, external_id, customer_name,
                        customer_phone, address, fulfilment, items, note, subtotal_paise, total_paise, paid_online,
                        chat_id, is_demo, timeline)
                    VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s::jsonb, %s, %s, %s, %s, %s, %s, %s::jsonb)
                    RETURNING {COLS}""",
                (oid, client_id, outlet["id"], channel, external_id, customer_name, customer_phone, address,
                 fulfilment, json.dumps(items), note, totals.subtotal_paise, totals.total_paise, paid_online,
                 chat_id, is_demo, _event("new", received)))
    return _out(cur.fetchone())


# ----------------------------------------------------------------- demo

CUSTOMERS = ["Ankit Mehta", "Priya Bhati", "Sunil Choudhary", "Neha Rathore", "Vikas Purohit", "Kavita Joshi",
             "Rahul Soni", "Pooja Gehlot", "Manish Vyas", "Sneha Kachhwaha"]
AREAS = ["Shastri Nagar", "Sardarpura 3rd C Road", "Ratanada", "Paota C Road", "Chopasni Housing Board",
         "Pal Road", "Basni", "Mandore Road"]
NOTES = ["", "", "", "Less spicy please", "Send cutlery", "Extra onion and lemon", "No garlic"]


class DemoOrderIn(BaseModel):
    channel: str


@router.post("/demo/online-orders")
def demo_order(body: DemoOrderIn, p: Principal = Depends(require_owner)):
    """A realistic test order, as if Zomato or Swiggy had sent it."""
    if body.channel not in ("zomato", "swiggy"):
        raise HTTPException(400, "channel must be zomato or swiggy")
    rnd = random.Random()
    with transaction(p.client_id) as cur:
        _require_demo(cur)
        cur.execute("SELECT id::text FROM items WHERE active ORDER BY sort_order, name")
        ids = [r["id"] for r in cur.fetchall()]
        if not ids:
            raise HTTPException(400, "the menu has no dishes yet")
        picks = rnd.sample(ids, k=min(len(ids), rnd.randint(2, 4)))
        lines = [{"item_id": i, "qty": rnd.choice([1, 1, 1, 2, 2, 3]), "note": ""} for i in picks]
        prefix = {"zomato": "ZO", "swiggy": "SW"}[body.channel]
        name = rnd.choice(CUSTOMERS)
        try:
            order = create_order(
                cur, p.client_id, channel=body.channel, external_id=f"{prefix}-{rnd.randint(100000, 999999)}",
                lines=lines, customer_name=name, customer_phone=f"+91 9{rnd.randint(1, 9)}xxx xx{rnd.randint(100, 999)}",
                address=f"{rnd.randint(1, 120)}, {rnd.choice(AREAS)}, Jodhpur", fulfilment="delivery",
                note=rnd.choice(NOTES), paid_online=True, is_demo=True)
        except ValueError as e:
            raise HTTPException(400, str(e))
    return order


class ChatIn(BaseModel):
    text: str


def _kind(kind: str) -> str:
    if kind not in ("customer", "owner"):
        raise HTTPException(404, "chat must be customer or owner")
    return kind


@router.get("/demo/whatsapp/{kind}")
def demo_chat(kind: str, p: Principal = Depends(require_owner)):
    _kind(kind)
    with transaction(p.client_id) as cur:
        _require_demo(cur)
        chat = agent.load_chat(cur, agent.demo_chat_id(kind), kind)
    return {"transcript": chat["transcript"], "ai": agent.ai_enabled(), "model": agent.MODEL if agent.ai_enabled() else None}


@router.post("/demo/whatsapp/{kind}")
def demo_chat_send(kind: str, body: ChatIn, p: Principal = Depends(require_owner)):
    """A WhatsApp message from the simulated phone. The same agent would answer
    a real WhatsApp number; only the delivery differs."""
    _kind(kind)
    text = body.text.strip()
    if not text:
        raise HTTPException(400, "empty message")
    if len(text) > 1000:
        raise HTTPException(400, "message too long")
    with transaction(p.client_id) as cur:
        _require_demo(cur)
    replies = agent.handle_message(p, agent.demo_chat_id(kind), kind, text)
    return {"replies": replies, "ai": agent.ai_enabled()}


@router.post("/demo/whatsapp/{kind}/reset")
def demo_chat_reset(kind: str, p: Principal = Depends(require_owner)):
    _kind(kind)
    with transaction(p.client_id) as cur:
        _require_demo(cur)
        cur.execute("""UPDATE wa_chats SET transcript = '[]', history = '[]', cart = '[]', updated_at = now()
                       WHERE chat_id = %s""", (agent.demo_chat_id(kind),))
    return {"ok": True}
