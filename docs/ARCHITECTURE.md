# Architecture

![Architecture diagram](architecture.png)

The editable source is [architecture.svg](architecture.svg).

## 1. Principles

1. **The counter never waits for the network.** Every action (order, KOT, bill,
   void) is committed to SQLite on the device first. Sync happens in the background.
2. **Money is exact.** All amounts are integer paise and all rates are basis points
   (500 = 5 %). There are no floats anywhere in the billing path.
3. **Bills cannot be edited.** `bills`, `bill_lines`, `payments`, `voids`,
   `audit_log`, `kots` and `item_price_history` are insert-only, enforced by database
   triggers on the device **and** on the server. The only correction allowed is a
   void, which needs a reason and a manager PIN.
4. **One contract.** Both sides follow [shared/SYNC_CONTRACT.md](../shared/SYNC_CONTRACT.md),
   which defines table and column names, JSON shapes, the bill-maths rules and the
   sync rules.
5. **Code computes every number.** Dashboards and reports are deterministic
   queries. No estimates.

## 2. Components

### 2.1 Flutter app (`app/`)

| Layer | Files | Responsibility |
|---|---|---|
| UI | `lib/ui/*` | Login, PIN pad, tables, order, settle, bills, dashboard, day end, menu, audit, settings. Material 3 with a maroon/saffron/sand theme. Built for tablets (1280×800 and up). |
| Strings | `lib/l10n/strings.dart` | English and Hindi maps. A test enforces key parity. Dish names are stored in both languages. |
| Domain | `lib/core/bill_math.dart`, `lib/core/format.dart` | Pure functions: bill maths, discount allocation, INR formatting (₹1,23,456.00), financial year, bill-number format, PIN and audit hashing. |
| Services | `lib/services/pos_service.dart` | Every business action runs in **one SQLite transaction**: business rows, outbox rows and the audit entry are written together or not at all. |
| | `report_service.dart` | Local KPIs: sales, hourly, daily, items, categories, staff, payments, voids, discounts. |
| | `sync_service.dart` | Background worker: push the outbox, pull master data, keep bill-number blocks topped up, raise the offline warning. |
| | `bootstrap.dart`, `demo_data.dart` | First-run seed, and demo history generated through the real billing code. |
| Data | `lib/data/db.dart` (Drift) | 19 tables, insert-only triggers, indexes. Runs on Android, Windows and web (WASM). |
| Printing | `lib/printing/*` | One receipt model feeds both the on-screen preview and the ESC/POS bytes. LAN (port 9100) transport is included; Bluetooth and USB plug into the same interface. |

**Roles** (`Perms`): captain < cashier < manager < owner. Captains take orders and
send KOTs. Cashiers also bill. Managers also approve discounts, voids and cancellation
of items already sent to the kitchen, and see reports, menu and audit. If the
logged-in user is a manager or owner, they approve without a second PIN prompt.

### 2.2 Server (`server/`)

| Module | Responsibility |
|---|---|
| `routes_auth.py` | Device enrolment (client code + enrolment key) and owner/manager PIN login. Both return a JWT carrying `client_id`. |
| `sync.py` | `/sync/push`: idempotent by `change_id`; append-only tables use `ON CONFLICT DO NOTHING`; orders keep the newer `updated_at`; master data is last-write-wins by server time; bill maths re-checked. `/sync/pull`: cursor-based. `/bill-blocks/reserve`: non-overlapping number blocks. |
| `reports.py` | Summary, end of day, bill register and detail, audit log, hash-chain verification. Read-only SQL. |
| `db.py` | Every request runs `SET LOCAL ROLE marwar_app` and `set_config('app.client_id', …)`, so **PostgreSQL row-level security** isolates clients even if application code has a bug. |
| `web/` | Owner dashboard: vanilla JS with inline SVG charts and no CDN, so it also works on-premises without internet. |

## 3. Key flows

### 3.1 Billing (works offline)

```mermaid
sequenceDiagram
  actor C as Cashier
  participant UI as Flutter UI
  participant P as PosService
  participant DB as SQLite
  participant PR as Printer
  C->>UI: Settle & Print (UPI)
  UI->>P: settle(order, discount?, approver?)
  P->>DB: BEGIN
  P->>DB: KOT for any unsent lines
  P->>P: computeBill() in paise
  P->>DB: next bill no from reserved block
  P->>DB: INSERT bill, bill_lines, payment
  P->>DB: UPDATE order → billed (table freed)
  P->>DB: INSERT audit_log (hash chained)
  P->>DB: INSERT sync_outbox rows (one per row)
  P->>DB: COMMIT
  UI->>PR: ESC/POS bytes (LAN 9100)
  UI-->>C: receipt preview
```

