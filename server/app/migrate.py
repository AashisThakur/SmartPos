"""Idempotent schema changes applied at server start, for databases created
from an older schema.sql (fresh databases already have them)."""
from __future__ import annotations

import logging

from .db import transaction

log = logging.getLogger("marwar.migrate")

STEPS = [
    # 2026-12: FSSAI licence number on the outlet (printed on bills)
    """ALTER TABLE outlets ADD COLUMN IF NOT EXISTS fssai text DEFAULT ''
           CHECK (fssai IS NULL OR fssai = '' OR fssai ~ '^[0-9]{14}$')""",
]


def run() -> None:
    try:
        with transaction(admin=True) as cur:
            for sql in STEPS:
                cur.execute(sql)
    except Exception:  # noqa: BLE001 - a failed migration must not stop the server
        log.exception("schema migration failed")
