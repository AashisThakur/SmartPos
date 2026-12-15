import threading
import time
from datetime import datetime, timedelta

import psycopg2
import pytest

from app.util import IST, iso, pin_hash
from tests.conftest import (CLIENT_ID, DEVICE_ID, ITEMS, OUTLET_ID, SHK_DEVICE, SHK_ID, USERS, change,
                            ist, make_bill, new_device, new_id, payment, push)


def count(raw, sql, *args):
    with raw.cursor() as cur:
        cur.execute(sql, args)
        return cur.fetchone()[0]


# --------------------------------------------------------------------------- auth
def test_auth_errors(client, owner_h, device_h):
    assert client.post("/api/v1/auth/device", json={"client_code": "MARWAR", "enroll_key": "nope", "device_id": new_id(),
                                                    "device_name": "x", "outlet_id": OUTLET_ID}).status_code == 401
    assert client.post("/api/v1/auth/login", json={"client_code": "MARWAR", "user_name": "Ashish",
                                                   "pin": "9999"}).status_code == 401
    # cashiers cannot log into the owner dashboard
    assert client.post("/api/v1/auth/login", json={"client_code": "MARWAR", "user_name": "Ravi",
                                                   "pin": "3333"}).status_code == 401
    assert client.get("/api/v1/reports/summary").status_code == 401
    assert client.get("/api/v1/reports/summary", headers=device_h).status_code == 403
    assert client.post("/api/v1/sync/push", json={"device_id": DEVICE_ID, "changes": []}, headers=owner_h).status_code == 403
    assert client.post("/api/v1/sync/push", json={"device_id": new_id(), "changes": []}, headers=device_h).status_code == 403
    assert client.post("/api/v1/dev/demo-login").status_code == 404  # dev mode off in tests


def test_login_response_shape(client):
    r = client.post("/api/v1/auth/login", json={"client_code": "marwar", "user_name": "meena", "pin": "2222"}).json()
    assert r["client_id"] == CLIENT_ID and r["user"]["role"] == "manager" and r["token"]


# --------------------------------------------------------------------------- push
def test_push_idempotent_by_change_id(client, device_h, raw):
    bill, changes = make_bill(ist(2025, 7, 1, 13, 0), [("Marwari Thali", 2), ("Butter Naan", 3)], table="T1")
    changes.append(payment(bill, "upi"))
    r1 = push(client, device_h, changes)
    assert r1["rejected"] == [] and len(r1["accepted"]) == len(changes)
    r2 = push(client, device_h, changes)  # exact replay
    assert r2["rejected"] == [] and sorted(r2["accepted"]) == sorted(r1["accepted"])
    assert count(raw, "SELECT count(*) FROM bills WHERE id = %s", bill["id"]) == 1
    assert count(raw, "SELECT count(*) FROM bill_lines WHERE bill_id = %s", bill["id"]) == 2
    assert count(raw, "SELECT count(*) FROM payments WHERE bill_id = %s", bill["id"]) == 1
    ids = [c["change_id"] for c in changes]
    assert count(raw, "SELECT count(*) FROM sync_receipts WHERE change_id = ANY(%s::uuid[])", ids) == len(ids)
    # same rows re-queued under new change ids: accepted, still exactly one row each
    again = [dict(c, change_id=new_id()) for c in changes]
    r3 = push(client, device_h, again)
    assert r3["rejected"] == []
    assert count(raw, "SELECT count(*) FROM bills WHERE id = %s", bill["id"]) == 1
    assert count(raw, "SELECT count(*) FROM payments WHERE bill_id = %s", bill["id"]) == 1


def test_push_rejects_bill_maths_mismatch(client, device_h, raw):
    bill, changes = make_bill(ist(2025, 7, 2, 13, 0), [("Laal Maas", 1), ("Missi Roti", 2)])
    changes[1]["payload"]["total_paise"] += 100
    changes[1]["payload"]["round_off_paise"] += 100 if changes[1]["payload"]["round_off_paise"] <= -50 else 0
    r = push(client, device_h, changes)
    rej = {x["change_id"]: x["error"] for x in r["rejected"]}
    assert changes[1]["change_id"] in rej and "mismatch" in rej[changes[1]["change_id"]]
    assert all(c["change_id"] in rej for c in changes[2:])  # its lines are rejected too
    assert count(raw, "SELECT count(*) FROM bills WHERE id = %s", bill["id"]) == 0
    # a fixed retry under fresh change ids is accepted
    bill2, ok = make_bill(ist(2025, 7, 2, 13, 5), [("Laal Maas", 1), ("Missi Roti", 2)])
    assert push(client, device_h, ok)["rejected"] == []


