"""WhatsApp agents.

- customer: takes food orders in Hindi, Hinglish or English from the menu
  and places them as online orders for the counter to accept.
- owner: answers the owner's questions about sales, staff, discounts and
  online orders, from read-only reports.

With ANTHROPIC_API_KEY set, Claude runs the conversation and calls the tools
below. Without it (or if the API fails) a simple keyword engine answers
instead, using the same tools, so the demo always works.

The agents only read the menu and reports and create online orders; they
never touch bills, payments or the audit log.
"""
from __future__ import annotations

import difflib
import json
import logging
import os
import re
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Tuple

from .auth import Principal
from .billmath import LineIn, compute_bill
from .db import transaction
from .util import iso, now_utc, today_ist

try:  # optional: the server runs without the SDK, in simple mode
    import anthropic
except ImportError:  # pragma: no cover
    anthropic = None

log = logging.getLogger("marwar.agent")

MODEL = os.environ.get("MARWAR_AI_MODEL", "claude-opus-5-5")
MAX_HISTORY = 60          # messages; then a fresh conversation starts (the cart is kept)
MAX_STEPS = 8             # model calls per customer message

_client = None


def ai_enabled() -> bool:
    if anthropic is None or os.environ.get("MARWAR_AI", "").lower() == "off":
        return False
    return bool(os.environ.get("ANTHROPIC_API_KEY") or os.environ.get("ANTHROPIC_AUTH_TOKEN"))


def _claude():
    global _client
    if _client is None:
        _client = anthropic.Anthropic(timeout=60, max_retries=2)
    return _client


def demo_chat_id(kind: str) -> str:
    return f"demo-{kind}"


# ----------------------------------------------------------------- storage

def load_chat(cur, chat_id: str, kind: str) -> Dict[str, Any]:
    cur.execute("""INSERT INTO wa_chats (client_id, chat_id, kind) VALUES (current_client(), %s, %s)
                   ON CONFLICT (client_id, chat_id) DO NOTHING""", (chat_id, kind))
    cur.execute("SELECT transcript, history, cart, updated_at FROM wa_chats WHERE chat_id = %s", (chat_id,))
    return dict(cur.fetchone())


def append_transcript(cur, chat_id: str, messages: List[Dict[str, str]]) -> None:
    at = iso(now_utc())
    cur.execute("UPDATE wa_chats SET transcript = transcript || %s::jsonb, updated_at = now() WHERE chat_id = %s",
                (json.dumps([{**m, "at": at} for m in messages]), chat_id))


# ----------------------------------------------------------------- formatting

def rupees(paise: int) -> str:
    """₹1,23,456 (Indian grouping); paise shown only when not whole rupees."""
    neg, paise = paise < 0, abs(int(paise))
    r, p = divmod(paise, 100)
    s = str(r)
    if len(s) > 3:
        head, tail = s[:-3], s[-3:]
        head = re.sub(r"(\d)(?=(\d\d)+$)", r"\1,", head)
        s = f"{head},{tail}"
    return f"{'-' if neg else ''}₹{s}" + (f".{p:02d}" if p else "")


# ----------------------------------------------------------------- restaurant context

def _restaurant(cur) -> Dict[str, Any]:
    cur.execute("SELECT name FROM clients")
    client = cur.fetchone()
    cur.execute("SELECT name, address, phone FROM outlets ORDER BY name, id LIMIT 1")
    outlet = cur.fetchone() or {}
    cur.execute("""SELECT i.id::text, i.name, coalesce(i.name_hi, '') AS name_hi, i.price_paise, i.tax_rate_bp,
                          i.is_veg, coalesce(c.name, '') AS category
                   FROM items i LEFT JOIN categories c ON c.id = i.category_id
                   WHERE i.active AND (c.id IS NULL OR c.active)
                   ORDER BY c.sort_order, c.name, i.sort_order, i.name""")
    return {"name": outlet.get("name") or (client or {}).get("name", "Restaurant"),
            "address": outlet.get("address") or "", "phone": outlet.get("phone") or "",
            "menu": [dict(r) for r in cur.fetchall()]}


