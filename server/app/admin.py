"""Platform admin: create restaurants (client + outlet + first owner) and hand
out their counter links. Protected by the MARWAR_ADMIN_KEY environment variable;
when it is not set the whole API answers 404."""
from __future__ import annotations

import re
import secrets
import time
import uuid
from typing import Optional

import psycopg2
from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel

from . import config
from .auth import constant_time_eq
from .db import enter_tenant, transaction
from .util import fssai_valid, gstin_valid, jsonable, pin_hash

router = APIRouter(prefix="/api/v1/admin")

GST_RATES = (0, 500, 1200, 1800)
_KEY_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"  # no 0/o, 1/l/i


def require_admin(x_admin_key: Optional[str] = Header(None)) -> None:
    if len(config.ADMIN_KEY) < 12:
        raise HTTPException(404, "not found")
    if not x_admin_key or not constant_time_eq(x_admin_key.strip(), config.ADMIN_KEY):
        time.sleep(1)  # slows down guessing
        raise HTTPException(401, "wrong admin key")


def new_enroll_key() -> str:
    return "-".join("".join(secrets.choice(_KEY_ALPHABET) for _ in range(4)) for _ in range(3))


class ClientIn(BaseModel):
    name: str
    code: str = ""
    outlet_name: str = ""
    address: str = ""
    phone: str = ""
    gstin: str = ""
    fssai: str = ""
    bill_prefix: str = ""
    gst_rate_bp: int = 500
    owner_name: str
    owner_pin: str


def _bad(field: str, msg: str):
    raise HTTPException(400, {"field": field, "message": msg})


def _clean(body: ClientIn) -> dict:
    name = " ".join(body.name.split())
    if not 2 <= len(name) <= 60:
        _bad("name", "Restaurant name: 2 to 60 letters")
    code = body.code.strip().upper()
    if code and not re.fullmatch(r"[A-Z0-9_-]{2,32}", code):
        _bad("code", "Restaurant code: 2 to 32 capital letters, digits, - or _")
    outlet = " ".join(body.outlet_name.split()) or name
    if len(outlet) > 60:
        _bad("outlet_name", "Outlet name: up to 60 letters")
    gstin = body.gstin.strip().upper().replace(" ", "")
    if gstin and not gstin_valid(gstin):
        _bad("gstin", "GSTIN is not valid: 15 characters, check for typing mistakes")
    fssai = body.fssai.strip().replace(" ", "")
    if fssai and not fssai_valid(fssai):
        _bad("fssai", "FSSAI licence number: 14 digits")
    prefix = body.bill_prefix.strip().upper()
    if prefix and not re.fullmatch(r"[A-Z0-9]{1,8}", prefix):
        _bad("bill_prefix", "Bill prefix: 1 to 8 capital letters or digits")
    if body.gst_rate_bp not in GST_RATES:
        _bad("gst_rate_bp", "GST rate: 0, 5, 12 or 18 %")
    owner = " ".join(body.owner_name.split())
    if not 1 <= len(owner) <= 40:
        _bad("owner_name", "Owner name: up to 40 letters")
    if not re.fullmatch(r"[0-9]{4}", body.owner_pin.strip()):
        _bad("owner_pin", "Owner PIN: 4 digits")
    return {"name": name, "code": code, "outlet": outlet, "address": body.address.strip()[:200],
            "phone": body.phone.strip()[:30], "gstin": gstin, "fssai": fssai, "prefix": prefix,
            "gst": body.gst_rate_bp, "owner": owner, "pin": body.owner_pin.strip()}


def _free_code(cur, base: str) -> str:
    base = (re.sub(r"[^A-Z0-9]", "", base.upper())[:10] or "R")
    if len(base) < 2:
        base += "R"
    code, n = base, 1
    while True:
        cur.execute("SELECT 1 FROM clients WHERE code = %s", (code,))
        if not cur.fetchone():
            return code
        n += 1
        code = f"{base}{n}"


