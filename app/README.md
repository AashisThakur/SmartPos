# Marwar POS — Flutter app

Counter app for Android tablets and Windows (plus a web build for demos).
See the [root README](../README.md) and [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md).

```
lib/
  main.dart              bootstrap, demo deep links (?demo=1&as=owner&screen=dashboard)
  core/                  bill_math.dart (paise, GST, discounts), format.dart (₹, FY, hashes)
  data/db.dart           Drift schema (+ generated db.g.dart)
  l10n/strings.dart      English + Hindi
  services/              pos_service, report_service, sync_service, bootstrap, demo_data
  printing/              receipt model → preview + ESC/POS; LAN transport
  ui/                    screens, theme, widgets
assets/seed.json         copy of ../shared/seed.json
assets/fonts/            Roboto Mono (SIL OFL 1.1) for receipt previews
web/sqlite3.wasm, web/drift_worker.js   SQLite for the browser build (sqlite3 2.9.4 / drift 2.31.0)
test/                    unit, service, batching and end-to-end tests
```

Commands:

```bash
flutter pub get
dart run build_runner build      # after changing lib/data/db.dart
flutter analyze
flutter test                     # 27 tests; e2e needs MARWAR_E2E_URL
flutter build apk --release | flutter build windows --release | flutter build web --release
```

Note: `fl_chart` is pinned to 0.70.2 because 1.x needs a newer `vector_math` than
Flutter 3.32 provides. Unpin it when upgrading Flutter.