def _menu_text(menu: List[Dict[str, Any]]) -> str:
    lines, cat = [], None
    for m in menu:
        if m["category"] != cat:
            cat = m["category"]
            lines.append(f"\n{cat or 'Other'}:")
        hi = f" / {m['name_hi']}" if m["name_hi"] else ""
        veg = "veg" if m["is_veg"] else "non-veg"
        lines.append(f"- [{m['id']}] {m['name']}{hi}: {rupees(m['price_paise'])} ({veg})")
    return "\n".join(lines).strip()


# ----------------------------------------------------------------- customer tools

def _cart_view(cart: List[Dict[str, Any]]) -> Dict[str, Any]:
    if not cart:
        return {"items": [], "total": rupees(0), "total_paise": 0, "empty": True}
    t = compute_bill([LineIn(c["qty"], c["unit_price_paise"], c["tax_rate_bp"]) for c in cart])
    return {"items": [{"item_id": c["item_id"], "name": c["name"], "qty": c["qty"],
                       "amount": rupees(c["qty"] * c["unit_price_paise"]), "note": c.get("note", "")} for c in cart],
            "subtotal": rupees(t.subtotal_paise), "gst": rupees(t.cgst_paise + t.sgst_paise),
            "total": rupees(t.total_paise), "total_paise": t.total_paise, "empty": False}


def cart_update(cart: List[Dict[str, Any]], menu: List[Dict[str, Any]], changes: List[Dict[str, Any]],
                *, add: bool = False) -> List[Dict[str, Any]]:
    """Sets (or with add=True, adds to) the quantity of each dish; 0 removes it."""
    by_id = {m["id"]: m for m in menu}
    cart = [dict(c) for c in cart]
    for ch in changes:
        m = by_id.get(str(ch.get("item_id")))
        if not m:
            raise ValueError(f"item_id {ch.get('item_id')!r} is not on the menu")
        qty = int(ch.get("qty", 0))
        if qty < 0 or qty > 50:
            raise ValueError("qty must be between 0 and 50")
        line = next((c for c in cart if c["item_id"] == m["id"]), None)
        if line:
            line["qty"] = line["qty"] + qty if add else qty
            if ch.get("note"):
                line["note"] = str(ch["note"])[:80]
        elif qty:
            cart.append({"item_id": m["id"], "name": m["name"], "qty": qty, "unit_price_paise": m["price_paise"],
                         "tax_rate_bp": m["tax_rate_bp"], "note": str(ch.get("note") or "")[:80]})
    return [c for c in cart if c["qty"] > 0]


def place_order(p: Principal, chat_id: str, cart: List[Dict[str, Any]], *, customer_name: str,
                fulfilment: str, address: str) -> Dict[str, Any]:
    from .online import create_order  # circular import at module load
    if not cart:
        raise ValueError("the cart is empty")
    if fulfilment not in ("pickup", "delivery"):
        raise ValueError("fulfilment must be pickup or delivery")
    if fulfilment == "delivery" and not address.strip():
        raise ValueError("a delivery order needs the address")
    with transaction(p.client_id) as cur:
        cur.execute("SELECT count(*) AS n FROM online_orders WHERE channel = 'whatsapp'")
        ref = f"WA-{1001 + cur.fetchone()['n']}"
        order = create_order(cur, p.client_id, channel="whatsapp", external_id=ref,
                             lines=[{"item_id": c["item_id"], "qty": c["qty"], "note": c.get("note", "")} for c in cart],
                             customer_name=customer_name.strip()[:60] or "WhatsApp customer",
                             customer_phone="+91 98290 xxxxx" if chat_id.startswith("demo-") else chat_id,
                             address=address.strip()[:200], fulfilment=fulfilment, paid_online=False,
                             chat_id=chat_id, is_demo=chat_id.startswith("demo-"))
    return {"order_ref": order["external_id"], "total": rupees(order["total_paise"]), "status": "sent to the restaurant",
            "pay": "cash or UPI at pickup/delivery"}


