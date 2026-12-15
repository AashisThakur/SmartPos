"""Kitchen display: progress per order line (kot_line_status) shared between devices."""
import time

from tests.conftest import (CLIENT_ID, DEVICE_ID, ITEMS, OUTLET_ID, SHK_DEVICE, USERS, change, new_device,
                            new_id, push)

T0 = "2025-07-06T07:00:00.000Z"


def _counter_sends_a_kot(client, device_h, status="open"):
    oid, kid, lid = new_id(), new_id(), new_id()
    it = ITEMS["Dal Baati Churma"]
    order = {"id": oid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": DEVICE_ID, "table_id": None,
             "order_type": "takeaway", "covers": 1, "status": status, "opened_by": USERS["Suresh"]["id"],
             "opened_at": T0, "closed_at": None, "updated_at": T0}
    kot = {"id": kid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "order_id": oid, "device_id": DEVICE_ID,
           "kot_no": 7, "created_by": USERS["Suresh"]["id"], "created_at": T0}
    line = {"id": lid, "client_id": CLIENT_ID, "order_id": oid, "item_id": it["id"], "item_name": it["name"],
            "unit_price_paise": it["price_paise"], "tax_rate_bp": it["tax_rate_bp"], "qty": 2, "note": "kam teekha",
            "kot_id": kid, "status": "active", "created_by": None, "created_at": T0, "updated_at": T0}
    res = push(client, device_h, [change("orders", order, "upsert"), change("kots", kot),
                                  change("order_lines", line, "upsert")])
    assert not res["rejected"], res["rejected"]
    return oid, kid, lid


def _mark(lid, kid, oid, device_id, state, updated_at):
    return {"id": lid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "kot_id": kid, "order_id": oid,
            "state": state, "done_at": None if state == "cooking" else updated_at,
            "served_at": updated_at if state == "served" else None, "device_id": device_id,
            "updated_at": updated_at}


def test_kitchen_marks_a_dish_done_and_the_counter_sees_it(client, device_h):
    oid, kid, lid = _counter_sends_a_kot(client, device_h)
    cursor = client.get("/api/v1/sync/pull", headers=device_h).json()["server_time"]

    # a kitchen tablet joins: its first pull has the ticket of the open order
    kds_id, kds_h = new_device(client, "Kitchen display")
    first = client.get("/api/v1/sync/pull", headers=kds_h).json()["changes"]
    assert kid in {k["id"] for k in first["kots"]} and lid in {x["id"] for x in first["order_lines"]}

    done_at = "2025-07-06T07:09:00.000Z"
    res = push(client, kds_h, [change("kot_line_status", _mark(lid, kid, oid, kds_id, "done", done_at), "upsert")],
               device_id=kds_id)
    assert not res["rejected"], res["rejected"]

    time.sleep(0.01)
    got = client.get("/api/v1/sync/pull", params={"since": cursor}, headers=device_h).json()["changes"]
    mark = next(m for m in got["kot_line_status"] if m["id"] == lid)
    assert (mark["state"], mark["kot_id"], mark["done_at"]) == ("done", kid, done_at)

    # an older change arriving late does not undo it (newest updated_at wins)
    push(client, device_h, [change("kot_line_status", _mark(lid, kid, oid, DEVICE_ID, "cooking",
                                                            "2025-07-06T07:05:00.000Z"), "upsert")])
    again = client.get("/api/v1/sync/pull", headers=new_device(client, "Third")[1]).json()["changes"]
    assert next(m for m in again["kot_line_status"] if m["id"] == lid)["state"] == "done"

    # the waiter marks it served
    push(client, device_h, [change("kot_line_status", _mark(lid, kid, oid, DEVICE_ID, "served",
                                                            "2025-07-06T07:15:00.000Z"), "upsert")])
    later = client.get("/api/v1/sync/pull", params={"since": cursor}, headers=kds_h).json()["changes"]
    assert next(m for m in later["kot_line_status"] if m["id"] == lid)["state"] == "served"


def test_kitchen_status_is_checked_and_kept_per_restaurant(client, device_h, shk_device_h):
    oid, kid, lid = _counter_sends_a_kot(client, device_h)
    bad = push(client, device_h, [change("kot_line_status", _mark(lid, kid, oid, DEVICE_ID, "eaten", T0), "upsert")])
    assert len(bad["rejected"]) == 1
    unknown_kot = push(client, device_h, [change("kot_line_status",
                                                 _mark(new_id(), new_id(), oid, DEVICE_ID, "done", T0), "upsert")])
    assert len(unknown_kot["rejected"]) == 1

    ok = push(client, device_h, [change("kot_line_status", _mark(lid, kid, oid, DEVICE_ID, "done", T0), "upsert")])
    assert not ok["rejected"]
    foreign = push(client, shk_device_h, [change("kot_line_status", _mark(lid, kid, oid, SHK_DEVICE, "done", T0),
                                                 "upsert")], device_id=SHK_DEVICE)
    assert len(foreign["rejected"]) == 1
    seen = client.get("/api/v1/sync/pull", headers=shk_device_h).json()["changes"]["kot_line_status"]
    assert all(m["id"] != lid for m in seen)