def test_push_rejects_tampered_line_and_missing_lines(client, device_h):
    bill, changes = make_bill(ist(2025, 7, 3, 13, 0), [("Ghewar", 1), ("Masala Chai", 2)], with_order=False)
    changes[1]["payload"]["tax_paise"] += 1
    r = push(client, device_h, changes)
    assert len(r["rejected"]) == 3
    bill, changes = make_bill(ist(2025, 7, 3, 13, 1), [("Ghewar", 1)], with_order=False)
    r = push(client, device_h, changes[:1])  # bill without its lines
    assert r["rejected"][0]["change_id"] == changes[0]["change_id"]
    assert "same batch" in r["rejected"][0]["error"]
    # lines first in the list still work: the server orders the batch by dependency
    assert push(client, device_h, list(reversed(changes)))["rejected"] == []


def test_push_rejects_foreign_client_id(client, device_h, shk_device_h, raw):
    cat = {"id": new_id(), "client_id": SHK_ID, "name": "Smuggled", "name_hi": None, "color": "#112233",
           "sort_order": 9, "active": True, "updated_at": iso(datetime.now(IST))}
    r = push(client, device_h, [change("categories", cat)])
    assert r["accepted"] == [] and "client_id" in r["rejected"][0]["error"]
    # SHEKHAWATI device cannot write MARWAR bills either
    bill, changes = make_bill(ist(2025, 7, 4, 13, 0), [("Ghewar", 1)], with_order=False)
    r = push(client, shk_device_h, changes, device_id=SHK_DEVICE)
    assert len(r["rejected"]) == len(changes)
    assert count(raw, "SELECT count(*) FROM categories WHERE id = %s", cat["id"]) == 0


def test_push_rejects_bad_types_and_ops(client, device_h):
    bill, changes = make_bill(ist(2025, 7, 5, 13, 0), [("Ghewar", 1)], with_order=False)
    changes[0]["payload"]["total_paise"] = 12.5
    changes[0]["op"] = "insert"
    r = push(client, device_h, changes)
    assert "integer" in r["rejected"][0]["error"]
    upd = change("bills", dict(bill), op="update")
    assert "insert-only" in push(client, device_h, [upd])["rejected"][0]["error"]
    assert "UUID" in push(client, device_h, [dict(upd, change_id="not-a-uuid", op="insert")])["rejected"][0]["error"]
    assert "entity" in push(client, device_h, [change("sync_outbox", {"id": new_id()})])["rejected"][0]["error"]


# --------------------------------------------------------------------------- LWW
def test_master_data_last_write_wins_by_server_receipt(client, device_h, raw):
    item = dict(ITEMS["Masala Chai"])
    newer = dict(item, price_paise=3500, updated_at="2030-01-01T00:00:00.000Z")
    older = dict(item, price_paise=3200, updated_at="2020-01-01T00:00:00.000Z")
    assert push(client, device_h, [change("items", newer, "update")])["rejected"] == []
    # a later-received write wins even though its device updated_at is older
    assert push(client, device_h, [change("items", older, "update")])["rejected"] == []
    assert count(raw, "SELECT price_paise FROM items WHERE id = %s", item["id"]) == 3200
    # within one batch, the last change wins
    a, b = dict(item, price_paise=3300), dict(item, price_paise=3000)
    push(client, device_h, [change("items", a, "update"), change("items", b, "update")])
    assert count(raw, "SELECT price_paise FROM items WHERE id = %s", item["id"]) == 3000