def order_status(p: Principal, chat_id: str) -> Dict[str, Any]:
    with transaction(p.client_id) as cur:
        cur.execute("""SELECT external_id, status, total_paise, created_at FROM online_orders
                       WHERE chat_id = %s ORDER BY created_at DESC LIMIT 1""", (chat_id,))
        r = cur.fetchone()
    if not r:
        return {"order": None}
    return {"order_ref": r["external_id"], "status": r["status"], "total": rupees(r["total_paise"])}


# ----------------------------------------------------------------- owner tools (read-only)

def _day(s: Optional[str], default: date) -> date:
    try:
        return date.fromisoformat(s) if s else default
    except ValueError:
        raise ValueError("dates must look like 2026-12-11")


def sales_report(p: Principal, date_from: Optional[str], date_to: Optional[str]) -> Dict[str, Any]:
    from .reports import summary
    today = today_ist()
    dt = _day(date_to, today)
    df = _day(date_from, dt)
    r = summary(date_from=df, date_to=dt, outlet_id=None, p=p)
    k = r["kpis"]
    prev = r["previous"]["kpis"]
    return {
        "period": f"{df} to {dt}",
        "net_sales": rupees(k["net_sales_paise"]), "total_with_gst": rupees(k["total_paise"]),
        "bills": k["bills"], "average_bill": rupees(k["avg_bill_paise"]), "covers": k["covers"],
        "discounts": rupees(k["discount_paise"]), "discounted_bills": k["discounted_bills"],
        "voided_bills": k["void_count"], "voided_amount": rupees(k["void_amount_paise"]),
        "previous_period": {"period": f"{r['previous']['date_from']} to {r['previous']['date_to']}",
                            "net_sales": rupees(prev["net_sales_paise"]), "bills": prev["bills"]},
        "payments": {x["method"]: rupees(x["amount_paise"]) for x in r["payments"]},
        "top_dishes": [{"name": i["name"], "qty": i["qty"], "net_sales": rupees(i["net_sales_paise"])}
                       for i in r["top_items"][:5]],
        "staff": [{"name": s["name"], "bills": s["bills"], "net_sales": rupees(s["net_sales_paise"]),
                   "discounts": rupees(s["discount_paise"]), "discounted_bills": s["discounted_bills"]}
                  for s in r["staff"]],
        "order_types": {o["order_type"]: rupees(o["net_sales_paise"]) for o in r["order_types"]},
    }


def online_report(p: Principal, date_from: Optional[str], date_to: Optional[str]) -> Dict[str, Any]:
    from .util import ist_day_bounds
    today = today_ist()
    dt = _day(date_to, today)
    df = _day(date_from, dt)
    with transaction(p.client_id) as cur:
        cur.execute("""SELECT channel, status, count(*) AS n, coalesce(sum(total_paise), 0)::bigint AS value
                       FROM online_orders WHERE created_at >= %s AND created_at < %s
                       GROUP BY channel, status ORDER BY channel, status""",
                    (ist_day_bounds(df)[0], ist_day_bounds(dt)[1]))
        rows = cur.fetchall()
    out: Dict[str, Any] = {}
    for r in rows:
        out.setdefault(r["channel"], {})[r["status"]] = {"orders": r["n"], "value": rupees(r["value"])}
    return {"period": f"{df} to {dt}", "by_channel": out}


def running_orders(p: Principal) -> Dict[str, Any]:
    with transaction(p.client_id) as cur:
        cur.execute("""SELECT o.order_type, coalesce(t.name, 'Takeaway') AS place, o.opened_at,
                              coalesce(sum(l.qty * l.unit_price_paise) FILTER (WHERE l.status = 'active'), 0)::bigint AS value
                       FROM orders o LEFT JOIN restaurant_tables t ON t.id = o.table_id
                       LEFT JOIN order_lines l ON l.order_id = o.id
                       WHERE o.status = 'open' GROUP BY o.id, t.name ORDER BY o.opened_at""")
        rows = cur.fetchall()
    return {"open_orders": len(rows), "value_before_gst": rupees(sum(r["value"] for r in rows)),
            "orders": [{"where": r["place"], "value": rupees(r["value"]), "since": iso(r["opened_at"])} for r in rows]}


