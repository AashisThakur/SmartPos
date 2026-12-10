import 'package:flutter/material.dart';

import '../data/db.dart';
import '../l10n/strings.dart';
import '../printing/receipt.dart';
import '../printing/transport.dart';
import '../services/pos_service.dart';
import '../services/report_service.dart';
import '../services/sync_service.dart';

/// App-wide state: who is logged in, language, and the services.
class AppState extends ChangeNotifier {
  AppState({required this.db, required this.pos, required this.reports, required this.sync});

  final AppDatabase db;
  final PosService pos;
  final ReportService reports;
  final SyncService sync;

  User? user;
  String lang = 'en';

  /// Set by demo deep links (?screen=…&table=…) to open a screen after login.
  String? initialScreen;
  String? initialTable;
  String printerHost = '';
  int paperWidth = 32;

  Future<void> load() async {
    lang = await db.getSetting('locale') ?? 'en';
    printerHost = await db.getSetting('printer_host') ?? '';
    paperWidth = int.tryParse(await db.getSetting('paper_width') ?? '') ?? 32;
    await sync.init();
    notifyListeners();
  }

  Future<void> login(User u) async {
    user = u;
    await pos.audit(u.id, 'login', 'users', u.id);
    notifyListeners();
  }

  void logout() {
    user = null;
    notifyListeners();
  }

  Future<void> setLang(String l) async {
    lang = l;
    await db.setSetting('locale', l);
    notifyListeners();
  }

  Future<void> setPrinter(String host, int width) async {
    printerHost = host.trim();
    paperWidth = width;
    await db.setSetting('printer_host', printerHost);
    await db.setSetting('paper_width', '$width');
    notifyListeners();
  }

  /// Sends to the LAN printer if one is configured. Returns false when no
  /// printer is set up (the on-screen preview is still shown).
  Future<bool> printLines(List<RLine> lines) async {
    if (printerHost.isEmpty || !PrinterTransport.lanSupported) return false;
    await PrinterTransport.lan(printerHost)!.send(toEscPos(lines));
    return true;
  }

  String role(String r) => S(lang).t('role_$r');
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  static AppState read(BuildContext context) =>
      (context.getElementForInheritedWidgetOfExactType<AppScope>()!.widget as AppScope).notifier!;
}
