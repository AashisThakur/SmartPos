"""Runtime configuration from environment variables (with dev defaults)."""
import os

DEV_DEFAULT_SECRET = "marwar-dev-secret-change-me"

DATABASE_URL = os.environ.get("MARWAR_DATABASE_URL", "dbname=marwar_pos")
JWT_SECRET = os.environ.get("MARWAR_JWT_SECRET", DEV_DEFAULT_SECRET)

_dev = os.environ.get("MARWAR_DEV_MODE")
# Dev mode (demo auto-login) is on by default only while the insecure default secret is in use.
DEV_MODE = (_dev.lower() in ("1", "true", "yes", "on")) if _dev is not None else JWT_SECRET == DEV_DEFAULT_SECRET

DEVICE_TOKEN_TTL_DAYS = int(os.environ.get("MARWAR_DEVICE_TOKEN_DAYS", "90"))
USER_TOKEN_TTL_HOURS = int(os.environ.get("MARWAR_USER_TOKEN_HOURS", "12"))
DB_POOL_MAX = int(os.environ.get("MARWAR_DB_POOL_MAX", "16"))
# Platform admin (creates restaurants at /admin). Empty = admin API switched off.
ADMIN_KEY = os.environ.get("MARWAR_ADMIN_KEY", "").strip()
DEMO_CLIENT_CODE = os.environ.get("MARWAR_DEMO_CLIENT", "MARWAR")
# Test Zomato/Swiggy orders and the WhatsApp simulator: "demo" (demo restaurant only), "all" or "off".
ONLINE_DEMO = os.environ.get("MARWAR_ONLINE_DEMO", "demo").strip().lower()
APP_ROLE = "marwar_app"
SCHEMA = "pos"
