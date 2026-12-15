"""Column specs for every syncable entity (contract columns only) + payload coercion."""
from __future__ import annotations

import json
import uuid
from typing import Any, Dict

# kind: "master"   -> upsert, last-write-wins by server receipt time
#       "lww"      -> upsert, keep the row with the newer updated_at
#       "insert"   -> insert-only, ON CONFLICT (id) DO NOTHING
# The dict order below is also the dependency order used when applying a push batch.
SPECS: Dict[str, tuple] = {
    "outlets": ("master", {
        "id": "uuid", "client_id": "uuid", "name": "text", "address": "text", "gstin": "text",
        "fssai": "text", "phone": "text", "bill_prefix": "text", "gst_rate_bp": "int", "updated_at": "ts"}),
    "users": ("master", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "name": "text", "role": "text",
        "pin_hash": "text", "active": "bool", "updated_at": "ts"}),
    "devices": ("master", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "name": "text", "platform": "text",
        "last_seen_at": "ts"}),
    "restaurant_tables": ("master", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "name": "text", "area": "text",
        "seats": "int", "sort_order": "int", "active": "bool", "updated_at": "ts"}),
    "categories": ("master", {
        "id": "uuid", "client_id": "uuid", "name": "text", "name_hi": "text", "color": "text",
        "sort_order": "int", "active": "bool", "updated_at": "ts"}),
    "items": ("master", {
        "id": "uuid", "client_id": "uuid", "category_id": "uuid", "name": "text", "name_hi": "text",
        "price_paise": "int", "tax_rate_bp": "int", "is_veg": "bool", "active": "bool",
        "sort_order": "int", "updated_at": "ts"}),
    "item_price_history": ("insert", {
        "id": "uuid", "client_id": "uuid", "item_id": "uuid", "old_price_paise": "int",
        "new_price_paise": "int", "changed_by": "uuid", "changed_at": "ts"}),
    "stock_items": ("master", {
        "id": "uuid", "client_id": "uuid", "item_id": "uuid", "name": "text", "name_hi": "text", "unit": "text",
        "low_level": "int", "stop_at_zero": "bool", "cost_paise": "int", "cost_qty": "int", "active": "bool",
        "updated_at": "ts"}),
    "recipe_lines": ("master", {
        "id": "uuid", "client_id": "uuid", "item_id": "uuid", "stock_item_id": "uuid", "qty": "int",
        "active": "bool", "updated_at": "ts"}),
    "bill_number_blocks": ("insert", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "device_id": "uuid", "fy": "text",
        "start_no": "int", "end_no": "int", "created_at": "ts"}),
    "orders": ("lww", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "device_id": "uuid", "table_id": "uuid",
        "order_type": "text", "covers": "int", "status": "text", "opened_by": "uuid", "opened_at": "ts",
        "closed_at": "ts", "updated_at": "ts"}),
    "kots": ("insert", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "order_id": "uuid", "device_id": "uuid",
        "kot_no": "int", "created_by": "uuid", "created_at": "ts"}),
    "order_lines": ("lww", {
        "id": "uuid", "client_id": "uuid", "order_id": "uuid", "item_id": "uuid", "item_name": "text",
        "unit_price_paise": "int", "tax_rate_bp": "int", "qty": "int", "note": "text", "kot_id": "uuid",
        "status": "text", "created_by": "uuid", "created_at": "ts", "updated_at": "ts"}),
    "kot_line_status": ("lww", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "kot_id": "uuid", "order_id": "uuid",
        "state": "text", "done_at": "ts", "served_at": "ts", "device_id": "uuid", "updated_at": "ts"}),
    "bills": ("insert", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "device_id": "uuid", "order_id": "uuid",
        "fy": "text", "bill_no": "int", "bill_number": "text", "table_name": "text", "order_type": "text",
        "subtotal_paise": "int", "discount_kind": "text", "discount_value": "int", "discount_paise": "int",
        "discount_reason": "text", "discount_approved_by": "uuid", "taxable_paise": "int",
        "cgst_paise": "int", "sgst_paise": "int", "round_off_paise": "int", "total_paise": "int",
        "created_by": "uuid", "created_at": "ts"}),
    "bill_lines": ("insert", {
        "id": "uuid", "client_id": "uuid", "bill_id": "uuid", "item_id": "uuid", "item_name": "text",
        "qty": "int", "unit_price_paise": "int", "tax_rate_bp": "int", "gross_paise": "int",
        "discount_paise": "int", "taxable_paise": "int", "tax_paise": "int"}),
    "payments": ("insert", {
        "id": "uuid", "client_id": "uuid", "bill_id": "uuid", "method": "text", "amount_paise": "int",
        "reference": "text", "created_by": "uuid", "created_at": "ts"}),
    "voids": ("insert", {
        "id": "uuid", "client_id": "uuid", "bill_id": "uuid", "reason": "text", "voided_by": "uuid",
        "approved_by": "uuid", "device_id": "uuid", "created_at": "ts"}),
    "stock_moves": ("insert", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "device_id": "uuid", "stock_item_id": "uuid",
        "kind": "text", "qty": "int", "cost_paise": "int", "ref_id": "uuid", "note": "text", "created_by": "uuid",
        "created_at": "ts"}),
    "audit_log": ("insert", {
        "id": "uuid", "client_id": "uuid", "outlet_id": "uuid", "device_id": "uuid", "user_id": "uuid",
        "action": "text", "entity": "text", "entity_id": "text", "before_json": "json",
        "after_json": "json", "created_at": "ts", "prev_hash": "text", "hash": "text"}),
}

