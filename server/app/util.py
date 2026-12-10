"""Small shared helpers: ISO timestamps, JSON conversion, hashing."""
from __future__ import annotations

import hashlib
import uuid
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Optional

UTC = timezone.utc
IST = timezone(timedelta(hours=5, minutes=30), "Asia/Kolkata")


def iso(dt: Optional[datetime]) -> Optional[str]:
    """Canonical contract timestamp: UTC, millisecond precision, trailing Z."""
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=UTC)
    dt = dt.astimezone(UTC)
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + f"{dt.microsecond // 1000:03d}Z"


def now_utc() -> datetime:
    return datetime.now(UTC)


def jsonable(v: Any) -> Any:
    if isinstance(v, datetime):
        return iso(v)
    if isinstance(v, date):
        return v.isoformat()
    if isinstance(v, Decimal):
        return int(v) if v == v.to_integral_value() else float(v)
    if isinstance(v, uuid.UUID):
        return str(v)
    if isinstance(v, dict):
        return {k: jsonable(x) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [jsonable(x) for x in v]
    return v


def sha256_hex(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def pin_hash(user_id: str, pin: str) -> str:
    return sha256_hex(f"{user_id}:{pin}")


def audit_hash(prev_hash: str, id: str, action: str, entity: str, entity_id: str,
               created_at: str, after_json: Optional[str]) -> str:
    """Contract: sha256_hex(prev|id|action|entity|entity_id|created_at|(after_json or ""))."""
    return sha256_hex("|".join([prev_hash, id, action, entity, entity_id, created_at, after_json or ""]))


def parse_uuid(v: Any) -> str:
    return str(uuid.UUID(str(v)))


def ist_day_bounds(d: date):
    """[start, end) of an Asia/Kolkata calendar day as aware datetimes."""
    start = datetime(d.year, d.month, d.day, tzinfo=IST)
    return start, start + timedelta(days=1)


def today_ist() -> date:
    return datetime.now(IST).date()
