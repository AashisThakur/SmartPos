"""Idempotent schema changes applied at server start, for databases created
from an older schema.sql (fresh databases already have them)."""
from __future__ import annotations

import logging
from pathlib import Path

from .db import transaction

log = logging.getLogger("marwar.migrate")

SCHEMA_SQL = Path(__file__).resolve().parent.parent / "schema.sql"

STEPS = [
    # 2026-12: FSSAI licence number on the outlet (printed on bills)
    """ALTER TABLE outlets ADD COLUMN IF NOT EXISTS fssai text DEFAULT ''
           CHECK (fssai IS NULL OR fssai = '' OR fssai ~ '^[0-9]{14}$')""",
    # 2026-12: "online" payment method (paid on Zomato, Swiggy or a payment link)
    """DO $$
       BEGIN
           IF NOT EXISTS (SELECT 1 FROM pg_constraint
                          WHERE conrelid = 'payments'::regclass AND conname = 'payments_method_check'
                            AND pg_get_constraintdef(oid) LIKE '%online%') THEN
               ALTER TABLE payments DROP CONSTRAINT IF EXISTS payments_method_check;
               ALTER TABLE payments ADD CONSTRAINT payments_method_check
                   CHECK (method IN ('cash', 'upi', 'card', 'online'));
           END IF;
       END$$""",
]

ONLINE_TABLES = ("online_orders", "wa_chats")


def _online_tables_sql() -> str:
    """The online-orders section of schema.sql (tables and index)."""
    text = SCHEMA_SQL.read_text()
    start = text.index("CREATE TABLE online_orders")
    end = text.index("-- ---------------------------------------------------------------------------\n-- Insert-only")
    return text[start:end]


def _create_online_tables(cur) -> None:
    # 2026-12: online orders and WhatsApp chats
    cur.execute("SELECT to_regclass('online_orders') IS NOT NULL AS ok")
    if cur.fetchone()["ok"]:
        return
    cur.execute(_online_tables_sql())
    for t in ONLINE_TABLES:
        cur.execute(f"ALTER TABLE {t} ENABLE ROW LEVEL SECURITY")
        cur.execute(f"ALTER TABLE {t} FORCE ROW LEVEL SECURITY")
        cur.execute(f"""CREATE POLICY tenant_isolation ON {t}
                        USING (client_id = current_client()) WITH CHECK (client_id = current_client())""")
        cur.execute(f"GRANT SELECT, INSERT, UPDATE ON {t} TO marwar_app")


def _create_kitchen_table(cur) -> None:
    # 2026-12: kitchen display progress per order line
    cur.execute("SELECT to_regclass('kot_line_status') IS NOT NULL AS ok")
    if cur.fetchone()["ok"]:
        return
    text = SCHEMA_SQL.read_text()
    start = text.index("CREATE TABLE kot_line_status")
    cur.execute(text[start:text.index(");", start) + 2])
    for line in text.splitlines():
        if line.startswith("CREATE INDEX kot_line_status_"):
            cur.execute(line)
    cur.execute("ALTER TABLE kot_line_status ENABLE ROW LEVEL SECURITY")
    cur.execute("ALTER TABLE kot_line_status FORCE ROW LEVEL SECURITY")
    cur.execute("""CREATE POLICY tenant_isolation ON kot_line_status
                    USING (client_id = current_client()) WITH CHECK (client_id = current_client())""")
    cur.execute("GRANT SELECT, INSERT, UPDATE ON kot_line_status TO marwar_app")


INVENTORY_TABLES = ("stock_items", "recipe_lines", "stock_moves", "stock_levels")


def _create_inventory_tables(cur) -> None:
    # 2026-12: inventory (stock items, recipes, stock moves, levels)
    cur.execute("SELECT to_regclass('stock_items') IS NOT NULL AS ok")
    if cur.fetchone()["ok"]:
        return
    text = SCHEMA_SQL.read_text()
    start = text.index("CREATE TABLE stock_items")
    cur.execute(text[start:text.index("-- end of inventory", start)])
    for t in INVENTORY_TABLES:
        cur.execute(f"ALTER TABLE {t} ENABLE ROW LEVEL SECURITY")
        cur.execute(f"ALTER TABLE {t} FORCE ROW LEVEL SECURITY")
        cur.execute(f"""CREATE POLICY tenant_isolation ON {t}
                        USING (client_id = current_client()) WITH CHECK (client_id = current_client())""")
    cur.execute("GRANT SELECT, INSERT, UPDATE ON stock_items, recipe_lines, stock_levels TO marwar_app")
    cur.execute("GRANT SELECT, INSERT ON stock_moves TO marwar_app")
    cur.execute("""CREATE TRIGGER stock_moves_insert_only BEFORE UPDATE OR DELETE OR TRUNCATE ON stock_moves
                   FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation()""")


def run() -> None:
    try:
        with transaction(admin=True) as cur:
            for sql in STEPS:
                cur.execute(sql)
            _create_online_tables(cur)
            _create_kitchen_table(cur)
            _create_inventory_tables(cur)
    except Exception:  # noqa: BLE001 - a failed migration must not stop the server
        log.exception("schema migration failed")