def test_orders_keep_newer_updated_at(client, device_h, raw):
    oid = new_id()
    base = {"id": oid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": DEVICE_ID, "table_id": None,
            "order_type": "dine_in", "covers": 2, "status": "open", "opened_by": USERS["Suresh"]["id"],
            "opened_at": "2025-07-06T07:00:00.000Z", "closed_at": None}
    push(client, device_h, [change("orders", dict(base, covers=4, updated_at="2025-07-06T07:10:00.000Z"))])
    push(client, device_h, [change("orders", dict(base, covers=3, updated_at="2025-07-06T07:05:00.000Z"), "update")])
    assert count(raw, "SELECT covers FROM orders WHERE id = %s", oid) == 4
    push(client, device_h, [change("orders", dict(base, covers=5, status="billed",
                                                  updated_at="2025-07-06T07:20:00.000Z"), "update")])
    assert count(raw, "SELECT covers FROM orders WHERE id = %s", oid) == 5


# --------------------------------------------------------------------------- pull
def test_pull_full_and_cursor(client, device_h):
    r = client.get("/api/v1/sync/pull", headers=device_h).json()
    ch = r["changes"]
    assert set(ch) == {"outlets", "users", "restaurant_tables", "categories", "items",
                       "orders", "kots", "order_lines", "kot_line_status", "stock_items", "recipe_lines", "stock_moves", "stock_levels"}
    assert len(ch["items"]) == 26 and len(ch["restaurant_tables"]) == 14
    assert all(row["client_id"] == CLIENT_ID for rows in ch.values() for row in rows)
    item = ch["items"][0]
    assert set(item) == {"id", "client_id", "category_id", "name", "name_hi", "price_paise", "tax_rate_bp",
                         "is_veg", "active", "sort_order", "updated_at"}
    assert isinstance(item["is_veg"], bool) and item["updated_at"].endswith("Z")
    assert set(ch["users"][0]) == {"id", "client_id", "outlet_id", "name", "role", "pin_hash", "active", "updated_at"}
    assert set(ch["outlets"][0]) >= {"bill_prefix", "gst_rate_bp", "updated_at"}
    cursor = r["server_time"]
    assert cursor.endswith("Z")
    time.sleep(0.01)
    r2 = client.get("/api/v1/sync/pull", params={"since": cursor}, headers=device_h).json()
    assert sum(len(v) for v in r2["changes"].values()) == 0
    # change one item -> only that row comes back
    item = dict(ITEMS["Mineral Water"], price_paise=2200, updated_at=iso(datetime.now(IST)))
    push(client, device_h, [change("items", item, "update")])
    r3 = client.get("/api/v1/sync/pull", params={"since": cursor}, headers=device_h).json()
    assert [i["id"] for i in r3["changes"]["items"]] == [item["id"]]
    assert r3["changes"]["items"][0]["price_paise"] == 2200
    assert client.get("/api/v1/sync/pull", params={"since": "garbage"}, headers=device_h).status_code == 400


def test_running_orders_are_shared_between_devices(client, device_h):
    """A table opened on one counter shows as busy on the others; billing frees it everywhere."""
    t1 = "2025-07-06T07:00:00.000Z"
    tables = client.get("/api/v1/sync/pull", headers=device_h).json()["changes"]["restaurant_tables"]

    def order(oid, status, updated_at, table_id):
        return {"id": oid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": DEVICE_ID,
                "table_id": table_id, "order_type": "dine_in", "covers": 2, "status": status,
                "opened_by": USERS["Suresh"]["id"], "opened_at": t1,
                "closed_at": None if status == "open" else updated_at, "updated_at": updated_at}

    def line(order_id, kot_id=None):
        it = ITEMS["Mineral Water"]
        return {"id": new_id(), "client_id": CLIENT_ID, "order_id": order_id, "item_id": it["id"],
                "item_name": it["name"], "unit_price_paise": it["price_paise"], "tax_rate_bp": it["tax_rate_bp"],
                "qty": 2, "note": None, "kot_id": kot_id, "status": "active", "created_by": None,
                "created_at": t1, "updated_at": t1}

    open_id, billed_id, kot_id = new_id(), new_id(), new_id()
    kot = {"id": kot_id, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "order_id": open_id,
           "device_id": DEVICE_ID, "kot_no": 1, "created_by": USERS["Suresh"]["id"], "created_at": t1}
    open_line = line(open_id, kot_id)
    res = push(client, device_h, [
        change("orders", order(open_id, "open", t1, tables[0]["id"]), "upsert"),
        change("kots", kot), change("order_lines", open_line, "upsert"),
        change("orders", order(billed_id, "billed", "2025-07-06T08:00:00.000Z", tables[1]["id"]), "upsert"),
        change("order_lines", line(billed_id), "upsert"),
    ])
    assert not res["rejected"], res["rejected"]

    # a counter enrolled later gets only the open order, with its KOT and lines
    _, other_h = new_device(client, "Second counter")
    r = client.get("/api/v1/sync/pull", headers=other_h).json()
    ch = r["changes"]
    assert all(o["status"] == "open" for o in ch["orders"])
    assert open_id in {o["id"] for o in ch["orders"]}
    assert billed_id not in {o["id"] for o in ch["orders"]}
    pulled_orders = {o["id"] for o in ch["orders"]}
    assert all(x["order_id"] in pulled_orders for x in ch["order_lines"] + ch["kots"])
    assert kot_id in {k["id"] for k in ch["kots"]}
    got = next(x for x in ch["order_lines"] if x["id"] == open_line["id"])
    assert got["note"] is None and got["kot_id"] == kot_id and got["updated_at"].endswith("Z")

    # the first counter bills the table -> the second sees the order closed on its next pull
    time.sleep(0.01)
    push(client, device_h, [change("orders", order(open_id, "billed", "2025-07-06T09:00:00.000Z",
                                                   tables[0]["id"]), "upsert")])
    r2 = client.get("/api/v1/sync/pull", params={"since": r["server_time"]}, headers=other_h).json()["changes"]
    assert [(o["id"], o["status"]) for o in r2["orders"]] == [(open_id, "billed")]
    assert r2["kots"] == [] and r2["order_lines"] == []