# ----------------------------------------------------------------- Claude

def _tool(name: str, description: str, properties: Dict[str, Any]) -> Dict[str, Any]:
    return {"name": name, "description": description, "strict": True,
            "input_schema": {"type": "object", "properties": properties, "required": list(properties),
                             "additionalProperties": False}}


CUSTOMER_TOOLS = [
    _tool("update_cart",
          "Set the quantity of one or more dishes in the customer's cart (qty 0 removes the dish). "
          "Use the item_id in square brackets from the menu. Returns the whole cart with the total including GST.",
          {"items": {"type": "array", "items": {
              "type": "object", "additionalProperties": False, "required": ["item_id", "qty", "note"],
              "properties": {"item_id": {"type": "string"}, "qty": {"type": "integer"},
                             "note": {"type": "string", "description": "Cooking note, e.g. 'less spicy'; empty if none"}}}}}),
    _tool("view_cart", "Show the customer's current cart and total.", {}),
    _tool("place_order",
          "Send the cart to the restaurant as an order. Only call after the customer has clearly confirmed "
          "the dishes, the total, their name and pickup or delivery.",
          {"customer_name": {"type": "string"},
           "fulfilment": {"type": "string", "enum": ["pickup", "delivery"]},
           "address": {"type": "string", "description": "Delivery address; empty for pickup"}}),
    _tool("order_status", "Status of the customer's latest order.", {}),
]

OWNER_TOOLS = [
    _tool("sales_report",
          "Sales for a date range (inclusive, Asia/Kolkata days): net sales, bills, average bill, discounts, voids, "
          "payment split, top dishes, sales per staff member, and the previous period of the same length.",
          {"date_from": {"type": "string", "description": "YYYY-MM-DD"},
           "date_to": {"type": "string", "description": "YYYY-MM-DD"}}),
    _tool("online_orders_report", "Zomato, Swiggy and WhatsApp orders in a date range, by channel and status.",
          {"date_from": {"type": "string", "description": "YYYY-MM-DD"},
           "date_to": {"type": "string", "description": "YYYY-MM-DD"}}),
    _tool("running_orders", "Tables and takeaway orders open right now, with their value.", {}),
]


def _customer_system(r: Dict[str, Any]) -> str:
    return f"""You are the WhatsApp ordering assistant of {r['name']}{', ' + r['address'] if r['address'] else ''}.
Customers write in Hindi, Hinglish or English. Reply in the language and script they use. Keep replies short like a WhatsApp chat: plain sentences and simple lists, *bold* for dish names and totals, no headings or tables.

How to take an order:
- Only sell dishes from the menu below, at the menu prices. Never invent dishes, prices, offers or discounts.
- Use update_cart for every change to the order, then tell the customer the cart and the total (including GST) from the tool result.
- When a request is unclear (a dish not on the menu, an unclear quantity), ask or suggest the closest dishes.
- Before placing the order, confirm the dishes, the total, the customer's name, and pickup or delivery (with the address for delivery). Call place_order only after the customer clearly says yes.
- Payment is cash or UPI at pickup or delivery. The restaurant confirms the order on WhatsApp, usually within a few minutes; food takes about 20 minutes after that.
- For anything unrelated to ordering food from this restaurant, politely bring the chat back to the menu.

Menu (item_id in square brackets):
{_menu_text(r['menu'])}"""


