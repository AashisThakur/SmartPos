import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'data/db.dart';
import 'l10n/strings.dart';
import 'services/bootstrap.dart';
import 'services/demo_data.dart';
import 'services/pos_service.dart';
import 'services/report_service.dart';
import 'services/sync_service.dart';
import 'ui/app_state.dart';
import 'ui/home_shell.dart';
import 'ui/kitchen_screen.dart';
import 'ui/login_screen.dart';
import 'ui/theme.dart';
import 'ui/widgets/common.dart' show compactWidth;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('en');
  await initializeDateFormatting('hi');
  final db = AppDatabase.open();
  final ctx = await bootstrap(db);
  final pos = PosService(db, ctx);
  final state = AppState(db: db, pos: pos, reports: ReportService(db), sync: SyncService(db, pos));
  await state.load();
  await runConnectLink(state, Uri.base.queryParameters);
  await runDemoLink(state, Uri.base.queryParameters);
  runApp(MarwarApp(state: state));
}

class MarwarApp extends StatelessWidget {
  const MarwarApp({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => MaterialApp(
          title: 'Marwar POS',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(),
          // phones: dialogs use nearly the whole width
          builder: (context, child) => MediaQuery.sizeOf(context).width < compactWidth
              ? Theme(
                  data: Theme.of(context).copyWith(
                    dialogTheme: Theme.of(context).dialogTheme.copyWith(
                          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
                        ),
                  ),
                  child: child!,
                )
              : child!,
          locale: Locale(state.lang),
          supportedLocales: const [Locale('en'), Locale('hi')],
          localizationsDelegates: const [
            SDelegate(),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: state.kitchenMode
              ? const KitchenModeScreen()
              : state.user == null
                  ? const LoginScreen()
                  : const HomeShell(),
        ),
      ),
    );
  }
}

/// Enrolment link for the hosted web app, e.g. `/pos/?client=MARWAR&key=demo-1234`.
/// On a standalone device, connects it to the server it was loaded from (or
/// `&server=https://...`). If the server cannot be reached the app stays
/// standalone and can still be connected later from Settings.
Future<void> runConnectLink(AppState state, Map<String, String> q) async {
  final code = q['client'], key = q['key'];
  if (code == null || key == null || !state.sync.standalone) return;
  final url = q['server'] ?? Uri.base.origin;
  try {
    await state.sync.connect(url: url, clientCode: code, enrollKey: key);
  } catch (e) {
    debugPrint('Connect link failed: $e');
  }
}

/// Pitch/demo deep links, e.g. `?demo=1&as=owner&screen=dashboard&lang=hi`.
/// Only honoured on a standalone (demo) device.
Future<void> runDemoLink(AppState state, Map<String, String> q) async {
  if (q['demo'] != '1' || !state.sync.standalone) return;
  final db = state.db;
  if ((await (db.select(db.bills)..limit(1)).get()).isEmpty) {
    await DemoDataGenerator(state.pos).generate(days: int.tryParse(q['days'] ?? '') ?? 14);
  }
  if (q['lang'] != null) await state.setLang(q['lang']!);
  final role = q['as'];
  if (role != null) {
    final users = await state.pos.activeUsers();
    final u = users.where((u) => u.role == role).firstOrNull;
    if (u != null) await state.login(u);
  }
  state.initialScreen = q['screen'];
  state.initialTable = q['table'];
}