### 3.2 Sync

```mermaid
sequenceDiagram
  participant W as Sync worker
  participant API as FastAPI
  participant PG as PostgreSQL
  loop every 20 s while enrolled
    W->>API: POST /sync/push {changes[≤200], bill never split from its lines}
    API->>PG: skip change_ids already in sync_receipts
    API->>PG: insert / upsert under RLS (client_id from JWT)
    API-->>W: accepted[], rejected[]
    W->>W: mark accepted sent; keep rejected with error
    W->>API: GET /sync/pull?since=cursor
    API-->>W: outlets, users, tables, categories, items changed since cursor
    W->>API: POST /bill-blocks/reserve (when < 50 numbers left)
  end
```

- **Idempotent:** a retried batch is acknowledged again and never applied twice.
- **Offline for at least 5 days:** the outbox simply grows. The device needs only
  enough reserved bill numbers; it keeps a block of 200 and refills below 50. On day 4
  without a sync, the app shows a warning banner.
- **Enrolment:** when a standalone demo device is connected, its local demo
  transactions are cleared, it receives a new device ID (a new audit chain) and it
  switches to server-reserved bill numbers.

### 3.3 Bill numbers

Format `MRW/2026-27/000123`: outlet prefix, Indian financial year (April–March),
zero-padded number. Each device consumes numbers in order from blocks the server
reserves for it, so each device's sequence has no gaps and no two devices ever
collide (the database also enforces `UNIQUE (outlet_id, fy, bill_no)`). Caveat: if
a device is retired with part of a block unused, those numbers are never issued.
This should be documented for the auditor; Phase 2 can add a "close block" record.

### 3.4 Audit hash chain

Each device chains its entries:
`hash = sha256(prev_hash | id | action | entity | entity_id | created_at | after_json)`,
starting from `GENESIS`. The app verifies the chain on the **Audit** screen and the
server verifies it per device at `/api/v1/audit/verify`. Editing any entry breaks
the chain from that entry onward (covered by tests on both sides).

## 4. Security

| Concern | Control |
|---|---|
| Client separation | PostgreSQL RLS on every table, keyed on `client_id` from the signed token. The app uses a non-superuser role per request. Tests check that one client's token cannot read another client's data, even through raw SQL. |
| Staff misuse | Manager PIN for discounts, voids and cancelling items already sent to the kitchen. Reasons are mandatory. Everything is audited with before/after values. |
| Tampering with history | Insert-only triggers plus the per-device hash chain. The server re-checks bill maths on every pushed bill. |
| PINs | Stored as `sha256(user_id:pin)`, never in plain text. Production should add login rate-limiting (see status doc). |
| Transport | HTTPS behind a reverse proxy (Caddy or nginx) in production. JWT secret from `MARWAR_JWT_SECRET`. |

## 5. Deployment

| Option | How |
|---|---|
| **Cloud (default)** | One small India VPS or AWS Mumbai (`ap-south-1`) instance: PostgreSQL 14+, `uvicorn` behind Caddy for TLS, nightly `pg_dump` to object storage. About 2 vCPU / 4 GB is plenty for dozens of outlets. |
| **On-premises** | The same server on a local PC in the restaurant. The audit hash chain gives tamper evidence without the cloud. The owner dashboard works without internet because it uses no CDN. |
| **Devices** | Android APK (sideload or Play private track), or a Windows build for counter PCs. Configure the server URL and enrolment key once under Settings → Sync. |

## 6. Technology choices

| Choice | Why |
|---|---|
| Flutter | One codebase for Android tablets and Windows counters; a web build serves as the pitch demo. |
| SQLite via Drift | Typed queries, reactive streams for live UI, migrations, and a WASM build for the browser. |
| FastAPI + psycopg2 | Small and easy to test; plain SQL keeps the RLS and constraints visible and auditable. |
| PostgreSQL | Transactions, row-level security, constraints, `btree_gist` to stop bill-number blocks overlapping. |
| fl_chart | Native Flutter charts, pinned at 0.70.2 for compatibility with Flutter 3.32. The chart palette passed a colour-vision-deficiency check. |
