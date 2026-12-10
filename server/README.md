# Marwar POS — server

FastAPI + PostgreSQL backend for the offline-first Marwar POS, plus the owner web
dashboard. Implements `../shared/SYNC_CONTRACT.md` (v1).

```
server/
  schema.sql          PostgreSQL schema (dedicated schema "pos"): tables, CHECKs, FKs,
                      insert-only triggers, RLS policies, v_bills reporting view, grants
  seed.py             create/reset schema, load shared/seed.json, generate demo history
  app/
    main.py           FastAPI app, CORS, /api/v1/health, static dashboard at /
    config.py         env vars
    db.py             psycopg2 pool + tenant transactions (SET LOCAL ROLE marwar_app + app.client_id)
    auth.py           JWT (HS256) + role dependencies
    routes_auth.py    /auth/device, /auth/login, /me, /dev/demo-login (dev only)
    sync.py           /sync/push, /sync/pull, /bill-blocks/reserve
    tables.py         contract column specs + payload coercion
    billmath.py       bill maths (shared rules) + order-independent validator
    auditchain.py     per-device hash-chain verification
    reports.py        /reports/summary, /reports/eod, /reports/bills[/{id}], /audit/log, /audit/verify
  web/                owner dashboard (vanilla HTML/CSS/JS, inline-SVG charts, no CDN)
  tests/              pytest suite (runs against marwar_pos_test)
```

## Setup

Requirements: Python 3.10+, PostgreSQL 13+ (uses `btree_gist`, shipped with contrib).

```bash
pip install --user -r requirements.txt          # fastapi, uvicorn, psycopg2, PyJWT, httpx, pytest
createdb marwar_pos
createdb marwar_pos_test                          # for the tests
```

The connecting PostgreSQL user must be allowed to `CREATE ROLE` once (the seed creates the
NOLOGIN role `marwar_app`) and to `SET ROLE marwar_app` (any superuser, or grant membership).

## Environment variables

| Variable | Default | Meaning |
|---|---|---|
| `MARWAR_DATABASE_URL` | `dbname=marwar_pos` | libpq DSN or `postgresql://` URL |
| `MARWAR_JWT_SECRET` | `marwar-dev-secret-change-me` | HS256 signing secret — **set in production** |
| `MARWAR_DEV_MODE` | on iff the default secret is used | enables `POST /api/v1/dev/demo-login` and the dashboard's `?demo=1` |
| `MARWAR_CORS_ORIGINS` | `*` | comma-separated allowed origins (Flutter web build, etc.) |
| `MARWAR_ADMIN_KEY` | unset (admin off) | opens `/admin` to create restaurants; at least 12 characters |
| `MARWAR_DEVICE_TOKEN_DAYS` | `90` | device token lifetime |
| `MARWAR_USER_TOKEN_HOURS` | `12` | owner/manager token lifetime |
| `MARWAR_DB_POOL_MAX` | `16` | max DB connections |
| `MARWAR_TEST_DATABASE_URL` | `dbname=marwar_pos_test` | used by the tests only |

## Seed

```bash
python seed.py --reset --demo-days 60     # drop & recreate schema "pos", load seed.json + 60 days of history
python seed.py                            # idempotent: create schema if missing, upsert seed.json master data
python seed.py --db marwar_pos_test --reset --no-second-client
```

`--reset` only drops the `pos` schema of the target database (never other schemas/DBs; the
cluster role `marwar_app` is kept). Demo history goes through `app/billmath.py`: lunch and
dinner peaks, busier weekends, several staff (extra users Pooja/Imran/Kavita, a "Captain Tab"
device), UPI-dominant payments with some split cash+UPI, ~7 % discounted bills (reason +
manager/owner approval), ~1 % voids (reason + approver), KOTs, one item price change
(`item_price_history`), gap-free bill numbers per outlet + FY drawn from `bill_number_blocks`,
and audit entries forming a valid per-device hash chain.

A second tenant, **SHEKHAWATI** (enroll key `demo-5678`, owner Vikram / PIN 5555), gets a few
days of bills, to demonstrate tenant isolation.

Demo logins (dashboard: owners/managers only): `MARWAR / Ashish / 1111`, `MARWAR / Meena / 2222`.