_LIST_SQL = """
SELECT c.id::text, c.name, c.code, c.enroll_key, c.created_at,
       (SELECT count(*) FROM outlets o WHERE o.client_id = c.id) AS outlets,
       (SELECT count(*) FROM users u WHERE u.client_id = c.id AND u.active) AS staff,
       (SELECT count(*) FROM items i WHERE i.client_id = c.id AND i.active) AS dishes,
       (SELECT count(*) FROM restaurant_tables t WHERE t.client_id = c.id AND t.active) AS tables,
       (SELECT count(*) FROM devices d WHERE d.client_id = c.id) AS devices,
       (SELECT max(d.last_seen_at) FROM devices d WHERE d.client_id = c.id) AS last_seen_at,
       (SELECT count(*) FROM bills b WHERE b.client_id = c.id) AS bills
FROM clients c
"""


@router.get("/clients", dependencies=[Depends(require_admin)])
def list_clients():
    with transaction(admin=True) as cur:
        cur.execute(_LIST_SQL + " ORDER BY c.created_at DESC, c.code")
        return jsonable({"clients": cur.fetchall()})


@router.post("/clients", dependencies=[Depends(require_admin)], status_code=201)
def create_client(body: ClientIn):
    v = _clean(body)
    client_id, outlet_id, owner_id = (str(uuid.uuid4()) for _ in range(3))
    key = new_enroll_key()
    try:
        with transaction(admin=True) as cur:
            if v["code"]:
                cur.execute("SELECT 1 FROM clients WHERE code = %s", (v["code"],))
                if cur.fetchone():
                    raise HTTPException(409, {"field": "code", "message": f"Code {v['code']} is already taken"})
                code = v["code"]
            else:
                code = _free_code(cur, v["name"])
            prefix = v["prefix"] or (re.sub(r"[^A-Z0-9]", "", code)[:4] or "INV")
            # the tenant is set first so the insert also passes row-level security
            cur.execute("SELECT set_config('app.client_id', %s, true)", (client_id,))
            cur.execute("INSERT INTO clients (id, name, code, enroll_key) VALUES (%s, %s, %s, %s)",
                        (client_id, v["name"], code, key))
            enter_tenant(cur, client_id)
            cur.execute("""INSERT INTO outlets (id, client_id, name, address, gstin, fssai, phone, bill_prefix,
                                                gst_rate_bp, updated_at)
                           VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, now())""",
                        (outlet_id, client_id, v["outlet"], v["address"], v["gstin"], v["fssai"], v["phone"],
                         prefix, v["gst"]))
            cur.execute("""INSERT INTO users (id, client_id, outlet_id, name, role, pin_hash, active, updated_at)
                           VALUES (%s, %s, %s, %s, 'owner', %s, true, now())""",
                        (owner_id, client_id, outlet_id, v["owner"], pin_hash(owner_id, v["pin"])))
    except psycopg2.errors.UniqueViolation:
        raise HTTPException(409, {"field": "code", "message": "This code was just taken, try again"})
    return {"id": client_id, "name": v["name"], "code": code, "enroll_key": key, "outlet_id": outlet_id,
            "bill_prefix": prefix, "owner": {"id": owner_id, "name": v["owner"]}}


@router.post("/clients/{client_id}/enroll-key", dependencies=[Depends(require_admin)])
def rotate_enroll_key(client_id: str):
    """New counter key: old links stop working; counters already connected keep syncing
    until their token expires, then need the new link."""
    try:
        client_id = str(uuid.UUID(client_id))
    except ValueError:
        raise HTTPException(404, "not found")
    key = new_enroll_key()
    with transaction(admin=True) as cur:
        cur.execute("SELECT set_config('app.client_id', %s, true)", (client_id,))
        cur.execute("UPDATE clients SET enroll_key = %s, server_updated_at = now() WHERE id = %s RETURNING code",
                    (key, client_id))
        row = cur.fetchone()
    if not row:
        raise HTTPException(404, "not found")
    return {"code": row["code"], "enroll_key": key}
