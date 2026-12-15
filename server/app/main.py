"""FastAPI application: API routers + owner dashboard (static, served at /)."""
from __future__ import annotations

import os
from pathlib import Path

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import __version__, config, migrate
from .admin import router as admin_router
from .db import close_pool, transaction
from .online import router as online_router
from .reports import router as reports_router
from .routes_auth import router as auth_router
from .sync import router as sync_router
from .util import iso, now_utc

app = FastAPI(title="Marwar POS server", version=__version__,
              description="Offline-first restaurant POS — sync, auth and owner reporting API.")

_origins = [o.strip() for o in os.environ.get("MARWAR_CORS_ORIGINS", "*").split(",") if o.strip()]
app.add_middleware(
    CORSMiddleware,
    allow_origins=_origins,
    allow_credentials="*" not in _origins,   # bearer tokens, no cookies needed
    allow_methods=["*"],
    allow_headers=["*"],
    max_age=86400,
)

app.include_router(auth_router)
app.include_router(sync_router)
app.include_router(reports_router)
app.include_router(admin_router)
app.include_router(online_router)


@app.on_event("startup")
def _startup():
    migrate.run()


@app.get("/api/v1/health")
def health():
    db_ok = True
    try:
        with transaction(admin=True) as cur:
            cur.execute("SELECT 1 AS ok")
            cur.fetchone()
    except Exception:  # noqa: BLE001 - health must never raise
        db_ok = False
    body = {"status": "ok" if db_ok else "degraded", "db": "ok" if db_ok else "unreachable",
            "version": __version__, "server_time": iso(now_utc()), "dev_mode": config.DEV_MODE}
    return JSONResponse(body, status_code=200 if db_ok else 503)


@app.on_event("shutdown")
def _shutdown():
    close_pool()


@app.get("/admin", include_in_schema=False)
def _admin_page():
    return RedirectResponse("/admin.html")


@app.get("/pos", include_in_schema=False)
def _pos_slash():
    return RedirectResponse("/pos/")


# Counter app (Flutter web build, base href /pos/) for cashiers and captains.
# Rebuild with:  cd app && flutter build web --release --base-href /pos/ --pwa-strategy=none
#                rm -rf ../server/pos_web && cp -r build/web ../server/pos_web
POS_DIR = Path(__file__).resolve().parent.parent / "pos_web"
if POS_DIR.is_dir():
    app.mount("/pos", StaticFiles(directory=str(POS_DIR), html=True), name="pos")

WEB_DIR = Path(__file__).resolve().parent.parent / "web"
if WEB_DIR.is_dir():
    app.mount("/", StaticFiles(directory=str(WEB_DIR), html=True), name="web")
