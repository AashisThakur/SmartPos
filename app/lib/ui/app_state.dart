import 'package:flutter/material.dart';

import '../data/db.dart';
import '../l10n/strings.dart';
import '../printing/browser_print.dart';
import '../printing/receipt.dart';
import '../printing/receipt_html.dart';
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

  /// Browser counter: open the print window after each bill and KOT.
  bool browserAutoPrint = false;

  Future<void> load() async {
    lang = await db.getSetting('locale') ?? 'en';
    printerHost = await db.getSetting('printer_host') ?? '';
    paperWidth = int.tryParse(await db.getSetting('paper_width') ?? '') ?? 32;
    browserAutoPrint = await db.getSetting('browser_auto_print') == '1';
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

  Future<void> setBrowserAutoPrint(bool on) async {
    browserAutoPrint = on;
    await db.setSetting('browser_auto_print', on ? '1' : '0');
    notifyListeners();
  }

  /// The browser counter prints through the browser's print window; Android
  /// and Windows send ESC/POS straight to a LAN printer.
  bool get printsViaBrowser => !PrinterTransport.lanSupported && BrowserPrinter.supported;

  /// Whether bills and KOTs print by themselves, without pressing Print.
  bool get autoPrints => printsViaBrowser ? browserAutoPrint : PrinterTransport.lanSupported && printerHost.isNotEmpty;

  /// Prints [lines]. Returns false when there is no printer to print to
  /// (the on-screen preview is still shown), or for an automatic print the
  /// user has not switched on. Throws when the printer cannot be reached.
  Future<bool> printLines(List<RLine> lines, {bool auto = false, String title = 'Receipt'}) async {
    if (printsViaBrowser) {
      if (auto && !browserAutoPrint) return false;
      await BrowserPrinter.print(receiptHtml(lines, width: paperWidth, title: title));
      return true;
    }
    final target = parsePrinterAddress(printerHost);
    if (target == null || !PrinterTransport.lanSupported) return false;
    await PrinterTransport.lan(target.$1, port: target.$2)!.send(toEscPos(lines));
    return true;
  }

  String role(String r) => S(lang).t('role_$r');
}

/// "192.168.1.50" or "192.168.1.50:9100" → (host, port). Null when empty
/// or the port is not a number between 1 and 65535.
(String, int)? parsePrinterAddress(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final i = t.lastIndexOf(':');
  if (i < 0) return (t, 9100);
  final port = int.tryParse(t.substring(i + 1));
  if (i == 0 || port == null || port < 1 || port > 65535) return null;
  return (t.substring(0, i), port);
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  static AppState read(BuildContext context) =>
      (context.getElementForInheritedWidgetOfExactType<AppScope>()!.widget as AppScope).notifier!;
}
