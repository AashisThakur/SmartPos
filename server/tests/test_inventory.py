"""Inventory: stock items, recipes and insert-only stock moves; the server keeps the levels."""
import time
from datetime import datetime

import psycopg2
import pytest

from app.util import IST, iso
from tests.conftest import (CLIENT_ID, DEVICE_ID, ITEMS, OUTLET_ID, SHK_DEVICE, USERS, change, new_device, new_id,
                            push)


def _now():
    return iso(datetime.now(IST))


def _stock_item(name="Atta", unit="g", item_id=None):
    return {"id": new_id(), "client_id": CLIENT_ID, "item_id": item_id, "name": name, "name_hi": None, "unit": unit,
            "low_level": 5000, "stop_at_zero": False, "cost_paise": 4000, "cost_qty": 1000, "active": True,
            "updated_at": _now()}


def _move(stock_item_id, kind, qty, **kw):
    return {"id": new_id(), "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": DEVICE_ID,
            "stock_item_id": stock_item_id, "kind": kind, "qty": qty, "cost_paise": kw.get("cost_paise"),
            "ref_id": kw.get("ref_id"), "note": kw.get("note"), "created_by": USERS["Meena"]["id"],
            "created_at": _now()}


def _level(changes, stock_item_id):
    return next((x["qty"] for x in changes["stock_levels"] if x["stock_item_id"] == stock_item_id), None)


def test_moves_add_up_to_the_level_every_device_pulls(client, device_h):
    atta = _stock_item()
    recipe = {"id": new_id(), "client_id": CLIENT_ID, "item_id": ITEMS["Dal Baati Churma"]["id"],
              "stock_item_id": atta["id"], "qty": 150, "active": True, "updated_at": _now()}
    purchase = _move(atta["id"], "purchase", 25000, cost_paise=100000, note="Shree Flour Mill")
    res = push(client, device_h, [change("stock_items", atta, "upsert"), change("recipe_lines", recipe, "upsert"),
                                  change("stock_moves", purchase), change("stock_moves", _move(atta["id"], "sale", -300)),
                                  change("stock_moves", _move(atta["id"], "wastage", -1000, note="Spoiled"))])
    assert not res["rejected"], res["rejected"]

    _, other_h = new_device(client, "Second counter")
    first = client.get("/api/v1/sync/pull", headers=other_h).json()
    ch = first["changes"]
    assert _level(ch, atta["id"]) == 25000 - 300 - 1000
    assert atta["id"] in {x["id"] for x in ch["stock_items"]}
    assert recipe["id"] in {x["id"] for x in ch["recipe_lines"]}
    got = next(m for m in ch["stock_moves"] if m["id"] == purchase["id"])
    assert (got["kind"], got["qty"], got["cost_paise"], got["note"]) == ("purchase", 25000, 100000, "Shree Flour Mill")

    # the same move sent again (a retry) is not counted twice
    push(client, device_h, [change("stock_moves", purchase)])
    time.sleep(0.01)
    # a count finds 500 g less; only the changed level comes back
    push(client, device_h, [change("stock_moves", _move(atta["id"], "count", -500, note="Monthly count"))])
    later = client.get("/api/v1/sync/pull", params={"since": first["server_time"]}, headers=other_h).json()["changes"]
    assert [x["stock_item_id"] for x in later["stock_levels"]] == [atta["id"]]
    assert _level(later, atta["id"]) == 25000 - 300 - 1000 - 500


def test_stock_moves_are_checked_and_cannot_be_changed(client, device_h, raw):
    cake = _stock_item("Chocolate Truffle", "pcs")
    push(client, device_h, [change("stock_items", cake, "upsert")])
    bad = push(client, device_h, [change("stock_moves", _move(cake["id"], "stolen", -1)),
                                  change("stock_moves", _move(cake["id"], "sale", 0)),
                                  change("stock_moves", _move(new_id(), "purchase", 5))])
    assert len(bad["rejected"]) == 3
    assert not push(client, device_h, [change("stock_moves", _move(cake["id"], "production", 12))])["rejected"]
    with pytest.raises(psycopg2.Error):
        with raw.cursor() as cur:
            cur.execute("UPDATE stock_moves SET qty = 100 WHERE stock_item_id = %s", (cake["id"],))


def test_stock_is_kept_per_restaurant(client, device_h, shk_device_h):
    ghee = _stock_item("Ghee")
    push(client, device_h, [change("stock_items", ghee, "upsert"), change("stock_moves", _move(ghee["id"], "purchase", 5000))])
    foreign = dict(_move(ghee["id"], "wastage", -5000), client_id=CLIENT_ID, device_id=SHK_DEVICE)
    assert len(push(client, shk_device_h, [change("stock_moves", foreign)], device_id=SHK_DEVICE)["rejected"]) == 1
    seen = client.get("/api/v1/sync/pull", headers=shk_device_h).json()["changes"]
    assert all(x["stock_item_id"] != ghee["id"] for x in seen["stock_levels"])
    assert all(x["id"] != ghee["id"] for x in seen["stock_items"])
    # the Marwar level is untouched
    mine = client.get("/api/v1/sync/pull", headers=device_h).json()["changes"]
    assert _level(mine, ghee["id"]) == 5000
