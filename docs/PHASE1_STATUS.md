# Phase 1 status (7 Dec 2026)

Phase 1 delivers Slice 1 of the build brief (M0–M1) and goes beyond it: most of
Slice 2, the printing core of Slice 3, the backend of Slice 4 and the dashboards of
Slice 5 are built and tested. What is left before a pilot is device work and
hardening, listed at the end.

## Scope against the brief

| Brief item | Status | Where |
|---|---|---|
| App shell, Hindi + English strings | ✅ Done | `app/lib/ui`, `app/lib/l10n` (key-parity test) |
| SQLite schema (Drift) | ✅ Done: 19 tables, insert-only triggers | `app/lib/data/db.dart` |
| Tested bill maths | ✅ 15 unit tests + 2,000 randomised bills checked against invariants | `app/test/bill_math_test.dart` |
| Tables and billing, takeaway | ✅ Done | `tables_screen`, `order_screen`, `settle_dialog` |
| KOT | ✅ Numbered per device per day; auto-sent on billing | `PosService.sendKot` |
| Discounts with manager PIN | ✅ Percent or flat, reason required, approver recorded | `settle_dialog`, `PosService.settle` |
| GST at a configurable rate | ✅ 0/5/12/18 %; CGST/SGST split; round-off | Settings, `bill_math.dart` |
| Void with audit | ✅ Manager PIN and reason; hash-chained audit log | `bills_screen`, `audit_screen` |
| New restaurant onboarding | ✅ Admin page creates the restaurant, outlet (GSTIN, FSSAI, bill prefix) and first owner; a counter joins from one link and replaces the demo data; owners edit restaurant details | `server/app/admin.py`, `/admin`, `SyncService.connect` |
| Menu and table setup | ✅ Add and edit dishes, categories and tables; paste a menu from Excel/CSV with a preview; switch off instead of delete; audited and synced | `menu_screen`, `table_setup_screen`, `menu_import.dart` |
| Roles: owner, manager, cashier, captain | ✅ PIN login, per-role navigation and permissions | `Perms` |
| Thermal printing | 🟡 ESC/POS generation and preview done; LAN printing done; Bluetooth/USB not yet | `app/lib/printing` |
| Offline sync | ✅ Outbox, idempotent push, pull, bill-number blocks, day-4 warning; tested end to end against the real server | `sync_service.dart`, `e2e_sync_test.dart` |
| Backend, PostgreSQL, multi-client separation | ✅ FastAPI, RLS, insert-only triggers, 68 tests | `server/` |
| Owner dashboard (sales, items, hours, staff) | ✅ In the app and on the web | `dashboard_screen`, `server/web` |
| End-of-day report | ✅ In the app (with print) and on the web | `eod_screen`, `/reports/eod` |
| UPI payments | 🟡 Demo QR only (as planned: wired in M6) | `settle_dialog` |
| Swiggy/Zomato, inventory, loyalty, WhatsApp | ⏭ Out of scope (later milestones) | none |

## Acceptance checks

| Check | How it was verified | Result |
|---|---|---|
| Bill totals are exact in paise; discount parts add up; CGST/SGST split | `flutter test test/bill_math_test.dart` | Pass |
| Bills cannot be updated or deleted | Trigger tests on the device and on the server | Pass |
| Bill numbers are gap-free per device and unique per outlet and financial year | Demo-generator test; unique constraint; server block tests | Pass |
| Voids need a manager and a reason, and are excluded from sales | Service and report tests | Pass |
| Audit chain detects tampering | Device and server tests | Pass |
| Reports reconcile with the raw bills | Daily, hourly, payment, staff and category totals equal net sales (test) | Pass |
| Retrying a sync never creates duplicates | Server idempotency test; end-to-end double push | Pass |
| One client cannot see another's data | Server RLS tests, including raw SQL under the app role | Pass |
| End to end: enrol → bill offline → sync → server totals match → audit chain verifies on server | `e2e_sync_test.dart` against a live server | Pass |
| UI renders correctly in English and Hindi | Headless-browser screenshots in `docs/img/` | Reviewed |
| **Runs on a real tablet** | Not done here: this machine has no Android device or Windows SDK | **To do** |

## Not done yet / known limitations

1. **Real hardware run.** Build the APK (`flutter build apk`) and the Windows app,
   and test on the pilot tablet and printer. Only the web build was rendered here.
2. **Bluetooth and USB printers.** Add a plugin behind the existing
   `PrinterTransport` interface (Slice 3). Devanagari text is dropped from ESC/POS
   output because most printers lack the font; Hindi receipts would need raster
   printing.
3. **UPI.** Generate a real dynamic QR and confirm payment by webhook (M6).
4. **Server hardening (M7).** Use a dedicated non-superuser database login; add
   login rate-limiting and token revocation; check that pushed bill numbers fall
   inside the device's own blocks; take an outside copy of each device's latest
   audit hash so deleting the last entry can be detected.
5. **Unused bill numbers** in a retired device's block are never issued. Add a
   "close block" record so the gap can be explained to an auditor.
6. **Menu edits on the device** sync last-write-wins by server time, as the brief
   specifies. Two managers editing the same dish offline: the later sync wins.
   Dish, category and table names are checked for duplicates on the device only,
   so two counters adding the same new dish while offline end up with two.
7. **Order-line cancellations made on two devices for the same table** keep the
   newer `updated_at`. In the MVP one device owns each table.

## Next slices

| Slice | Milestones | Work |
|---|---|---|
| 3 | M3 | Bluetooth/USB printers, printer profiles, kitchen-printer routing by category |
| 4 | M4 | Production deployment (Caddy + TLS, backups), device management screen |
| 5 | M5 | Owner dashboard on mobile, scheduled day-end email/WhatsApp (when in scope) |
| 6 | M7, M8 | Hardening items above, load test, pilot at one outlet |
