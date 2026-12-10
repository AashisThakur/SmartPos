"""psycopg2 connection pool + per-request tenant transactions.

Every API transaction that touches tenant data runs
    SET LOCAL ROLE marwar_app;
    SELECT set_config('app.client_id', <client_id>, true);
so PostgreSQL row-level security is enforced even though the pool itself
connects with a more privileged role.
"""
from __future__ import annotations

import threading
from contextlib import contextmanager
from typing import Iterator, Optional

import psycopg2
import psycopg2.extras
import psycopg2.pool

from . import config

_pool: Optional[psycopg2.pool.ThreadedConnectionPool] = None
_sem: Optional[threading.BoundedSemaphore] = None
_lock = threading.Lock()


def _get_pool():
    global _pool, _sem
    if _pool is None:
        with _lock:
            if _pool is None:
                _pool = psycopg2.pool.ThreadedConnectionPool(
                    1, config.DB_POOL_MAX, config.DATABASE_URL,
                    options=f"-c search_path={config.SCHEMA},public -c timezone=UTC",
                    application_name="marwar_pos")
                _sem = threading.BoundedSemaphore(config.DB_POOL_MAX)
    return _pool


def close_pool():
    global _pool
    if _pool is not None:
        _pool.closeall()
        _pool = None


def enter_tenant(cur, client_id: str) -> None:
    cur.execute(f"SET LOCAL ROLE {config.APP_ROLE}")
    cur.execute("SELECT set_config('app.client_id', %s, true)", (str(client_id),))


@contextmanager
def transaction(client_id: Optional[str] = None, *, admin: bool = False) -> Iterator[psycopg2.extras.RealDictCursor]:
    """Yield a dict cursor inside a transaction.

    client_id given  -> tenant mode (RLS enforced via marwar_app role).
    admin=True       -> no role switch; only for auth lookups / health / pull cursor.
    """
    if client_id is None and not admin:
        raise ValueError("tenant transaction requires a client_id")
    pool = _get_pool()
    _sem.acquire()
    conn = pool.getconn()
    broken = False
    try:
        with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
            if client_id is not None:
                enter_tenant(cur, client_id)
            yield cur
        conn.commit()
    except BaseException:
        try:
            conn.rollback()
        except psycopg2.Error:
            broken = True
        raise
    finally:
        pool.putconn(conn, close=broken or conn.closed != 0)
        _sem.release()