def _owner_system(r: Dict[str, Any]) -> str:
    return f"""You are Munim, the business assistant of the owner of {r['name']}, on WhatsApp.
Answer questions about sales, dishes, staff, discounts, voided bills, payments, running tables and online orders (Zomato, Swiggy, WhatsApp) using the tools. Reply in the owner's language and script (Hindi, Hinglish or English).
- Use only numbers from tool results; never guess. If a tool cannot answer, say so.
- Keep it short for a phone screen: the answer first, then two or three supporting facts. *Bold* the key numbers. No tables.
- When something looks unusual (many discounts or voids by one person, a big drop against the previous period), point it out in one line.
- Dates are Asia/Kolkata. "Aaj" is today, "kal" usually yesterday, "is hafte" the last 7 days."""


def _today_note() -> str:
    t = today_ist()
    return f"Today is {t.isoformat()} ({t.strftime('%A')})."


def _dump(block) -> Dict[str, Any]:
    return block.model_dump(mode="json", by_alias=True, exclude_none=True)


def _run_claude(kind: str, r: Dict[str, Any], history: List[Dict[str, Any]], text: str,
                run_tool) -> Tuple[List[str], List[Dict[str, Any]]]:
    system = _customer_system(r) if kind == "customer" else _owner_system(r)
    tools = CUSTOMER_TOOLS if kind == "customer" else OWNER_TOOLS
    messages = list(history)
    # the date changes daily, so it goes with the message, not the cached system prompt
    messages.append({"role": "user", "content": text if kind == "customer" else f"{text}\n\n({_today_note()})"})
    for _ in range(MAX_STEPS):
        resp = _claude().beta.messages.create(
            model=MODEL, max_tokens=4000, system=system, tools=tools, messages=messages,
            output_config={"effort": "low" if kind == "customer" else "medium"},
            cache_control={"type": "ephemeral"},
            betas=["server-side-fallback-2026-07-01"], fallbacks="default",
        )
        messages.append({"role": "assistant", "content": [_dump(b) for b in resp.content]})
        if resp.stop_reason == "refusal":
            return ["Maaf kijiye, is par madad nahi kar sakte. / Sorry, I can't help with that."], messages
        if resp.stop_reason == "pause_turn":
            continue
        uses = [b for b in resp.content if b.type == "tool_use"]
        if not uses:
            replies = [b.text.strip() for b in resp.content if b.type == "text" and b.text.strip()]
            return replies or ["🙂"], messages
        results = []
        for u in uses:
            try:
                out, is_error = json.dumps(run_tool(u.name, u.input), ensure_ascii=False), False
            except ValueError as e:
                out, is_error = f"Error: {e}", True
            results.append({"type": "tool_result", "tool_use_id": u.id, "content": out, "is_error": is_error})
        messages.append({"role": "user", "content": results})
    return ["Ek minute, thodi der mein dobara likhiye. / Please try again in a moment."], messages


# ----------------------------------------------------------------- simple engine (no AI)

QTY_WORDS = {"ek": 1, "one": 1, "do": 2, "two": 2, "teen": 3, "three": 3, "char": 4, "chaar": 4, "four": 4,
             "paanch": 5, "panch": 5, "five": 5, "chhe": 6, "six": 6, "half": 1, "aadha": 1}
GREETING = re.compile(r"\b(hi|hello|hey|namaste|namaskar|menu|list|kya hai|kya milega|khana)\b")
CONFIRM = re.compile(r"\b(haan|haa|han|ha|yes|yep|confirm|done|ok|okay|theek|thik|order kar|place|bhej)\b")
REMOVE = re.compile(r"\b(hatao|hata do|remove|cancel|nahi chahiye|mat)\b")


def _norm(s: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"[^\wऀ-ॿ ]+", " ", s.lower())).strip()


