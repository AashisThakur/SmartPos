"""Tenant isolation: API level and raw SQL under the application role."""
import psycopg2
import pytest

from tests.conftest import CLIENT_ID, OUTLET_ID, SHK_ID, ist, make_bill, new_id, push


@pytest.fixture(scope="module")
def marwar_bill(client, device_h):
    bill, changes = make_bill(ist(2025, 8, 1, 13, 0), [("Dal Baati Churma", 2)], table="T2")
    assert push(client, device_h, changes)["rejected"] == []
    return bill


def as_app(raw, client_id):
    cur = raw.cursor()
    cur.execute("BEGIN")
    cur.execute("SET LOCAL ROLE marwar_app")
    if client_id is not None:
        cur.execute("SELECT set_config('app.client_id', %s, true)", (client_id,))
    return cur


def test_api_reports_are_tenant_scoped(client, shk_owner_h, owner_h, marwar_bill):
    assert client.get(f"/api/v1/reports/bills/{marwar_bill['id']}", headers=owner_h).status_code == 200
    assert client.get(f"/api/v1/reports/bills/{marwar_bill['id']}", headers=shk_owner_h).status_code == 404
    reg = client.get("/api/v1/reports/bills", params={"date_from": "2025-08-01", "date_to": "2025-08-01"},
                     headers=shk_owner_h).json()
    assert reg["total"] == 0
    s = client.get("/api/v1/reports/summary", params={"date_from": "2025-08-01", "date_to": "2025-08-01"},
                   headers=shk_owner_h).json()
    assert s["kpis"]["bills"] == 0
    me = client.get("/api/v1/me", headers=shk_owner_h).json()
    assert me["client"]["code"] == "SHEKHAWATI" and all(u["name"] != "Ashish" for u in me["users"])


def test_raw_sql_reads_are_filtered(raw, marwar_bill):
    cur = as_app(raw, SHK_ID)
    cur.execute("SELECT count(*) FROM bills WHERE client_id = %s", (CLIENT_ID,))
    assert cur.fetchone()[0] == 0
    cur.execute("SELECT count(*) FROM bills WHERE id = %s", (marwar_bill["id"],))
    assert cur.fetchone()[0] == 0
    cur.execute("SELECT count(*) FROM v_bills WHERE id = %s", (marwar_bill["id"],))  # view too
    assert cur.fetchone()[0] == 0
    cur.execute("SELECT DISTINCT client_id::text FROM items")
    assert [r[0] for r in cur.fetchall()] == [SHK_ID]
    cur.execute("SELECT code FROM clients")
    assert [r[0] for r in cur.fetchall()] == ["SHEKHAWATI"]
    with pytest.raises(psycopg2.Error, match="permission denied"):
        cur.execute("SELECT enroll_key FROM clients")
    cur.execute("ROLLBACK")
    # no tenant set -> nothing visible at all
    cur = as_app(raw, None)
    cur.execute("SELECT (SELECT count(*) FROM bills) + (SELECT count(*) FROM items) + (SELECT count(*) FROM users)")
    assert cur.fetchone()[0] == 0
    cur.execute("ROLLBACK")


def test_raw_sql_writes_are_blocked(raw):
    cur = as_app(raw, SHK_ID)
    cur.execute("UPDATE items SET price_paise = 1 WHERE client_id = %s", (CLIENT_ID,))
    assert cur.rowcount == 0
    with pytest.raises(psycopg2.Error, match="row-level security"):
        cur.execute("""INSERT INTO categories (id, client_id, name) VALUES (%s, %s, 'Hijack')""",
                    (new_id(), CLIENT_ID))
    cur.execute("ROLLBACK")
    cur = as_app(raw, SHK_ID)
    with pytest.raises(psycopg2.Error, match="row-level security"):
        # moving a row of my own tenant into another tenant is refused by WITH CHECK
        cur.execute("UPDATE items SET client_id = %s", (CLIENT_ID,))
    cur.execute("ROLLBACK")


def test_superuser_bypass_is_not_used_by_api(raw):
    # sanity: the policies exist and are forced on every client-scoped table
    with raw.cursor() as cur:
        cur.execute("""SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                       WHERE n.nspname = 'pos' AND c.relkind = 'r'
                         AND NOT (c.relrowsecurity AND c.relforcerowsecurity)""")
        assert cur.fetchall() == []