ENTITY_RANK = {name: i for i, name in enumerate(SPECS)}
PULL_ENTITIES = ("outlets", "users", "restaurant_tables", "categories", "items",
                 "orders", "kots", "order_lines", "kot_line_status",
                 "stock_items", "recipe_lines", "stock_moves")


class CoercionError(ValueError):
    pass


def _coerce(col: str, typ: str, v: Any) -> Any:
    if v is None:
        return None
    if typ == "uuid":
        if v == "":
            return None
        try:
            return str(uuid.UUID(str(v)))
        except ValueError:
            raise CoercionError(f"{col}: not a UUID")
    if typ == "text":
        if isinstance(v, (dict, list, bool)):
            raise CoercionError(f"{col}: expected string")
        return str(v)
    if typ == "int":
        if isinstance(v, bool):
            raise CoercionError(f"{col}: expected integer")
        if isinstance(v, int):
            return v
        if isinstance(v, float) and v.is_integer():
            return int(v)
        if isinstance(v, str) and v.strip().lstrip("-").isdigit():
            return int(v)
        raise CoercionError(f"{col}: expected integer (paise / basis points), got {v!r}")
    if typ == "bool":
        if isinstance(v, bool):
            return v
        if v in (0, 1):
            return bool(v)
        raise CoercionError(f"{col}: expected boolean")
    if typ == "ts":
        if not isinstance(v, str) or not v:
            raise CoercionError(f"{col}: expected ISO-8601 string")
        return v
    if typ == "json":
        if isinstance(v, str):
            return v
        return json.dumps(v, separators=(",", ":"), ensure_ascii=False)
    raise CoercionError(f"{col}: unknown type {typ}")


def coerce_row(entity: str, payload: Dict[str, Any]) -> Dict[str, Any]:
    """Keep only contract columns present in the payload, coerced to DB-friendly types."""
    if not isinstance(payload, dict):
        raise CoercionError("payload must be an object")
    _, cols = SPECS[entity]
    row = {c: _coerce(c, t, payload[c]) for c, t in cols.items() if c in payload}
    if not row.get("id"):
        raise CoercionError("payload.id is required")
    return row
