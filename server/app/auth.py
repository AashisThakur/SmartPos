"""JWT (HS256) issuing/verification and FastAPI dependencies."""
from __future__ import annotations

import hmac
from dataclasses import dataclass
from datetime import timedelta
from typing import Optional

import jwt
from fastapi import Depends, Header, HTTPException

from . import config
from .util import now_utc


@dataclass
class Principal:
    sub: str
    client_id: str
    role: str
    device_id: Optional[str] = None


def make_token(sub: str, client_id: str, role: str, *, device_id: Optional[str] = None,
               ttl: timedelta) -> str:
    now = now_utc()
    claims = {"sub": sub, "client_id": client_id, "role": role,
              "iat": int(now.timestamp()), "exp": int((now + ttl).timestamp())}
    if device_id:
        claims["device_id"] = device_id
    tok = jwt.encode(claims, config.JWT_SECRET, algorithm="HS256")
    return tok.decode() if isinstance(tok, bytes) else tok


def device_token(device_id: str, client_id: str) -> str:
    return make_token(device_id, client_id, "device", device_id=device_id,
                      ttl=timedelta(days=config.DEVICE_TOKEN_TTL_DAYS))


def user_token(user_id: str, client_id: str, role: str) -> str:
    return make_token(user_id, client_id, role, ttl=timedelta(hours=config.USER_TOKEN_TTL_HOURS))


def constant_time_eq(a: str, b: str) -> bool:
    return hmac.compare_digest(a.encode(), b.encode())


def get_principal(authorization: Optional[str] = Header(None)) -> Principal:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(401, "missing bearer token")
    try:
        c = jwt.decode(authorization[7:].strip(), config.JWT_SECRET, algorithms=["HS256"],
                       options={"require": ["exp", "sub", "client_id", "role"]})
    except jwt.ExpiredSignatureError:
        raise HTTPException(401, "token expired")
    except jwt.PyJWTError:
        raise HTTPException(401, "invalid token")
    return Principal(sub=c["sub"], client_id=c["client_id"], role=c["role"], device_id=c.get("device_id"))


def require_device(p: Principal = Depends(get_principal)) -> Principal:
    if p.role != "device" or not p.device_id:
        raise HTTPException(403, "device token required")
    return p


def require_owner(p: Principal = Depends(get_principal)) -> Principal:
    if p.role not in ("owner", "manager"):
        raise HTTPException(403, "owner or manager token required")
    return p