## Run

```bash
uvicorn app.main:app --port 8000
# dashboard: http://localhost:8000/        (dev shortcut: http://localhost:8000/?demo=1)
# API docs:  http://localhost:8000/docs
```

Dashboard deep links: `#/overview`, `#/bills`, `#/bills/<bill-id>`, `#/eod`, `#/eod/2026-12-06`, `#/audit`.

## Tests

```bash
python -m pytest            # resets schema "pos" in marwar_pos_test (refuses DBs not ending in _test)
```

Covers bill maths (odd-paise CGST/SGST split, rounding, largest-remainder discount allocation,
mixed tax rates, 500 random bills), push idempotency, maths/tenant/type rejection, LWW for master
data and orders, pull cursor and row shape, bill-block non-overlap (incl. concurrency and the DB
exclusion constraint), insert-only enforcement, RLS isolation through the API and with raw SQL
under `marwar_app`, report numbers vs hand-computed values, audit chain verify + tamper detection.

## API summary

| Method | Path | Auth |
|---|---|---|
| GET | `/api/v1/health` | — |
| POST | `/api/v1/auth/device` | client code + enroll key → device token |
| POST | `/api/v1/auth/login` | client code + user name + PIN (owner/manager) → user token |
| GET | `/api/v1/me` | any token |
| POST | `/api/v1/sync/push` | device |
| GET | `/api/v1/sync/pull?since=` | device |
| POST | `/api/v1/bill-blocks/reserve` | device |
| GET | `/api/v1/reports/summary?date_from&date_to&outlet_id` | owner/manager |
| GET | `/api/v1/reports/eod?date&outlet_id` | owner/manager |
| GET | `/api/v1/reports/bills?date_from&date_to&q&status&method&limit&offset` | owner/manager |
| GET | `/api/v1/reports/bills/{id}` | owner/manager |
| GET | `/api/v1/audit/log?date_from&date_to&device_id&action&limit&offset` | owner/manager |
| GET | `/api/v1/audit/verify?device_id` | owner/manager (all devices when omitted) |

Report conventions: days and hours are bucketed in Asia/Kolkata; sales exclude voided bills
(voids are reported separately); "net sales" = taxable value (after discount, before GST).

## Sync rules as implemented

* Each change runs in its own savepoint; `sync_receipts` makes `change_id` idempotent.
* A batch is applied in dependency order (outlets → users → … → bills → bill_lines → payments →
  voids → audit_log), so a client may list changes in any order.
* **A bill must arrive in the same push batch as its `bill_lines`**; the server recomputes the
  maths from those lines (order-independent largest-remainder check) and rejects the bill and its
  lines on mismatch. Lines for an already-stored bill are rejected (bills are final).
* Insert-only entities use `ON CONFLICT (id) DO NOTHING`; `orders`/`order_lines` keep the newer
  `updated_at`; master data is last-write-wins by server receipt (`server_updated_at = now()`).
* `bill_number_blocks` pushed by a device (standalone mode) are accepted; an overlapping block is
  rejected by the exclusion constraint. `/bill-blocks/reserve` starts after the highest reserved
  block *and* the highest stored bill number for that outlet + FY.
* Pull cursor = start of the oldest in-flight DB transaction − 1 µs (floored to ms), so rows
  committed by slow concurrent pushes are never skipped (at worst re-sent).
* `audit_log.created_at` string is stored verbatim (`created_at_raw`) for hash verification,
  `before_json`/`after_json` are stored as text (exact bytes).

## Security model

* RLS (`ENABLE` + `FORCE`) on every client-scoped table: `client_id = current_setting('app.client_id')`.
* API transactions run as NOLOGIN role `marwar_app` (no BYPASSRLS, no DELETE privileges, no UPDATE
  on insert-only tables, cannot read `clients.enroll_key`).
* Insert-only tables additionally have statement-level triggers rejecting UPDATE/DELETE/TRUNCATE
  for every role. `v_bills` is owned by `marwar_app` so RLS applies through the view too (querying
  it as a superuser without `app.client_id` returns no rows — by design).
* Composite foreign keys `(client_id, x_id)` prevent cross-tenant references.