def match_items(text: str, menu: List[Dict[str, Any]]) -> List[Tuple[Dict[str, Any], int]]:
    """'2 dal baati aur ek chaas' -> [(Dal Baati…, 2), (Chaas, 1)]."""
    found: List[Tuple[Dict[str, Any], int]] = []
    for seg in re.split(r",|\+|&|\n|\baur\b|\band\b|\bphir\b|\bwith\b", text.lower()):
        seg = _norm(seg)
        if not seg:
            continue
        qty, words = 1, []
        for w in seg.split():
            if w.isdigit() and 0 < int(w) <= 50:
                qty = int(w)
            elif w in QTY_WORDS and not words:  # "do chaas" is two; "chaas de do" is not
                qty = QTY_WORDS[w]
            elif w not in ("plate", "plates", "glass", "x", "chahiye", "dena", "do", "de", "please", "pls", "bhi"):
                words.append(w)
        rest = " ".join(words)
        if len(rest) < 3:
            continue
        best, score = None, 0.0
        for m in menu:
            for name in (_norm(m["name"]), _norm(m["name_hi"])):
                if not name:
                    continue
                nw = name.split()
                cover = sum(1 for w in nw if w in rest.split()) / len(nw)
                hit = sum(1 for w in rest.split() if w in nw) / max(1, len(rest.split()))
                s = max(difflib.SequenceMatcher(None, rest, name).ratio(), (cover + hit) / 2)
                if s > score:
                    best, score = m, s
        if best and score >= 0.6:
            found.append((best, qty))
    return found


def _cart_text(view: Dict[str, Any]) -> str:
    if view["empty"]:
        return "Cart khaali hai. *menu* likhiye. / Your cart is empty."
    lines = [f"• {i['qty']} × *{i['name']}*: {i['amount']}" for i in view["items"]]
    return "\n".join(["🛒 Aapka order:", *lines, f"GST: {view['gst']}", f"*Total: {view['total']}*"])


def _simple_customer(r, cart, text, p, chat_id) -> Tuple[List[str], List[Dict[str, Any]]]:
    t = _norm(text)
    menu = r["menu"]
    items = match_items(text, menu)
    if items:
        changes = [{"item_id": m["id"], "qty": 0 if REMOVE.search(t) else q} for m, q in items]
        cart = cart_update(cart, menu, changes, add=not REMOVE.search(t))
        return [_cart_text(_cart_view(cart)) + "\n\nAur kuch? Order bhejne ke liye *haan* likhiye."], cart
    if cart and CONFIRM.search(t):
        placed = place_order(p, chat_id, cart, customer_name="WhatsApp customer", fulfilment="pickup", address="")
        return [f"🎉 Order *{placed['order_ref']}* restaurant ko bhej diya! Total *{placed['total']}* "
                f"(pickup par cash/UPI).\nRestaurant confirm karte hi yahan message aayega."], []
    if "status" in t:
        s = order_status(p, chat_id)
        return [f"Order *{s['order_ref']}*: {s['status']}" if s.get("order_ref") else "Abhi koi order nahi hai."], cart
    if re.search(r"\b(cart|total|bill)\b", t):
        return [_cart_text(_cart_view(cart))], cart
    if GREETING.search(t) or not cart:
        lines, cat = [f"🙏 Namaste! *{r['name']}* mein swagat hai.", ""], None
        for m in menu[:40]:
            if m["category"] != cat:
                cat = m["category"]
                lines.append(f"*{cat}*")
            lines.append(f"• {m['name']}: {rupees(m['price_paise'])}")
        lines += ["", "Order ke liye likhiye, jaise: *2 dal baati, 1 chaas*"]
        return ["\n".join(lines)], cart
    return ["Samjha nahi 🙂 Dish ka naam aur quantity likhiye, jaise *2 dal baati*. "
            "Order bhejne ke liye *haan*."], cart


