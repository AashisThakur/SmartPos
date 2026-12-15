"""Sync endpoints: push, pull, bill-number block reservation."""
from __future__ import annotations

import re
import uuid
from datetime import datetime
from typing import Any, Dict, List, Optional

import psycopg2
from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from .auth import Principal, require_device
from .billmath import validate_bill
from .db import enter_tenant, transaction
from .tables import ENTITY_RANK, PULL_ENTITIES, SPECS, CoercionError, coerce_row
from .util import iso, jsonable, now_utc, parse_uuid

router = APIRouter(prefix="/api/v1")

MAX_CHANGES = 2000
FY_RE = re.compile(r"^\d{4}-\d{2}$")


class Change(BaseModel):
    change_id: str
    entity: str
    op: str = "insert"
    payload: Dict[str, Any]
    created_at: Optional[str] = None


class PushIn(BaseModel):
    device_id: str
    changes: List[Change] = Field(default_factory=list)


class ReserveIn(BaseModel):
    outlet_id: str
    device_id: str
    fy: str
    size: int = 100


class Reject(Exception):
    pass


def _pg_message(e: psycopg2.Error) -> str:
    diag = getattr(e, "diag", None)
    msg = (diag.message_primary if diag and diag.message_primary else str(e)).strip()
    detail = diag.message_detail if diag and diag.message_detail else None
    return f"{msg} ({detail})" if detail else msg


def _upsert_sql(entity: str, row: Dict[str, Any]) -> str:
    kind, _ = SPECS[entity]
    cols = list(row)
    collist = ", ".join(cols)
    vals = ", ".join(f"%({c})s" for c in cols)
    base = f"INSERT INTO {entity} ({collist}) VALUES ({vals}) ON CONFLICT (id) DO "
    if kind == "insert":
        return base + "NOTHING"
    sets = ", ".join(f"{c} = EXCLUDED.{c}" for c in cols if c not in ("id", "client_id"))
    sets = (sets + ", " if sets else "") + "server_updated_at = now()"
    sql = base + f"UPDATE SET {sets}"
    if kind == "lww":
        sql += f" WHERE {entity}.updated_at < EXCLUDED.updated_at"
    return sql


@router.post("/sync/push")
def push(body: PushIn, p: Principal = Depends(require_device)):
    try:
        device_id = parse_uuid(body.device_id)
    except ValueError:
        raise HTTPException(400, "device_id must be a UUID")
    if device_id != p.device_id:
        raise HTTPException(403, "device_id does not match token")
    if len(body.changes) > MAX_CHANGES:
        raise HTTPException(413, f"at most {MAX_CHANGES} changes per push")

    accepted: List[str] = []
    rejected: List[Dict[str, str]] = []

    # Bill lines of this batch grouped by bill, so bills can be validated on arrival.
    lines_by_bill: Dict[str, List[Dict[str, Any]]] = {}
    for ch in body.changes:
        if ch.entity == "bill_lines" and isinstance(ch.payload, dict):
            lines_by_bill.setdefault(str(ch.payload.get("bill_id", "")).lower(), []).append(ch.payload)

    # Stable sort into dependency order (parents before children).
    ordered = sorted(enumerate(body.changes), key=lambda t: (ENTITY_RANK.get(t[1].entity, 999), t[0]))
    new_bills: set = set()
    rejected_bills: set = set()

    with transaction(p.client_id) as cur:
        cur.execute("UPDATE devices SET last_seen_at = now() WHERE id = %s", (device_id,))
        for _, ch in ordered:
            cid = ch.change_id
            try:
                try:
                    cid = parse_uuid(ch.change_id)
                except ValueError:
                    raise Reject("change_id must be a UUID")
                if ch.entity not in SPECS:
                    raise Reject(f"unknown or non-syncable entity {ch.entity!r}")
                kind, _ = SPECS[ch.entity]
                op = (ch.op or "insert").lower()
                if op not in ("insert", "update", "upsert"):
                    raise Reject(f"op {ch.op!r} not supported")
                if kind == "insert" and op != "insert":
                    raise Reject(f"{ch.entity} is insert-only")
                try:
                    row = coerce_row(ch.entity, ch.payload)
                except CoercionError as e:
                    raise Reject(str(e))
                if row.get("client_id") != p.client_id:
                    raise Reject("payload.client_id does not match token client")
            except Reject as e:
                if ch.entity == "bills" and isinstance(ch.payload, dict):
                    rejected_bills.add(str(ch.payload.get("id", "")).lower())
                rejected.append({"change_id": ch.change_id, "error": str(e)})
                continue

            cur.execute("SAVEPOINT change")
            try:
                cur.execute("""INSERT INTO sync_receipts (change_id, client_id, device_id, entity)
                               VALUES (%s, %s, %s, %s) ON CONFLICT (change_id) DO NOTHING
                               RETURNING change_id""", (cid, p.client_id, device_id, ch.entity))
                if cur.fetchone() is None:
                    # already applied earlier: report accepted, apply nothing
                    cur.execute("RELEASE SAVEPOINT change")
                    accepted.append(ch.change_id)
                    continue
                _apply(cur, ch.entity, row, lines_by_bill, new_bills, rejected_bills, p.client_id)
                cur.execute("RELEASE SAVEPOINT change")
                accepted.append(ch.change_id)
            except (Reject, CoercionError, psycopg2.Error) as e:
                cur.execute("ROLLBACK TO SAVEPOINT change")
                if ch.entity == "bills":
                    rejected_bills.add(row["id"])
                msg = _pg_message(e) if isinstance(e, psycopg2.Error) else str(e)
                rejected.append({"change_id": ch.change_id, "error": msg})
    return {"accepted": accepted, "rejected": rejected, "server_time": iso(now_utc())}


