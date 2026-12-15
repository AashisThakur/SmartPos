# Marwar POS

Offline-first restaurant billing for Indian restaurants: a Flutter counter app
(Android tablet and Windows) on SQLite, synced to a FastAPI + PostgreSQL server
with an owner web dashboard. Hindi and English throughout.

![Architecture](docs/architecture.png)

| Counter: floor plan | Counter: order and KOT | Owner dashboard (in app) |
|---|---|---|
| ![](docs/img/app-tables.png) | ![](docs/img/app-order.png) | ![](docs/img/app-dashboard.png) |

## What is in this repository

```
marwar_pos/
  shared/            the contract both sides follow
    SYNC_CONTRACT.md   tables, JSON shapes, bill maths, sync rules
    seed.json          demo client (fixed UUIDs, used by app and server)
  app/               Flutter app (Android, Windows, web demo)
  server/            FastAPI + PostgreSQL + owner web dashboard
  docs/              architecture, data model, API, user guide, status
  pitch/index.html   one-page pitch site with screenshots
```

## Quick start

### 1. Server (PostgreSQL 13+, Python 3.10+)

```bash
cd server
pip install --user -r requirements.txt
createdb marwar_pos && createdb marwar_pos_test
python3 seed.py --reset --demo-days 60      # demo client + 60 days of history
uvicorn app.main:app --port 8000
```

- Owner dashboard: http://localhost:8000. Sign in with client `MARWAR`, user `Ashish`, PIN `1111`. On the dev server, `?demo=1` signs you in automatically.
- API docs (OpenAPI): http://localhost:8000/docs
- Restaurants admin: start the server with `MARWAR_ADMIN_KEY=<12+ characters>` and open http://localhost:8000/admin. See [docs/ONBOARDING.md](docs/ONBOARDING.md).

### 2. App (Flutter 3.32+)

```bash
cd app
flutter pub get
dart run build_runner build          # regenerates lib/data/db.g.dart (already committed)
flutter run -d windows               # or an Android tablet:  flutter run -d <device>
flutter build apk --release          # Android
flutter build windows --release      # Windows
flutter build web --release          # browser demo (uses sqlite3.wasm)
```

The app works with **no server**. On first launch it loads the demo restaurant
(standalone mode). To connect it, open the restaurant's counter link from the admin
page, or go to **Settings → Sync** and enter the server URL, restaurant code and counter
key (demo restaurant: `MARWAR` and `demo-1234`).

### Demo logins

| User | Role | PIN | Can do |
|---|---|---|---|
| Ashish | Owner | 1111 | everything |
| Meena | Manager | 2222 | approve discounts and voids, reports, menu, audit |
| Ravi | Cashier | 3333 | orders, KOT, billing |
| Suresh | Captain | 4444 | orders and KOT only |

### Pitch links (web build, demo device only)

Serve `app/build/web` (for example `python3 -m http.server 8090` inside it), then open:

- `http://localhost:8090/?demo=1&as=owner&screen=dashboard`: 14 days of sales, owner view
- `http://localhost:8090/?demo=1&as=cashier&table=T5`: a running table, ready to bill
- `http://localhost:8090/?demo=1&as=captain&table=T2&lang=hi`: the counter in Hindi
- `http://localhost:8090/?demo=1&as=manager&screen=reports`: the day-end report

## Tests

| Suite | Command | Result |
|---|---|---|
| App: bill maths, POS flows, receipts, sync, staff, menu, onboarding, printing, phone layout, online orders, kitchen display, inventory | `cd app && flutter test` | 75 passed |
| App ↔ server end to end | `MARWAR_E2E_URL=http://localhost:8000 flutter test test/e2e_sync_test.dart` | 1 passed |
| Server: maths, sync, RLS, reports, audit, admin, online orders and WhatsApp agents, kitchen display, inventory | `cd server && python3 -m pytest` | 81 passed |
| Static analysis | `cd app && flutter analyze` | no issues |

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): components, data flow, decisions, security, deployment
- [docs/DATA_MODEL.md](docs/DATA_MODEL.md): entity-relationship diagram and table reference
- [docs/API.md](docs/API.md): REST endpoints
- [docs/ONBOARDING.md](docs/ONBOARDING.md): setting up a new restaurant, from the admin page to the first bill
- [docs/USER_GUIDE.md](docs/USER_GUIDE.md): daily use per role, plus a 10-minute pitch demo script
- [docs/PRINTING.md](docs/PRINTING.md): receipt printer setup for the apps and the browser counter
- [docs/ONLINE_ORDERS.md](docs/ONLINE_ORDERS.md): Zomato, Swiggy and WhatsApp orders: the demo, going live, costs and challenges
- [docs/PHASE1_STATUS.md](docs/PHASE1_STATUS.md): what is done, acceptance checks, what comes next
- [docs/ROADMAP.md](docs/ROADMAP.md): feature checklist, what is left before the first paying restaurant, and standout ideas
- [server/README.md](server/README.md): server setup and environment variables in detail