def test_staff_added_on_a_counter_can_use_the_dashboard(client, device_h):
    """Staff screen: a manager added on a device signs in on the web; switched off, they cannot."""
    uid = new_id()
    user = {"id": uid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "name": "Kavita M", "role": "manager",
            "pin_hash": pin_hash(uid, "8181"), "active": True, "updated_at": iso(datetime.now(IST))}
    assert not push(client, device_h, [change("users", user, "upsert")])["rejected"]
    login = {"client_code": "MARWAR", "user_name": "kavita m", "pin": "8181"}
    assert client.post("/api/v1/auth/login", json=login).status_code == 200
    assert client.post("/api/v1/auth/login", json=dict(login, pin="8182")).status_code == 401
    # other counters get the new person on their next pull
    names = {u["name"] for u in client.get("/api/v1/sync/pull", headers=device_h).json()["changes"]["users"]}
    assert "Kavita M" in names
    off = dict(user, active=False, updated_at=iso(datetime.now(IST)))
    assert not push(client, device_h, [change("users", off, "upsert")])["rejected"]
    assert client.post("/api/v1/auth/login", json=login).status_code == 401


def test_menu_and_tables_added_on_a_counter_reach_other_counters(client, device_h):
    """Menu and table setup: a new category, dish and table pushed by one device are pulled by another."""
    now = iso(datetime.now(IST))
    cat = {"id": new_id(), "client_id": CLIENT_ID, "name": "Chaat", "name_hi": "चाट", "color": "#8455C7",
           "sort_order": 7, "active": True, "updated_at": now}
    dish = {"id": new_id(), "client_id": CLIENT_ID, "category_id": cat["id"], "name": "Papdi Chaat",
            "name_hi": "", "price_paise": 9000, "tax_rate_bp": 500, "is_veg": True, "active": True,
            "sort_order": 40, "updated_at": now}
    table = {"id": new_id(), "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "name": "R1", "area": "Rooftop",
             "seats": 6, "sort_order": 20, "active": True, "updated_at": now}
    # dependency order is applied by the server even if the batch lists the dish first
    res = push(client, device_h, [change("items", dish, "upsert"), change("categories", cat, "upsert"),
                                  change("restaurant_tables", table, "upsert")])
    assert not res["rejected"], res
    _, other_h = new_device(client, "Counter 2")
    ch = client.get("/api/v1/sync/pull", headers=other_h).json()["changes"]
    assert any(c["id"] == cat["id"] and c["name_hi"] == "चाट" for c in ch["categories"])
    assert any(i["id"] == dish["id"] and i["price_paise"] == 9000 for i in ch["items"])
    assert any(t["id"] == table["id"] and t["area"] == "Rooftop" for t in ch["restaurant_tables"])