def _apply(cur, entity, row, lines_by_bill, new_bills, rejected_bills, client_id):
    if entity == "bills":
        cur.execute("SELECT 1 FROM bills WHERE id = %s", (row["id"],))
        if cur.fetchone():
            return  # same bill re-sent under another change_id: nothing to do
        lines = []
        seen = set()
        for lp in lines_by_bill.get(row["id"], []):
            lr = coerce_row("bill_lines", lp)
            if lr.get("client_id") != client_id:
                raise Reject("a bill_line of this bill has a foreign client_id")
            if lr["id"] not in seen:
                seen.add(lr["id"])
                lines.append(lr)
        err = validate_bill(row, lines)
        if err:
            raise Reject(f"bill maths mismatch: {err}")
        cur.execute(_upsert_sql(entity, row), row)
        new_bills.add(row["id"])
        return
    if entity == "bill_lines":
        bill_id = row.get("bill_id")
        if bill_id in rejected_bills:
            raise Reject("parent bill was rejected")
        if bill_id not in new_bills:
            cur.execute("SELECT 1 FROM bill_lines WHERE id = %s", (row["id"],))
            if cur.fetchone():
                return  # duplicate of an already-stored line
            raise Reject("bill_lines must be pushed in the same batch as their bill "
                         "(bill missing or already finalised)")
    if entity == "audit_log":
        row = dict(row)
        row_created = row.get("created_at")
        cur.execute(_upsert_sql(entity, {**row, "created_at_raw": row_created}),
                    {**row, "created_at_raw": row_created})
        return
    kind, _ = SPECS[entity]
    if kind == "lww" and not row.get("updated_at"):
        raise Reject(f"updated_at is required for {entity}")
    cur.execute(_upsert_sql(entity, row), row)


def _parse_since(since: Optional[str]) -> Optional[str]:
    if not since or not since.strip():
        return None
    s = since.strip()
    # a "+05:30" offset arrives as " 05:30" when the client forgot to URL-encode "+"
    m = re.match(r"^(.*T[0-9:.]+) (\d{2}:?\d{2})$", s)
    return f"{m.group(1)}+{m.group(2)}" if m else s


# Running orders are shared between the devices of a client so every counter sees which
# tables are busy. Per entity: (change-time column, filter for a device's first pull).
# A first pull gets only *open* orders with their lines and KOTs, not the whole history;
# later pulls get every change (including orders being billed or cancelled).
_OPEN_ORDER = "order_id IN (SELECT id FROM orders WHERE status = 'open')"
PULL_FILTERS = {
    "orders": ("server_updated_at", "status = 'open'"),
    "kots": ("server_received_at", _OPEN_ORDER),
    "order_lines": ("server_updated_at", _OPEN_ORDER),
    "kot_line_status": ("server_updated_at", _OPEN_ORDER),
    # stock history: a new device gets the last few days; levels carry the totals
    "stock_moves": ("server_received_at", "created_at > now() - interval '3 days'"),
}