def _simple_owner(text, p) -> List[str]:
    t = _norm(text)
    today = today_ist()
    if re.search(r"\b(kal|yesterday)\b", t):
        df = dt = today - timedelta(days=1)
        label = "Kal"
    elif re.search(r"\b(week|hafte|hafta|7)\b", t):
        df, dt, label = today - timedelta(days=6), today, "Pichhle 7 din"
    elif re.search(r"\b(month|mahine|mahina|30)\b", t):
        df, dt, label = today - timedelta(days=29), today, "Pichhle 30 din"
    else:
        df = dt = today
        label = "Aaj"
    if re.search(r"\b(online|zomato|swiggy|whatsapp)\b", t):
        rep = online_report(p, df.isoformat(), dt.isoformat())["by_channel"]
        if not rep:
            return [f"{label}: koi online order nahi."]
        lines = [f"📦 {label} ke online orders:"]
        for ch, st in rep.items():
            parts = ", ".join(f"{k} {v['orders']}" for k, v in st.items())
            lines.append(f"• *{ch.capitalize()}*: {parts}")
        return ["\n".join(lines)]
    if re.search(r"\b(table|running|chal|open)\b", t):
        ro = running_orders(p)
        return [f"🍽️ Abhi *{ro['open_orders']}* order chal rahe hain, kul {ro['value_before_gst']} (GST se pehle)."]
    s = sales_report(p, df.isoformat(), dt.isoformat())
    top = ", ".join(f"{d['name']} ({d['qty']})" for d in s["top_dishes"][:3]) or "-"
    pay = ", ".join(f"{k.upper()} {v}" for k, v in s["payments"].items())
    return [f"📊 *{label}* ({s['period']}):\n"
            f"• Net sale: *{s['net_sales']}* ({s['bills']} bills, avg {s['average_bill']})\n"
            f"• Pichhli baar: {s['previous_period']['net_sales']}\n"
            f"• Payment: {pay}\n"
            f"• Top: {top}\n"
            f"• Discount: {s['discounts']} ({s['discounted_bills']} bills), Void: {s['voided_bills']} ({s['voided_amount']})"]


# ----------------------------------------------------------------- entry point

def handle_message(p: Principal, chat_id: str, kind: str, text: str) -> List[str]:
    """Handles one incoming WhatsApp message and returns the replies.
    The conversation (and the customer's cart) is stored in wa_chats."""
    with transaction(p.client_id) as cur:
        chat = load_chat(cur, chat_id, kind)
        append_transcript(cur, chat_id, [{"from": "customer" if kind == "customer" else "owner", "text": text}])
        r = _restaurant(cur)
    history = chat["history"] if len(chat["history"]) < MAX_HISTORY else []
    state = {"cart": list(chat["cart"])}

    def run_tool(name: str, args: Dict[str, Any]) -> Dict[str, Any]:
        if name == "update_cart":
            state["cart"] = cart_update(state["cart"], r["menu"], args.get("items") or [])
            return _cart_view(state["cart"])
        if name == "view_cart":
            return _cart_view(state["cart"])
        if name == "place_order":
            res = place_order(p, chat_id, state["cart"], customer_name=args.get("customer_name", ""),
                              fulfilment=args.get("fulfilment", "pickup"), address=args.get("address", ""))
            state["cart"] = []
            return res
        if name == "order_status":
            return order_status(p, chat_id)
        if name == "sales_report":
            return sales_report(p, args.get("date_from"), args.get("date_to"))
        if name == "online_orders_report":
            return online_report(p, args.get("date_from"), args.get("date_to"))
        if name == "running_orders":
            return running_orders(p)
        raise ValueError(f"unknown tool {name}")

    replies: List[str] = []
    if ai_enabled():
        try:
            replies, history = _run_claude(kind, r, history, text, run_tool)
        except Exception:  # noqa: BLE001 - the chat must answer even when the API fails
            log.exception("Claude call failed; answering with the simple engine")
            replies = []
    if not replies:
        if kind == "customer":
            replies, state["cart"] = _simple_customer(r, state["cart"], text, p, chat_id)
        else:
            replies = _simple_owner(text, p)
    with transaction(p.client_id) as cur:
        append_transcript(cur, chat_id, [{"from": "bot", "text": t} for t in replies])
        cur.execute("UPDATE wa_chats SET history = %s::jsonb, cart = %s::jsonb, updated_at = now() WHERE chat_id = %s",
                    (json.dumps(history, ensure_ascii=False), json.dumps(state["cart"]), chat_id))
    return replies