def test_pull_is_tenant_scoped(client, shk_device_h):
    ch = client.get("/api/v1/sync/pull", headers=shk_device_h).json()["changes"]
    assert len(ch["items"]) == 9 and all(i["client_id"] == SHK_ID for i in ch["items"])


# --------------------------------------------------------------------------- bill blocks
def test_bill_blocks_never_overlap(client, device_h, raw):
    body = {"outlet_id": OUTLET_ID, "device_id": DEVICE_ID, "fy": "2030-31", "size": 50}
    a = client.post("/api/v1/bill-blocks/reserve", json=body, headers=device_h).json()
    b = client.post("/api/v1/bill-blocks/reserve", json=body, headers=device_h).json()
    assert (a["start_no"], a["end_no"]) == (1, 50) and (b["start_no"], b["end_no"]) == (51, 100)
    # concurrent reservations from several devices
    devs = [new_device(client, f"Tab {i}") for i in range(6)]
    results, errors = [], []

    def go(d, h):
        r = client.post("/api/v1/bill-blocks/reserve", json=dict(body, device_id=d, size=10), headers=h)
        (results if r.status_code == 200 else errors).append(r.json())

    threads = [threading.Thread(target=go, args=dv) for dv in devs for _ in range(3)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert not errors
    ranges = sorted((r["start_no"], r["end_no"]) for r in results + [a, b])
    for (s1, e1), (s2, e2) in zip(ranges, ranges[1:]):
        assert s2 == e1 + 1  # contiguous, no overlap, no gap
    # the database itself refuses an overlapping block
    with pytest.raises(psycopg2.Error):
        with raw.cursor() as cur:
            cur.execute("""INSERT INTO bill_number_blocks (id, client_id, outlet_id, device_id, fy, start_no, end_no)
                           VALUES (%s, %s, %s, %s, '2030-31', 40, 60)""", (new_id(), CLIENT_ID, OUTLET_ID, DEVICE_ID))
    # a pushed (standalone-mode) block: insert, idempotent, overlap rejected
    blk = {"id": new_id(), "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": DEVICE_ID, "fy": "2031-32",
           "start_no": 1, "end_no": 100, "created_at": iso(datetime.now(IST))}
    assert push(client, device_h, [change("bill_number_blocks", blk)])["rejected"] == []
    assert push(client, device_h, [change("bill_number_blocks", blk)])["rejected"] == []
    clash = dict(blk, id=new_id(), start_no=90, end_no=120)
    assert push(client, device_h, [change("bill_number_blocks", clash)])["rejected"]
    nxt = client.post("/api/v1/bill-blocks/reserve", json=dict(body, fy="2031-32"), headers=device_h).json()
    assert nxt["start_no"] == 101


# --------------------------------------------------------------------------- append-only
@pytest.mark.parametrize("table", ["bills", "bill_lines", "payments", "voids", "audit_log", "kots",
                                   "item_price_history", "bill_number_blocks"])
def test_insert_only_tables_reject_update_and_delete(raw, table):
    with raw.cursor() as cur:
        for sql in (f"UPDATE {table} SET id = id", f"DELETE FROM {table}", f"TRUNCATE {table} CASCADE"):
            with pytest.raises(psycopg2.Error) as e:
                cur.execute(sql)
            assert "insert-only" in str(e.value)


def test_insert_only_even_with_rows(client, device_h, raw):
    bill, changes = make_bill(ist(2025, 7, 7, 13, 0), [("Ghewar", 1)], with_order=False)
    changes.append(payment(bill, "cash"))
    push(client, device_h, changes)
    with raw.cursor() as cur:
        with pytest.raises(psycopg2.Error, match="insert-only"):
            cur.execute("UPDATE bills SET total_paise = 0 WHERE id = %s", (bill["id"],))
        with pytest.raises(psycopg2.Error, match="insert-only"):
            cur.execute("DELETE FROM payments WHERE bill_id = %s", (bill["id"],))
        # and the application role has no UPDATE/DELETE privilege on them at all
        cur.execute("BEGIN")
        cur.execute("SET LOCAL ROLE marwar_app")
        cur.execute("SELECT set_config('app.client_id', %s, true)", (CLIENT_ID,))
        with pytest.raises(psycopg2.Error, match="permission denied"):
            cur.execute("DELETE FROM bills WHERE id = %s", (bill["id"],))
        cur.execute("ROLLBACK")