@router.get("/sync/pull")
def pull(since: Optional[str] = Query(None), p: Principal = Depends(require_device)):
    since_v = _parse_since(since)
    out: Dict[str, list] = {}
    with transaction(admin=True) as cur:
        # Cursor = start of the oldest in-flight transaction in this DB (incl. ours) minus 1µs:
        # anything committed later with server_updated_at >= cursor is still returned next time.
        cur.execute("""SELECT least(now(), coalesce((SELECT min(xact_start) FROM pg_stat_activity
                                                      WHERE datname = current_database()
                                                        AND xact_start IS NOT NULL), now()))
                              - interval '1 microsecond' AS cursor""")
        cursor = cur.fetchone()["cursor"]
        enter_tenant(cur, p.client_id)
        cur.execute("UPDATE devices SET last_seen_at = now() WHERE id = %s", (p.device_id,))
        for ent in PULL_ENTITIES:
            cols = ", ".join(SPECS[ent][1])
            ts_col, first_pull = PULL_FILTERS.get(ent, ("server_updated_at", "TRUE"))
            try:
                cur.execute(f"""SELECT {cols} FROM {ent}
                                WHERE CASE WHEN %(since)s::timestamptz IS NULL THEN {first_pull}
                                           ELSE {ts_col} > %(since)s::timestamptz END
                                ORDER BY {ts_col}, id""", {"since": since_v})
            except psycopg2.Error:
                raise HTTPException(400, "since must be an ISO-8601 timestamp")
            out[ent] = [jsonable(dict(r)) for r in cur.fetchall()]
        # running stock totals per outlet (kept by the server, never pushed)
        cur.execute("""SELECT client_id, outlet_id, stock_item_id, qty, server_updated_at AS updated_at
                       FROM stock_levels
                       WHERE %(since)s::timestamptz IS NULL OR server_updated_at > %(since)s::timestamptz
                       ORDER BY server_updated_at, stock_item_id""", {"since": since_v})
        out["stock_levels"] = [jsonable(dict(r)) for r in cur.fetchall()]
    # Floor to milliseconds (contract format) — flooring only widens the overlap, never skips rows.
    return {"server_time": iso(cursor), "changes": out}


@router.post("/bill-blocks/reserve")
def reserve(body: ReserveIn, p: Principal = Depends(require_device)):
    try:
        outlet_id, device_id = parse_uuid(body.outlet_id), parse_uuid(body.device_id)
    except ValueError:
        raise HTTPException(400, "outlet_id and device_id must be UUIDs")
    if device_id != p.device_id:
        raise HTTPException(403, "device_id does not match token")
    if not FY_RE.match(body.fy or ""):
        raise HTTPException(400, "fy must look like 2026-27")
    if not 1 <= body.size <= 10000:
        raise HTTPException(400, "size must be between 1 and 10000")
    with transaction(p.client_id) as cur:
        cur.execute("SELECT 1 FROM outlets WHERE id = %s", (outlet_id,))
        if not cur.fetchone():
            raise HTTPException(404, "outlet not found")
        # serialise reservations per outlet + FY
        cur.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))", (f"blocks:{outlet_id}:{body.fy}",))
        cur.execute("""SELECT greatest(
                          (SELECT coalesce(max(end_no), 0) FROM bill_number_blocks WHERE outlet_id = %(o)s AND fy = %(fy)s),
                          (SELECT coalesce(max(bill_no), 0) FROM bills WHERE outlet_id = %(o)s AND fy = %(fy)s)) AS hi""",
                    {"o": outlet_id, "fy": body.fy})
        start = cur.fetchone()["hi"] + 1
        bid = str(uuid.uuid4())
        cur.execute("""INSERT INTO bill_number_blocks (id, client_id, outlet_id, device_id, fy, start_no, end_no)
                       VALUES (%s, %s, %s, %s, %s, %s, %s)""",
                    (bid, p.client_id, outlet_id, device_id, body.fy, start, start + body.size - 1))
    return {"id": bid, "fy": body.fy, "start_no": start, "end_no": start + body.size - 1}
