"""Restaurant onboarding: the admin API creates a client, outlet and first owner;
a counter joins with only the code and key."""
import re

import pytest

from app import config
from app.util import gstin_valid

from .conftest import ADMIN_KEY, CLIENT_ID, OUTLET_ID, new_id

A = {"X-Admin-Key": ADMIN_KEY}
BASE = {"name": "Shree Annapurna Bhojnalaya", "address": "12 MI Road, Jaipur", "phone": "+91 98290 00000",
        "gstin": "27AAPFU0939F1ZV", "fssai": "12345678901234", "gst_rate_bp": 500,
        "owner_name": "Ramesh", "owner_pin": "4321"}


def create(client, **kw):
    return client.post("/api/v1/admin/clients", json={**BASE, **kw}, headers=A)


def enrol(client, code, key, outlet_id=None):
    body = {"client_code": code, "enroll_key": key, "device_id": new_id(), "device_name": "Counter"}
    if outlet_id:
        body["outlet_id"] = outlet_id
    return client.post("/api/v1/auth/device", json=body)


def test_gstin_check_character():
    assert gstin_valid("27AAPFU0939F1ZV")
    assert not gstin_valid("27AAPFU0939F1ZW")  # one character off
    assert not gstin_valid("27AAPFU0939F1Z")


def test_admin_api_needs_the_key(client, monkeypatch):
    assert client.get("/api/v1/admin/clients").status_code == 401
    assert client.get("/api/v1/admin/clients", headers={"X-Admin-Key": "wrong-key-wrong"}).status_code == 401
    monkeypatch.setattr(config, "ADMIN_KEY", "")
    assert client.get("/api/v1/admin/clients", headers=A).status_code == 404


def test_new_restaurant_end_to_end(client):
    r = create(client, code="")
    assert r.status_code == 201, r.text
    c = r.json()
    assert c["code"] == "SHREEANNAP" and c["bill_prefix"] == "SHRE"
    assert re.fullmatch(r"[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}", c["enroll_key"])

    # the owner signs in to the web dashboard
    login = client.post("/api/v1/auth/login", json={"client_code": c["code"], "user_name": "ramesh", "pin": "4321"})
    assert login.status_code == 200, login.text
    me = client.get("/api/v1/me", headers={"Authorization": f"Bearer {login.json()['token']}"}).json()
    assert me["outlets"][0]["fssai"] == "12345678901234" and me["outlets"][0]["gstin"] == "27AAPFU0939F1ZV"

    # a counter joins with only the code and key, and learns its outlet
    e = enrol(client, c["code"].lower(), c["enroll_key"])
    assert e.status_code == 200, e.text
    assert e.json()["client_id"] == c["id"] and e.json()["outlet_id"] == c["outlet_id"]
    assert e.json()["client"]["name"] == BASE["name"]
    h = {"Authorization": f"Bearer {e.json()['token']}"}
    ch = client.get("/api/v1/sync/pull", headers=h).json()["changes"]
    assert [u["name"] for u in ch["users"]] == ["Ramesh"]
    assert [o["bill_prefix"] for o in ch["outlets"]] == ["SHRE"]
    assert ch["items"] == [] and ch["restaurant_tables"] == []  # an empty restaurant, nothing from the demo

    # a counter still holding the demo outlet id lands on the restaurant's own outlet
    e2 = enrol(client, c["code"], c["enroll_key"], outlet_id=OUTLET_ID)
    assert e2.status_code == 200 and e2.json()["outlet_id"] == c["outlet_id"]

    listed = {x["code"]: x for x in client.get("/api/v1/admin/clients", headers=A).json()["clients"]}
    row = listed[c["code"]]
    assert (row["staff"], row["dishes"], row["devices"], row["bills"]) == (1, 0, 2, 0)
    assert row["last_seen_at"]
    assert listed["MARWAR"]["staff"] > 0


def test_codes_are_unique_and_derived_codes_get_a_number(client):
    a = create(client, name="Raj Dhaba", code="").json()
    b = create(client, name="Raj Dhaba", code="").json()
    assert (a["code"], b["code"]) == ("RAJDHABA", "RAJDHABA2")
    r = create(client, name="Another", code="rajdhaba")
    assert r.status_code == 409 and r.json()["detail"]["field"] == "code"


@pytest.mark.parametrize("field,value", [
    ("gstin", "27AAPFU0939F1ZW"), ("fssai", "1234"), ("owner_pin", "12a4"), ("owner_pin", "12345"),
    ("name", "A"), ("bill_prefix", "MRW/1"), ("gst_rate_bp", 700), ("code", "a b"), ("owner_name", " "),
])
def test_bad_details_are_rejected_with_the_field(client, field, value):
    r = create(client, **{field: value})
    assert r.status_code == 400, r.text
    assert r.json()["detail"]["field"] == field


def test_new_key_stops_old_links_but_not_connected_counters(client):
    c = create(client, code="KEYTEST").json()
    e = enrol(client, "KEYTEST", c["enroll_key"])
    h = {"Authorization": f"Bearer {e.json()['token']}"}
    r = client.post(f"/api/v1/admin/clients/{c['id']}/enroll-key", headers=A)
    assert r.status_code == 200
    new_key = r.json()["enroll_key"]
    assert new_key != c["enroll_key"]
    assert enrol(client, "KEYTEST", c["enroll_key"]).status_code == 401
    assert enrol(client, "KEYTEST", new_key).status_code == 200
    assert client.get("/api/v1/sync/pull", headers=h).status_code == 200
    assert client.post(f"/api/v1/admin/clients/{new_id()}/enroll-key", headers=A).status_code == 404


def test_demo_restaurant_is_untouched(client, device_h):
    ch = client.get("/api/v1/sync/pull", headers=device_h).json()["changes"]
    assert {u["client_id"] for u in ch["users"]} == {CLIENT_ID}
