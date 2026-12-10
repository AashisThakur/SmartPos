#!/usr/bin/env python3
"""Create / reset the Marwar POS schema and load demo data.

    python seed.py --reset                    # drop & recreate schema "pos", load shared/seed.json
    python seed.py --reset --demo-days 45     # ... plus 45 days of realistic history
    python seed.py --db marwar_pos_test --reset

Only objects inside the dedicated schema "pos" of the target database are
dropped. The cluster role "marwar_app" is created if missing and never dropped.

All demo bills go through app.billmath (the same code that validates pushes),
bill numbers are gap-free per outlet + FY and drawn from bill_number_blocks,
and audit_log rows form a valid per-device hash chain.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import random
import sys
import uuid
from collections import defaultdict
from datetime import date, datetime, timedelta
from pathlib import Path

import psycopg2
import psycopg2.extras

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from app.billmath import LineIn, compute_bill, format_bill_number, fy_for  # noqa: E402
from app.util import IST, UTC, audit_hash, iso, pin_hash  # noqa: E402

SEED_JSON = HERE.parent / "shared" / "seed.json"
SCHEMA_SQL = HERE / "schema.sql"
NS = uuid.UUID("6f1c2a4e-8b7d-4c1e-9a55-3d2b1e0f7a10")


def did(*parts) -> str:
    """Deterministic demo UUID."""
    return str(uuid.uuid5(NS, "/".join(str(p) for p in parts)))


def connect(dsn: str):
    conn = psycopg2.connect(dsn, options="-c search_path=pos,public -c timezone=UTC",
                            application_name="marwar_seed")
    return conn


def reset_schema(conn) -> None:
    with conn.cursor() as cur:
        cur.execute("DROP SCHEMA IF EXISTS pos CASCADE")
        cur.execute("CREATE SCHEMA pos")
        cur.execute(SCHEMA_SQL.read_text())
        cur.execute("SELECT current_database()")
        db = cur.fetchone()[0]
        cur.execute(f'ALTER DATABASE "{db}" SET search_path TO pos, public')
    conn.commit()


def ensure_schema(conn) -> None:
    with conn.cursor() as cur:
        cur.execute("SELECT to_regclass('pos.bills')")
        exists = cur.fetchone()[0] is not None
    if not exists:
        reset_schema(conn)


def _ins(cur, table: str, rows: list, conflict: str = "ON CONFLICT (id) DO NOTHING") -> None:
    if not rows:
        return
    cols = list(rows[0].keys())
    psycopg2.extras.execute_values(
        cur, f"INSERT INTO {table} ({', '.join(cols)}) VALUES %s {conflict}",
        [tuple(r[c] for c in cols) for r in rows], page_size=1000)


# ---------------------------------------------------------------------------
# Master data
# ---------------------------------------------------------------------------
def load_seed_json(conn, path: Path = SEED_JSON) -> dict:
    data = json.loads(path.read_text())
    c = data["client"]
    with conn.cursor() as cur:
        _ins(cur, "clients", [{"id": c["id"], "name": c["name"], "code": c["code"], "enroll_key": c["enroll_key"]}])
        _ins(cur, "outlets", [{k: data["outlet"][k] for k in
                               ("id", "client_id", "name", "address", "gstin", "phone", "bill_prefix", "gst_rate_bp")}])
        _ins(cur, "users", [{"id": u["id"], "client_id": u["client_id"], "outlet_id": u.get("outlet_id"),
                             "name": u["name"], "role": u["role"], "pin_hash": pin_hash(u["id"], u["pin"]),
                             "active": u.get("active", True)} for u in data["users"]])
        _ins(cur, "devices", [{k: d[k] for k in ("id", "client_id", "outlet_id", "name", "platform")}
                              for d in data["devices"]])
        _ins(cur, "restaurant_tables", [{k: t[k] for k in ("id", "client_id", "outlet_id", "name", "area", "seats",
                                                             "sort_order", "active")} for t in data["restaurant_tables"]])
        _ins(cur, "categories", [{k: t[k] for k in ("id", "client_id", "name", "name_hi", "color", "sort_order",
                                                      "active")} for t in data["categories"]])
        _ins(cur, "items", [{k: t[k] for k in ("id", "client_id", "category_id", "name", "name_hi", "price_paise",
                                                 "tax_rate_bp", "is_veg", "active", "sort_order")} for t in data["items"]])
    conn.commit()
    return data


SHEKHAWATI = {
    "client": {"id": did("client", "SHEKHAWATI"), "name": "Shekhawati Haveli Kitchen", "code": "SHEKHAWATI",
               "enroll_key": "demo-5678"},
    "outlet": {"name": "Mandawa Haveli", "address": "Near Castle Gate, Mandawa, Jhunjhunu 333704",
               "gstin": "08PQRST5678K1Z2", "phone": "+91 1592 223 000", "bill_prefix": "SHK", "gst_rate_bp": 500},
    "users": [("Vikram", "owner", "5555"), ("Anita", "cashier", "6666"), ("Bhanwar", "captain", "7777")],
    "categories": [("Snacks", "नाश्ता", "#D9822B", "starter"), ("Mains", "मेन", "#9C2F2F", "main"),
                   ("Breads", "रोटी", "#C99A3B", "bread"), ("Drinks", "पेय", "#2E7DA6", "drink")],
    "items": [("Snacks", "Kachori Chaat", 7000, True), ("Snacks", "Bikaneri Bhujia Plate", 5000, True),
              ("Mains", "Shekhawati Thali", 42000, True), ("Mains", "Kadhi Pakoda", 18000, True),
              ("Mains", "Jungli Maas", 46000, False), ("Breads", "Bajra Roti", 3000, True),
              ("Breads", "Tandoori Roti", 2500, True), ("Drinks", "Kesar Lassi", 9000, True),
              ("Drinks", "Cutting Chai", 2500, True)],
    "tables": [("H1", "Courtyard", 4), ("H2", "Courtyard", 4), ("H3", "Diwan Khana", 6)],
}


def load_second_client(conn) -> dict:
    s = SHEKHAWATI
    cid = s["client"]["id"]
    oid = did("outlet", "SHEKHAWATI", 1)
    with conn.cursor() as cur:
        _ins(cur, "clients", [s["client"]])
        _ins(cur, "outlets", [{"id": oid, "client_id": cid, **s["outlet"]}])
        users = []
        for name, role, pin in s["users"]:
            uid = did("user", "SHEKHAWATI", name)
            users.append({"id": uid, "client_id": cid, "outlet_id": oid, "name": name, "role": role,
                          "pin_hash": pin_hash(uid, pin), "active": True})
        _ins(cur, "users", users)
        _ins(cur, "devices", [{"id": did("device", "SHEKHAWATI", 1), "client_id": cid, "outlet_id": oid,
                               "name": "Haveli Counter", "platform": "windows"}])
        _ins(cur, "restaurant_tables", [{"id": did("table", "SHEKHAWATI", n), "client_id": cid, "outlet_id": oid,
                                         "name": n, "area": a, "seats": seats, "sort_order": i + 1, "active": True}
                                        for i, (n, a, seats) in enumerate(s["tables"])])
        _ins(cur, "categories", [{"id": did("category", "SHEKHAWATI", n), "client_id": cid, "name": n, "name_hi": hi,
                                  "color": col, "sort_order": i + 1, "active": True}
                                 for i, (n, hi, col, _) in enumerate(s["categories"])])
        _ins(cur, "items", [{"id": did("item", "SHEKHAWATI", n), "client_id": cid,
                             "category_id": did("category", "SHEKHAWATI", cat), "name": n, "name_hi": None,
                             "price_paise": price, "tax_rate_bp": 500, "is_veg": veg, "active": True,
                             "sort_order": i + 1} for i, (cat, n, price, veg) in enumerate(s["items"])])
    conn.commit()
    return {"client_id": cid, "outlet_id": oid}


MARWAR_EXTRA_USERS = [("Pooja", "cashier", "5555"), ("Imran", "captain", "6666"), ("Kavita", "captain", "7777")]


def load_marwar_extras(conn, data: dict) -> None:
    """Extra demo staff and a captain tablet so the dashboard has several people/devices."""
    cid, oid = data["client"]["id"], data["outlet"]["id"]
    with conn.cursor() as cur:
        users = []
        for name, role, pin in MARWAR_EXTRA_USERS:
            uid = did("user", "MARWAR", name)
            users.append({"id": uid, "client_id": cid, "outlet_id": oid, "name": name, "role": role,
                          "pin_hash": pin_hash(uid, pin), "active": True})
        _ins(cur, "users", users)
        _ins(cur, "devices", [{"id": did("device", "MARWAR", "captain-tab"), "client_id": cid, "outlet_id": oid,
                               "name": "Captain Tab", "platform": "android"}])
    conn.commit()


# ---------------------------------------------------------------------------
# History generator
# ---------------------------------------------------------------------------
KIND_BY_CATEGORY = {"Starters": "starter", "Rajasthani Thali & Mains": "main", "Breads": "bread", "Rice": "rice",
                    "Sweets": "sweet", "Beverages": "drink"}
POPULARITY = {"Marwari Thali": 3.2, "Dal Baati Churma": 2.6, "Laal Maas": 2.2, "Gatte ki Sabzi": 1.5,
              "Ker Sangri": 1.2, "Paneer Butter Masala": 1.7, "Safed Maas": 0.8, "Bajre ki Roti": 1.6,
              "Missi Roti": 1.2, "Butter Naan": 2.0, "Tandoori Roti": 2.3, "Mirchi Vada": 2.0,
              "Pyaaz Kachori": 2.6, "Mawa Kachori": 1.0, "Paneer Tikka": 1.5, "Chicken Seekh Kebab": 1.2,
              "Jeera Rice": 1.5, "Veg Pulao": 1.0, "Mutton Biryani": 1.6, "Ghewar": 1.3, "Moong Dal Halwa": 1.5,
              "Malpua with Rabdi": 1.0, "Masala Chaas": 2.0, "Makhaniya Lassi": 2.0, "Masala Chai": 2.6,
              "Mineral Water": 1.4, "Shekhawati Thali": 3, "Kesar Lassi": 2, "Cutting Chai": 2.5}
WEEKDAY_FACTOR = [0.85, 0.8, 0.85, 0.9, 1.08, 1.38, 1.48]  # Mon..Sun
DISCOUNT_REASONS = ["Regular customer", "Corporate tie-up (Jodhpur Textiles)", "Birthday celebration",
                    "Delay in service – apology", "Staff family", "Large family group", "Festival offer"]
VOID_REASONS = ["Wrong table billed", "Duplicate bill printed", "Customer cancelled before payment",
                "Item entered twice – rebilled", "Food returned – complaint"]
SLOTS = [  # (weight, centre hour, sd hours, lo, hi, kind)
    (0.13, 9.6, 0.8, 8.25, 11.4, "snack"),
    (0.37, 13.6, 0.75, 12.0, 15.75, "meal"),
    (0.10, 17.3, 0.6, 16.0, 18.75, "snack"),
    (0.40, 20.9, 0.85, 19.0, 23.25, "meal"),
]


class Ctx:
    def __init__(self, cur, client_id, rng):
        self.cur, self.cid, self.rng = cur, client_id, rng
        cur.execute("SELECT * FROM outlets WHERE client_id = %s ORDER BY name LIMIT 1", (client_id,))
        self.outlet = cur.fetchone()
        cur.execute("SELECT * FROM users WHERE client_id = %s AND active ORDER BY name", (client_id,))
        self.users = cur.fetchall()
        cur.execute("SELECT * FROM devices WHERE client_id = %s ORDER BY created_at, name", (client_id,))
        self.devices = cur.fetchall()
        cur.execute("SELECT * FROM restaurant_tables WHERE client_id = %s AND active ORDER BY sort_order", (client_id,))
        self.tables = cur.fetchall()
        cur.execute("""SELECT i.*, c.name AS cat FROM items i JOIN categories c ON c.id = i.category_id
                       WHERE i.client_id = %s AND i.active ORDER BY c.sort_order, i.sort_order""", (client_id,))
        self.items = cur.fetchall()
        kinds = dict(KIND_BY_CATEGORY)
        kinds.update({n: k for n, _, _, k in SHEKHAWATI["categories"]})
        self.by_kind = defaultdict(list)
        for it in self.items:
            self.by_kind[kinds.get(it["cat"], "main")].append(it)
        self.role = defaultdict(list)
        for u in self.users:
            self.role[u["role"]].append(u)
        self.price_override = {}  # item_id -> (until_dt, old_price)
        self.rows = defaultdict(list)
        self.audit = defaultdict(list)  # device_id -> [(dt, seq, entry)]
        self.seq = 0

    def pick(self, kind, cheap=False):
        pool = self.by_kind.get(kind) or self.items
        if cheap:
            pool = [i for i in pool if i["price_paise"] <= 10000] or pool
        w = [POPULARITY.get(i["name"], 1.0) for i in pool]
        return self.rng.choices(pool, weights=w)[0]

    def price(self, item, at):
        o = self.price_override.get(item["id"])
        if o and at < o[0]:
            return o[1]
        return item["price_paise"]

    def log(self, device_id, at, user_id, action, entity, entity_id, after):
        self.seq += 1
        self.audit[device_id].append((at, self.seq, dict(user_id=user_id, action=action, entity=entity,
                                                         entity_id=str(entity_id), after=after)))


def _jdump(o):
    return json.dumps(o, separators=(",", ":"), sort_keys=True, ensure_ascii=False)


def _sample_time(rng, day: date):
    w = [s[0] for s in SLOTS]
    _, mu, sd, lo, hi, kind = rng.choices(SLOTS, weights=w)[0]
    h = min(max(rng.gauss(mu, sd), lo), hi)
    sec = int(h * 3600) + rng.randint(0, 59)
    ms = rng.randint(0, 999)
    local = datetime(day.year, day.month, day.day, tzinfo=IST) + timedelta(seconds=sec, milliseconds=ms)
    return local.astimezone(UTC), kind


def _basket(ctx, kind, covers, rng, dine_in):
    lines = defaultdict(int)
    if kind == "snack":
        for _ in range(max(1, covers)):
            if rng.random() < 0.85:
                lines[ctx.pick("starter", cheap=True)["id"]] += 1
            lines[ctx.pick("drink", cheap=True)["id"]] += 1
            if rng.random() < 0.15:
                lines[ctx.pick("sweet")["id"]] += 1
    else:
        thali = next((i for i in ctx.by_kind["main"] if "Thali" in i["name"]), None)
        non_thali = 0
        for _ in range(covers):
            if thali and rng.random() < 0.3:
                lines[thali["id"]] += 1
            else:
                non_thali += 1
        if non_thali:
            for _ in range(max(1, round(non_thali / 1.6))):
                lines[ctx.pick("main")["id"]] += 1
            for _ in range(non_thali):
                lines[ctx.pick("bread")["id"]] += rng.choice([1, 2, 2, 3])
            if rng.random() < 0.45:
                lines[ctx.pick("rice")["id"]] += 1
        if rng.random() < (0.55 if dine_in else 0.25):
            lines[ctx.pick("starter")["id"]] += 1 if covers < 4 else 2
        for _ in range(covers):
            if rng.random() < 0.3:
                lines[ctx.pick("sweet")["id"]] += 1
            if rng.random() < 0.55:
                lines[ctx.pick("drink")["id"]] += 1
    items = {i["id"]: i for i in ctx.items}
    return [(items[k], q) for k, q in lines.items()]


def generate_history(conn, client_id: str, days: int, *, base_bills: float = 48.0, seed: int = 7,
                     end: datetime | None = None, price_change: bool = True) -> dict:
    """Generate `days` days of history ending at `end` (default: now)."""
    rng = random.Random(seed)
    cur = conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor)
    ctx = Ctx(cur, client_id, rng)
    cur.execute("SELECT count(*) AS n FROM bills WHERE client_id = %s", (client_id,))
    if cur.fetchone()["n"]:
        raise SystemExit("history already present for this client — run with --reset")
    end = end or datetime.now(UTC)
    end_local = end.astimezone(IST)
    first_day = end_local.date() - timedelta(days=days - 1)
    o = ctx.outlet
    billing_dev = next((d["id"] for d in ctx.devices if "Captain" not in d["name"]), ctx.devices[0]["id"])
    captain_dev = next((d["id"] for d in ctx.devices if "Captain" in d["name"]), billing_dev)
    owner = ctx.role["owner"][0]
    managers = ctx.role["manager"] or [owner]
    cashiers = ctx.role["cashier"] or managers
    captains = ctx.role["captain"] or cashiers
    approvers = managers * 3 + [owner]

    # One price change in the middle of the period (old price was lower).
    if price_change and days >= 10:
        item = next((i for i in ctx.items if i["name"] == "Laal Maas"), None)
        if item:
            when = datetime(first_day.year, first_day.month, first_day.day, 11, 5, tzinfo=IST).astimezone(UTC) \
                + timedelta(days=days // 2)
            old = item["price_paise"] - 3000
            ctx.price_override[item["id"]] = (when, old)
            hid = did("price", client_id, item["id"], when.isoformat())
            ctx.rows["item_price_history"].append(dict(id=hid, client_id=client_id, item_id=item["id"],
                                                       old_price_paise=old, new_price_paise=item["price_paise"],
                                                       changed_by=owner["id"], changed_at=when))
            ctx.log(billing_dev, when, owner["id"], "item.price_change", "items", item["id"],
                    {"name": item["name"], "old_price_paise": old, "new_price_paise": item["price_paise"]})

    block = {"fy": None, "next": 0, "end": 0}
    next_no = defaultdict(int)
    kot_no = 0

    def bill_no_for(at):
        fy = fy_for(at.astimezone(IST).year, at.astimezone(IST).month)
        if block["fy"] != fy or block["next"] > block["end"]:
            start = next_no[fy] + 1 if next_no[fy] else 1
            size = 200
            bid = did("block", client_id, fy, start)
            bat = at - timedelta(minutes=rng.randint(30, 600))
            ctx.rows["bill_number_blocks"].append(dict(id=bid, client_id=client_id, outlet_id=o["id"],
                                                       device_id=billing_dev, fy=fy, start_no=start,
                                                       end_no=start + size - 1, created_at=bat))
            ctx.log(billing_dev, bat, None, "bill_block.reserve", "bill_number_blocks", bid,
                    {"fy": fy, "start_no": start, "end_no": start + size - 1})
            block.update(fy=fy, next=start, end=start + size - 1)
        n = block["next"]
        block["next"] += 1
        next_no[fy] = n
        return fy, n

    stats = defaultdict(int)
    for di in range(days):
        day = first_day + timedelta(days=di)
        trend = 0.9 + 0.2 * di / max(1, days - 1)
        n_bills = max(3, int(round(base_bills * WEEKDAY_FACTOR[day.weekday()] * trend * rng.uniform(0.9, 1.1))))
        times = sorted((_sample_time(rng, day) for _ in range(n_bills)), key=lambda t: t[0])
        times = [t for t in times if t[0] < end - timedelta(minutes=2)]
        kot_no = 0
        day_open = datetime(day.year, day.month, day.day, 8, 0, tzinfo=IST).astimezone(UTC) + timedelta(
            seconds=rng.randint(0, 900))
        if day_open < end:
            for dev, who in ((billing_dev, cashiers[0]), (captain_dev, captains[0])):
                ctx.log(dev, day_open + timedelta(seconds=rng.randint(0, 120)), who["id"], "user.login", "users",
                        who["id"], {"name": who["name"]})
        for bill_at, kind in times:
            dine_in = rng.random() < (0.55 if kind == "snack" else 0.74) and ctx.tables
            if dine_in:
                table = rng.choice(ctx.tables)
                covers = max(1, min(table["seats"], int(rng.choices([1, 2, 3, 4, 5, 6, 7, 8],
                                                                     [6, 30, 18, 24, 8, 8, 3, 3])[0])))
            else:
                table, covers = None, rng.choice([1, 1, 2, 2, 3])
            basket = _basket(ctx, kind, covers, rng, bool(dine_in))
            opened_at = bill_at - timedelta(minutes=rng.randint(25, 75) if dine_in else rng.randint(8, 20))
            order_id = str(uuid.UUID(int=rng.getrandbits(128), version=4))
            captain = rng.choice(captains) if dine_in else rng.choice(cashiers)
            order_dev = captain_dev if dine_in else billing_dev
            # KOTs: main KOT + optional second round
            kots = []
            n_kots = 1 if (not dine_in or len(basket) < 3 or rng.random() < 0.5) else 2
            for k in range(n_kots):
                kot_no += 1
                kat = opened_at + timedelta(minutes=2 + k * rng.randint(12, 25), seconds=rng.randint(0, 59))
                kid = str(uuid.UUID(int=rng.getrandbits(128), version=4))
                kots.append((kid, kat))
                ctx.rows["kots"].append(dict(id=kid, client_id=client_id, outlet_id=o["id"], order_id=order_id,
                                             device_id=order_dev, kot_no=kot_no, created_by=captain["id"],
                                             created_at=kat))
                ctx.log(order_dev, kat, captain["id"], "kot.create", "kots", kid, {"kot_no": kot_no,
                                                                                   "order_id": order_id})
            lines_in, ol_rows = [], []
            for idx, (it, q) in enumerate(basket):
                kid, kat = kots[0] if (idx < len(basket) - 1 or len(kots) == 1) else kots[-1]
                price = ctx.price(it, bill_at)
                lines_in.append((it, q, price))
                ol_rows.append(dict(id=str(uuid.UUID(int=rng.getrandbits(128), version=4)), client_id=client_id,
                                    order_id=order_id, item_id=it["id"], item_name=it["name"],
                                    unit_price_paise=price, tax_rate_bp=it["tax_rate_bp"], qty=q, note=None,
                                    kot_id=kid, status="active", created_by=captain["id"], created_at=kat,
                                    updated_at=kat))
            if rng.random() < 0.03:  # a line cancelled before billing
                it = ctx.pick("drink")
                ol_rows.append(dict(id=str(uuid.UUID(int=rng.getrandbits(128), version=4)), client_id=client_id,
                                    order_id=order_id, item_id=it["id"], item_name=it["name"],
                                    unit_price_paise=ctx.price(it, bill_at), tax_rate_bp=it["tax_rate_bp"], qty=1,
                                    note="customer changed mind", kot_id=None, status="cancelled",
                                    created_by=captain["id"], created_at=opened_at + timedelta(minutes=3),
                                    updated_at=opened_at + timedelta(minutes=6)))
            ctx.rows["orders"].append(dict(id=order_id, client_id=client_id, outlet_id=o["id"], device_id=order_dev,
                                           table_id=table["id"] if table else None,
                                           order_type="dine_in" if dine_in else "takeaway", covers=covers,
                                           status="billed", opened_by=captain["id"], opened_at=opened_at,
                                           closed_at=bill_at, updated_at=bill_at))
            ctx.rows["order_lines"].extend(ol_rows)
            ctx.log(order_dev, opened_at, captain["id"], "order.open", "orders", order_id,
                    {"table": table["name"] if table else None, "covers": covers})

            # discount
            dkind, dval, dreason, dappr = "none", 0, None, None
            if rng.random() < 0.07:
                if rng.random() < 0.7:
                    dkind, dval = "percent", rng.choice([500, 1000, 1000, 1500])
                else:
                    dkind, dval = "flat", rng.choice([5000, 10000, 15000])
                    if sum(p * q for _, q, p in lines_in) < 4 * dval:
                        dkind, dval = "percent", 1000
                dreason, dappr = rng.choice(DISCOUNT_REASONS), rng.choice(approvers)["id"]
            res = compute_bill([LineIn(q, p, it["tax_rate_bp"]) for it, q, p in lines_in], dkind, dval)
            hour = bill_at.astimezone(IST).hour
            cashier = (cashiers[0] if hour < 16 else cashiers[-1])
            if rng.random() < 0.15:
                cashier = managers[0]
            fy, no = bill_no_for(bill_at)
            bill_id = str(uuid.UUID(int=rng.getrandbits(128), version=4))
            bill_number = format_bill_number(o["bill_prefix"], fy, no)
            ctx.rows["bills"].append(dict(
                id=bill_id, client_id=client_id, outlet_id=o["id"], device_id=billing_dev, order_id=order_id,
                fy=fy, bill_no=no, bill_number=bill_number, table_name=table["name"] if table else None,
                order_type="dine_in" if dine_in else "takeaway", subtotal_paise=res.subtotal_paise,
                discount_kind=dkind, discount_value=dval, discount_paise=res.discount_paise,
                discount_reason=dreason, discount_approved_by=dappr, taxable_paise=res.taxable_paise,
                cgst_paise=res.cgst_paise, sgst_paise=res.sgst_paise, round_off_paise=res.round_off_paise,
                total_paise=res.total_paise, created_by=cashier["id"], created_at=bill_at))
            for (it, q, p), lo in zip(lines_in, res.lines):
                ctx.rows["bill_lines"].append(dict(
                    id=str(uuid.UUID(int=rng.getrandbits(128), version=4)), client_id=client_id, bill_id=bill_id,
                    item_id=it["id"], item_name=it["name"], qty=q, unit_price_paise=p, tax_rate_bp=it["tax_rate_bp"],
                    gross_paise=lo.gross_paise, discount_paise=lo.discount_paise, taxable_paise=lo.taxable_paise,
                    tax_paise=lo.tax_paise))
            ctx.log(billing_dev, bill_at, cashier["id"], "bill.create", "bills", bill_id,
                    {"bill_number": bill_number, "total_paise": res.total_paise, "lines": len(res.lines)})
            if dkind != "none":
                ctx.log(billing_dev, bill_at + timedelta(milliseconds=5), dappr, "bill.discount", "bills", bill_id,
                        {"kind": dkind, "value": dval, "discount_paise": res.discount_paise, "reason": dreason})
            stats["bills"] += 1

            if rng.random() < 0.011:  # void (before payment)
                vat = bill_at + timedelta(minutes=rng.randint(2, 15))
                vid = str(uuid.UUID(int=rng.getrandbits(128), version=4))
                reason, appr = rng.choice(VOID_REASONS), rng.choice(approvers)
                ctx.rows["voids"].append(dict(id=vid, client_id=client_id, bill_id=bill_id, reason=reason,
                                              voided_by=cashier["id"], approved_by=appr["id"],
                                              device_id=billing_dev, created_at=vat))
                ctx.log(billing_dev, vat, cashier["id"], "bill.void", "bills", bill_id,
                        {"bill_number": bill_number, "reason": reason, "approved_by": appr["name"]})
                stats["voids"] += 1
                continue
            pat = bill_at + timedelta(minutes=rng.randint(1, 8), seconds=rng.randint(0, 59))
            total = res.total_paise
            r = rng.random()
            if total > 250000:
                method = "card" if r < 0.35 else ("upi" if r < 0.85 else "cash")
            else:
                method = "upi" if r < 0.57 else ("cash" if r < 0.85 else "card")
            parts = [(method, total)]
            if total >= 60000 and rng.random() < 0.045:
                cash = (total * rng.uniform(0.3, 0.6)) // 10000 * 10000
                if 0 < cash < total:
                    parts = [("cash", int(cash)), ("upi", total - int(cash))]
            for m, amt in parts:
                if amt <= 0:
                    continue
                ref = None
                if m == "upi":
                    ref = f"UPI/{rng.randint(10**11, 10**12 - 1)}"
                elif m == "card":
                    ref = f"CARD xx{rng.randint(1000, 9999)}"
                pid = str(uuid.UUID(int=rng.getrandbits(128), version=4))
                ctx.rows["payments"].append(dict(id=pid, client_id=client_id, bill_id=bill_id, method=m,
                                                 amount_paise=amt, reference=ref, created_by=cashier["id"],
                                                 created_at=pat))
                ctx.log(billing_dev, pat, cashier["id"], "payment.create", "payments", pid,
                        {"bill_id": bill_id, "method": m, "amount_paise": amt})
        # end-of-day close
        close_at = datetime(day.year, day.month, day.day, 23, 40, tzinfo=IST).astimezone(UTC)
        if close_at < end:
            ctx.log(billing_dev, close_at, managers[0]["id"], "day.close", "outlets", o["id"],
                    {"business_date": day.isoformat(), "bills": len(times)})

    # Trim the newest block to the last number actually used, so a freshly enrolled device
    # continues gap-free from the server (the demo has no device holding the unused tail).
    if ctx.rows["bill_number_blocks"] and block["fy"]:
        last = ctx.rows["bill_number_blocks"][-1]
        last["end_no"] = max(last["start_no"], block["next"] - 1)
        for _, _, e in ctx.audit[billing_dev]:
            if e["entity"] == "bill_number_blocks" and e["entity_id"] == last["id"]:
                e["after"]["end_no"] = last["end_no"]

    # audit chains (per device, chronological)
    for dev, evs in ctx.audit.items():
        prev = "GENESIS"
        for at, _, e in sorted(evs, key=lambda t: (t[0], t[1])):
            aid = str(uuid.UUID(int=rng.getrandbits(128), version=4))
            ts = iso(at)
            after = _jdump(e["after"]) if e["after"] is not None else None
            h = audit_hash(prev, aid, e["action"], e["entity"], e["entity_id"], ts, after)
            ctx.rows["audit_log"].append(dict(
                id=aid, client_id=client_id, outlet_id=o["id"], device_id=dev, user_id=e["user_id"],
                action=e["action"], entity=e["entity"], entity_id=e["entity_id"], before_json=None, after_json=after,
                created_at=at, created_at_raw=ts, prev_hash=prev, hash=h))
            prev = h

    for t in ("item_price_history", "bill_number_blocks", "orders", "kots", "order_lines", "bills", "bill_lines",
              "payments", "voids", "audit_log"):
        _ins(cur, t, ctx.rows[t])
    cur.execute("UPDATE devices SET last_seen_at = %s WHERE client_id = %s", (end, client_id))
    conn.commit()
    stats["audit_log"] = len(ctx.rows["audit_log"])
    stats["days"] = days
    return dict(stats)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--db", help="database name (shortcut for --dsn dbname=...)")
    ap.add_argument("--dsn", default=os.environ.get("MARWAR_DATABASE_URL", "dbname=marwar_pos"))
    ap.add_argument("--reset", action="store_true", help="drop & recreate schema 'pos' first")
    ap.add_argument("--demo-days", type=int, default=0, help="generate N days of demo history")
    ap.add_argument("--random-seed", type=int, default=7)
    ap.add_argument("--no-second-client", action="store_true", help="skip the SHEKHAWATI tenant")
    a = ap.parse_args(argv)
    dsn = f"dbname={a.db}" if a.db else a.dsn
    conn = connect(dsn)
    if a.reset:
        reset_schema(conn)
        print(f"schema pos recreated in {conn.get_dsn_parameters().get('dbname')}")
    else:
        ensure_schema(conn)
    data = load_seed_json(conn)
    load_marwar_extras(conn, data)
    print(f"loaded {SEED_JSON.name}: client {data['client']['code']}, {len(data['items'])} items")
    if not a.no_second_client:
        sc = load_second_client(conn)
        print(f"loaded second demo client SHEKHAWATI ({sc['client_id']})")
    if a.demo_days > 0:
        st = generate_history(conn, data["client"]["id"], a.demo_days, seed=a.random_seed)
        print(f"MARWAR history: {st}")
        if not a.no_second_client:
            st2 = generate_history(conn, SHEKHAWATI["client"]["id"], min(3, a.demo_days), base_bills=8,
                                   seed=a.random_seed + 1)
            print(f"SHEKHAWATI history: {st2}")
    conn.close()


if __name__ == "__main__":
    main()
