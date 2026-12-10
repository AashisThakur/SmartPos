"""POST /api/v1/auth/device, POST /api/v1/auth/login, dev demo login, /me."""
from __future__ import annotations

from typing import Optional

import psycopg2
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from . import config
from .auth import Principal, constant_time_eq, device_token, get_principal, user_token
from .db import enter_tenant, transaction
from .util import iso, jsonable, now_utc, parse_uuid, pin_hash

router = APIRouter(prefix="/api/v1")


class DeviceAuthIn(BaseModel):
    client_code: str
    enroll_key: str
    device_id: str
    device_name: str = "POS device"
    # Optional: a counter joining a new restaurant does not know its outlets yet.
    # Unknown or missing -> the restaurant's first outlet.
    outlet_id: Optional[str] = None
    platform: Optional[str] = None


class LoginIn(BaseModel):
    client_code: str
    user_name: str
    pin: str


def _client_by_code(cur, code: str):
    # Runs before the tenant role switch: the client is not known yet.
    cur.execute("SELECT id::text, name, code, enroll_key FROM clients WHERE code = %s",
                (code.strip().upper(),))
    return cur.fetchone()


@router.post("/auth/device")
def auth_device(body: DeviceAuthIn):
    try:
        device_id = parse_uuid(body.device_id)
        outlet_id = parse_uuid(body.outlet_id) if body.outlet_id else None
    except ValueError:
        raise HTTPException(400, "device_id and outlet_id must be UUIDs")
    with transaction(admin=True) as cur:
        c = _client_by_code(cur, body.client_code)
        if not c or not constant_time_eq(c["enroll_key"], body.enroll_key.strip()):
            raise HTTPException(401, "unknown client code or wrong enroll key")
        client_id = c["id"]
        enter_tenant(cur, client_id)
        cur.execute("SELECT id::text FROM outlets WHERE id = %s", (outlet_id,))
        if not cur.fetchone():
            cur.execute("SELECT id::text FROM outlets ORDER BY name, id LIMIT 1")
            first = cur.fetchone()
            if not first:
                raise HTTPException(400, "this restaurant has no outlet yet")
            outlet_id = first["id"]
        try:
            cur.execute("""
                INSERT INTO devices (id, client_id, outlet_id, name, platform, last_seen_at)
                VALUES (%s, %s, %s, %s, %s, now())
                ON CONFLICT (id) DO UPDATE SET outlet_id = EXCLUDED.outlet_id, name = EXCLUDED.name,
                    platform = EXCLUDED.platform, last_seen_at = now(), server_updated_at = now()
            """, (device_id, client_id, outlet_id, body.device_name, body.platform))
        except psycopg2.Error:
            # device id already registered by another tenant (RLS blocks the update)
            raise HTTPException(409, "device id already registered elsewhere")
    return {"token": device_token(device_id, client_id), "client_id": client_id, "outlet_id": outlet_id,
            "client": {"id": client_id, "name": c["name"], "code": c["code"]},
            "server_time": iso(now_utc())}


def _login(cur, client, user_name: str, pin: str):
    enter_tenant(cur, client["id"])
    cur.execute("""SELECT id::text, name, role, pin_hash FROM users
                   WHERE lower(name) = lower(%s) AND active AND role IN ('owner', 'manager')""",
                (user_name.strip(),))
    for u in cur.fetchall():
        if constant_time_eq(u["pin_hash"], pin_hash(u["id"], pin)):
            return u
    return None


@router.post("/auth/login")
def auth_login(body: LoginIn):
    with transaction(admin=True) as cur:
        c = _client_by_code(cur, body.client_code)
        u = _login(cur, c, body.user_name, body.pin) if c else None
        if not u:
            raise HTTPException(401, "invalid client code, user or PIN (owner/manager only)")
    return {"token": user_token(u["id"], c["id"], u["role"]), "client_id": c["id"],
            "user": {"id": u["id"], "name": u["name"], "role": u["role"]},
            "client": {"id": c["id"], "name": c["name"], "code": c["code"]}}


@router.post("/dev/demo-login")
def demo_login():
    """Dev-only: token for the demo owner (used by the dashboard's ?demo=1)."""
    if not config.DEV_MODE:
        raise HTTPException(404, "not found")
    with transaction(admin=True) as cur:
        c = _client_by_code(cur, config.DEMO_CLIENT_CODE)
        if not c:
            raise HTTPException(404, "demo client not seeded")
        enter_tenant(cur, c["id"])
        cur.execute("SELECT id::text, name, role FROM users WHERE role = 'owner' AND active ORDER BY name LIMIT 1")
        u = cur.fetchone()
        if not u:
            raise HTTPException(404, "demo owner not found")
    return {"token": user_token(u["id"], c["id"], u["role"]), "client_id": c["id"],
            "user": dict(u), "client": {"id": c["id"], "name": c["name"], "code": c["code"]}}


@router.get("/me")
def me(p: Principal = Depends(get_principal)):
    with transaction(p.client_id) as cur:
        cur.execute("SELECT id::text, name, code FROM clients")
        client = cur.fetchone()
        cur.execute("SELECT id::text, name, address, gstin, fssai, phone, bill_prefix, gst_rate_bp FROM outlets ORDER BY name")
        outlets = cur.fetchall()
        cur.execute("SELECT id::text, name, platform, outlet_id::text, last_seen_at FROM devices ORDER BY name")
        devices = cur.fetchall()
        cur.execute("SELECT id::text, name, role, active FROM users ORDER BY name")
        users = cur.fetchall()
    user = next((u for u in users if u["id"] == p.sub), None)
    return jsonable({"client": client, "role": p.role, "user": user, "outlets": outlets,
                     "devices": devices, "users": users, "dev_mode": config.DEV_MODE})
