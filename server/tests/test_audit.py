"""Per-device audit hash chain: verify ok, detect tampering."""
from datetime import datetime, timedelta, timezone

from app.util import audit_hash
from tests.conftest import CLIENT_ID, OUTLET_ID, USERS, change, new_device, new_id, push


def chain(device_id, n, start=datetime(2025, 9, 1, 6, 0, tzinfo=timezone.utc), micro=False):
    prev, out = "GENESIS", []
    for i in range(n):
        at = start + timedelta(minutes=i, microseconds=123456 if micro else 0)
        ts = at.strftime("%Y-%m-%dT%H:%M:%S.%fZ") if micro else at.strftime("%Y-%m-%dT%H:%M:%S.") + f"{at.microsecond // 1000:03d}Z"
        aid = new_id()
        after = '{"n":%d,"note":"चाय"}' % i if i % 2 == 0 else None
        h = audit_hash(prev, aid, "test.event", "orders", f"ent-{i}", ts, after)
        out.append({"id": aid, "client_id": CLIENT_ID, "outlet_id": OUTLET_ID, "device_id": device_id,
                    "user_id": USERS["Meena"]["id"], "action": "test.event", "entity": "orders",
                    "entity_id": f"ent-{i}", "before_json": None, "after_json": after, "created_at": ts,
                    "prev_hash": prev, "hash": h})
        prev = h
    return out


def test_chain_verifies_ok(client, owner_h):
    dev, h = new_device(client, "Audit OK")
    entries = chain(dev, 6)
    assert push(client, h, [change("audit_log", e) for e in reversed(entries)], device_id=dev)["rejected"] == []
    r = client.get("/api/v1/audit/verify", params={"device_id": dev}, headers=owner_h).json()
    assert r["ok"] is True and r["entries"] == 6 and r["verified"] == 6 and r["head_hash"] == entries[-1]["hash"]
    allv = client.get("/api/v1/audit/verify", headers=owner_h).json()
    assert any(d["device_id"] == dev and d["ok"] for d in allv["devices"])


def test_chain_keeps_device_timestamp_string(client, owner_h):
    # microsecond timestamps as produced by Dart's toIso8601String() must still verify
    dev, h = new_device(client, "Audit micro")
    push(client, h, [change("audit_log", e) for e in chain(dev, 3, micro=True)], device_id=dev)
    assert client.get("/api/v1/audit/verify", params={"device_id": dev}, headers=owner_h).json()["ok"] is True


def test_tampering_detected(client, owner_h, raw):
    dev, h = new_device(client, "Audit tamper")
    entries = chain(dev, 5)
    push(client, h, [change("audit_log", e) for e in entries], device_id=dev)
    victim = entries[2]
    with raw.cursor() as cur:  # an attacker with superuser rights edits a row behind the app's back
        cur.execute("BEGIN")
        cur.execute("ALTER TABLE audit_log DISABLE TRIGGER audit_log_insert_only")
        cur.execute("UPDATE audit_log SET after_json = '{\"n\":999}' WHERE id = %s", (victim["id"],))
        cur.execute("ALTER TABLE audit_log ENABLE TRIGGER audit_log_insert_only")
        cur.execute("COMMIT")
    r = client.get("/api/v1/audit/verify", params={"device_id": dev}, headers=owner_h).json()
    assert r["ok"] is False and r["verified"] == 2
    assert r["broken_at"]["id"] == victim["id"] and "altered" in r["broken_at"]["reason"]
    assert client.get("/api/v1/audit/verify", headers=owner_h).json()["ok"] is False


def test_broken_link_detected(client, owner_h):
    dev, h = new_device(client, "Audit gap")
    entries = chain(dev, 5)
    # the device "loses" entry 2: entry 3 now points at a hash nobody has
    push(client, h, [change("audit_log", e) for i, e in enumerate(entries) if i != 2], device_id=dev)
    r = client.get("/api/v1/audit/verify", params={"device_id": dev}, headers=owner_h).json()
    assert r["ok"] is False and r["broken_at"]["id"] == entries[3]["id"] and r["verified"] == 2
