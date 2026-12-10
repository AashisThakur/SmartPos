"""Shared fixtures. Tests run against the marwar_pos_test database (schema "pos" is recreated)."""
import itertools
import json
import os
import sys
import uuid
from datetime import datetime, timedelta
from pathlib import Path

import pytest

TEST_DSN = os.environ.get("MARWAR_TEST_DATABASE_URL", "dbname=marwar_pos_test")
os.environ["MARWAR_DATABASE_URL"] = TEST_DSN
os.environ["MARWAR_JWT_SECRET"] = "test-secret-not-for-production"
os.environ["MARWAR_DEV_MODE"] = "0"
ADMIN_KEY = "test-admin-key-0123"
os.environ["MARWAR_ADMIN_KEY"] = ADMIN_KEY

SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

import seed  # noqa: E402
from app.billmath import LineIn, compute_bill, format_bill_number  # noqa: E402
from app.util import IST, iso  # noqa: E402

SEED = json.loads((SERVER.parent / "shared" / "seed.json").read_text())
CLIENT_ID = SEED["client"]["id"]
OUTLET_ID = SEED["outlet"]["id"]
DEVICE_ID = SEED["devices"][0]["id"]
USERS = {u["name"]: u for u in SEED["users"]}
USERS["Pooja"] = {"id": seed.did("user", "MARWAR", "Pooja"), "name": "Pooja"}
ITEMS = {i["name"]: i for i in SEED["items"]}
SHK_ID = seed.SHEKHAWATI["client"]["id"]
SHK_OUTLET = seed.did("outlet", "SHEKHAWATI", 1)
SHK_DEVICE = seed.did("device", "SHEKHAWATI", 1)

_bill_counters = {}


def next_bill_no(fy):
    c = _bill_counters.setdefault(fy, itertools.count(1))
    return next(c)


def new_id():
    return str(uuid.uuid4())


def ist(y, m, d, hh, mm, ss=0):
    return datetime(y, m, d, hh, mm, ss, tzinfo=IST)


def change(entity, payload, op="insert"):
    return {"change_id": new_id(), "entity": entity, "op": op, "payload": payload, "created_at": iso(datetime.now(IST))}


def make_bill(at, lines, *, discount=("none", 0), order_type="dine_in", table=None, covers=2, fy="2025-26",
              created_by="Ravi", approved_by=None, reason=None, client_id=CLIENT_ID, outlet_id=OUTLET_ID,
              device_id=DEVICE_ID, users=USERS, items=ITEMS, with_order=True, bill_no=None):
    """Build the push changes (order, bill, bill_lines) for a bill. lines = [(item_name, qty)]."""
    ts = iso(at)
    order_id = new_id() if with_order else None
    out = []
    if with_order:
        out.append(change("orders", {"id": order_id, "client_id": client_id, "outlet_id": outlet_id,
                                     "device_id": device_id, "table_id": None, "order_type": order_type,
                                     "covers": covers, "status": "billed", "opened_by": users[created_by]["id"],
                                     "opened_at": ts, "closed_at": ts, "updated_at": ts}))
    res = compute_bill([LineIn(q, items[n]["price_paise"], items[n]["tax_rate_bp"]) for n, q in lines], *discount)
    bill_id = new_id()
    no = bill_no or next_bill_no(fy)
    bill = {"id": bill_id, "client_id": client_id, "outlet_id": outlet_id, "device_id": device_id,
            "order_id": order_id, "fy": fy, "bill_no": no, "bill_number": format_bill_number("MRW", fy, no),
            "table_name": table, "order_type": order_type, "subtotal_paise": res.subtotal_paise,
            "discount_kind": discount[0], "discount_value": discount[1], "discount_paise": res.discount_paise,
            "discount_reason": reason, "discount_approved_by": users[approved_by]["id"] if approved_by else None,
            "taxable_paise": res.taxable_paise, "cgst_paise": res.cgst_paise, "sgst_paise": res.sgst_paise,
            "round_off_paise": res.round_off_paise, "total_paise": res.total_paise,
            "created_by": users[created_by]["id"], "created_at": ts}
    out.append(change("bills", bill))
    for (n, q), lo in zip(lines, res.lines):
        out.append(change("bill_lines", {
            "id": new_id(), "client_id": client_id, "bill_id": bill_id, "item_id": items[n]["id"], "item_name": n,
            "qty": q, "unit_price_paise": lo.unit_price_paise, "tax_rate_bp": lo.tax_rate_bp,
            "gross_paise": lo.gross_paise, "discount_paise": lo.discount_paise, "taxable_paise": lo.taxable_paise,
            "tax_paise": lo.tax_paise}))
    return bill, out


def payment(bill, method, amount=None, by="Ravi", client_id=CLIENT_ID):
    return change("payments", {"id": new_id(), "client_id": client_id, "bill_id": bill["id"], "method": method,
                               "amount_paise": amount if amount is not None else bill["total_paise"],
                               "reference": None, "created_by": USERS[by]["id"], "created_at": bill["created_at"]})


@pytest.fixture(scope="session", autouse=True)
def database():
    conn = seed.connect(TEST_DSN)
    assert conn.get_dsn_parameters()["dbname"].endswith("_test"), "refusing to reset a non-test database"
    seed.reset_schema(conn)
    data = seed.load_seed_json(conn)
    seed.load_marwar_extras(conn, data)
    seed.load_second_client(conn)
    conn.close()
    yield


@pytest.fixture(scope="session")
def client(database):
    from fastapi.testclient import TestClient
    from app.main import app
    with TestClient(app) as c:
        yield c


@pytest.fixture()
def raw():
    """Superuser connection (autocommit) for direct SQL checks."""
    conn = seed.connect(TEST_DSN)
    conn.autocommit = True
    yield conn
    conn.close()


def _device_token(client, code, key, device_id, outlet_id, name="Test device"):
    r = client.post("/api/v1/auth/device", json={"client_code": code, "enroll_key": key, "device_id": device_id,
                                                  "device_name": name, "outlet_id": outlet_id, "platform": "test"})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


def _owner_token(client, code, name, pin):
    r = client.post("/api/v1/auth/login", json={"client_code": code, "user_name": name, "pin": pin})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


@pytest.fixture(scope="session")
def device_h(client):
    return _device_token(client, "MARWAR", "demo-1234", DEVICE_ID, OUTLET_ID, "Counter 1")


@pytest.fixture(scope="session")
def owner_h(client):
    return _owner_token(client, "MARWAR", "Ashish", "1111")


@pytest.fixture(scope="session")
def shk_device_h(client):
    return _device_token(client, "SHEKHAWATI", "demo-5678", SHK_DEVICE, SHK_OUTLET, "Haveli Counter")


@pytest.fixture(scope="session")
def shk_owner_h(client):
    return _owner_token(client, "SHEKHAWATI", "Vikram", "5555")


def push(client, headers, changes, device_id=DEVICE_ID):
    r = client.post("/api/v1/sync/push", json={"device_id": device_id, "changes": changes}, headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


def new_device(client, name="Extra device"):
    did_ = new_id()
    return did_, _device_token(client, "MARWAR", "demo-1234", did_, OUTLET_ID, name)
