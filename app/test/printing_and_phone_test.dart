import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:marwar_pos/printing/epos.dart';
import 'package:marwar_pos/printing/receipt.dart';
import 'package:marwar_pos/printing/receipt_html.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/report_service.dart';
import 'package:marwar_pos/services/sync_service.dart';
import 'package:marwar_pos/ui/app_state.dart';

import 'sqlite_host.dart';

void main() {
  useHostSqlite();

  group('browser printing', () {
    test('the HTML receipt keeps alignment, bold, size, Hindi and ₹, and escapes text', () {
      final html = receiptHtml([
        const RLine('Shree <Annapurna> & Sons', bold: true, big: true, align: RAlign.center),
        const RLine('Total ₹ 410.00', align: RAlign.right),
        const RLine('धन्यवाद! फिर पधारें।', align: RAlign.center),
        const RLine('Mirchi Vada      2   120.00'),
      ], width: 32, title: 'MRW-000043');
      expect(html, contains('<title>MRW-000043</title>'));
      expect(html, contains('<div class="l c b big">Shree &lt;Annapurna&gt; &amp; Sons</div>'));
      expect(html, contains('<div class="l r">Total ₹ 410.00</div>'));
      expect(html, contains('धन्यवाद! फिर पधारें।'));
      // spacing inside a line is kept, so the columns line up on paper
      expect(html, contains('<div class="l">Mirchi Vada      2   120.00</div>'));
      expect(html, contains('white-space:pre'));
      expect(html, contains('width:48.0mm')); // 58 mm paper
      expect(receiptHtml(const [], width: 48), contains('width:72.0mm')); // 80 mm paper
    });

    test('Epson ePOS: the ESC/POS bytes go as hex over HTTPS; failures name the cause', () async {
      late http.Request sent;
      var reply = '<response success="true" code="" status="251658262"/>';
      final client = MockClient((req) async {
        sent = req;
        return http.Response(reply, 200);
      });
      await eposPrint('10.67.238.218:9100', [0x1b, 0x40, 0x41, 0x0a], client: client);
      expect(sent.url.toString(), 'https://10.67.238.218/cgi-bin/epos/service.cgi?devid=local_printer&timeout=10000');
      expect(sent.body, contains('<command>1b40410a</command>'));
      expect(sent.headers['Content-Type'], startsWith('text/xml'));

      reply = '<response success="false" code="EPTR_COVER_OPEN" status="0"/>';
      await expectLater(eposPrint('10.67.238.218', [0x41], client: client),
          throwsA(isA<PrinterException>().having((e) => e.coverOpen, 'cover open', isTrue)));
      reply = '<response success="false" code="EPTR_REC_EMPTY" status="0"/>';
      await expectLater(eposPrint('10.67.238.218', [0x41], client: client),
          throwsA(isA<PrinterException>().having((e) => e.paperOut, 'paper out', isTrue)));
    });

    test('printer address: IP alone uses port 9100, IP:port is honoured, bad ports rejected', () {
      expect(parsePrinterAddress(''), isNull);
      expect(parsePrinterAddress(' 192.168.1.50 '), ('192.168.1.50', 9100));
      expect(parsePrinterAddress('192.168.1.50:9101'), ('192.168.1.50', 9101));
      expect(parsePrinterAddress('printer.local:9100'), ('printer.local', 9100));
      expect(parsePrinterAddress('192.168.1.50:'), isNull);
      expect(parsePrinterAddress('192.168.1.50:70000'), isNull);
      expect(parsePrinterAddress(':9100'), isNull);
    });

    test('the test page fits the paper and its number line fills exactly one line', () {
      for (final w in [32, 48]) {
        final lines = testReceipt(outletName: 'Marwar Bhojnalaya, Sardarpura', printer: '192.168.1.50', width: w);
        for (final l in lines) {
          expect(l.text.length, lessThanOrEqualTo(l.big ? w ~/ 2 : w), reason: l.text);
        }
        expect(lines.where((l) => RegExp(r'^[0-9]+$').hasMatch(l.text)).single.text.length, w);
      }
    });
  });

  group('phone layout', () {
    late AppDatabase db;
    late AppState state;

    setUpAll(() async {
      await initializeDateFormatting('en');
      await initializeDateFormatting('hi');
    });

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final ctx = await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync());
      final pos = PosService(db, ctx);
      state = AppState(db: db, pos: pos, reports: ReportService(db), sync: SyncService(db, pos));
      await state.load();
      final owner = (await pos.activeUsers()).firstWhere((u) => u.role == 'owner');
      // a running table and a bill, so the screens have something to show
      final t = (await db.select(db.restaurantTables).get()).first;
      final order = await pos.openOrder(tableId: t.id, orderType: 'dine_in', by: owner);
      final dish = (await db.select(db.items).get()).first;
      await pos.addItem(order, dish, owner);
      final takeaway = await pos.openOrder(orderType: 'takeaway', by: owner);
      await pos.addItem(takeaway, dish, owner);
      await pos.settle(takeaway, owner, method: 'cash');
      await state.login(owner);
    });

    tearDown(() async {
      state.sync.dispose();
      await db.close();
    });

    testWidgets('every screen fits a 390 px wide phone, with the bottom navigation', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await tester.pumpWidget(MarwarApp(state: state));
      await settle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Dashboard'), findsWidgets);

      // tabs, then the screens behind "More"
      for (final tab in ['Online', 'Bills', 'Dashboard', 'Tables']) {
        await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
        await settle();
      }
      for (final more in ['nav_reports', 'nav_menu', 'nav_stock', 'nav_staff', 'nav_audit', 'nav_kitchen', 'nav_settings']) {
        await tester.tap(find.byKey(const Key('nav_more')));
        await settle();
        await tester.ensureVisible(find.byKey(Key('more_$more')));
        await settle();
        await tester.tap(find.byKey(Key('more_$more')));
        await settle();
      }
      expect(find.byKey(const Key('test_print')), findsOneWidget);

      // the order screen: dishes, then the order behind "View order"
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Tables')));
      await settle();
      await tester.tap(find.text('T1').first);
      await settle();
      expect(find.byKey(const Key('view_order')), findsOneWidget);
      await tester.tap(find.byKey(const Key('view_order')));
      await settle();
      expect(find.byKey(const Key('back_to_menu')), findsOneWidget);
      await tester.tap(find.text('Bill').last);
      await settle();
      expect(find.byKey(const Key('settle')), findsOneWidget);
      // a layout overflow anywhere above fails the test on its own

      // close the dialog and the app so no timers are left running
      await tester.tap(find.byTooltip('Cancel'));
      await settle();
      await tester.pumpWidget(const SizedBox());
      await settle();
      await tester.pump(const Duration(minutes: 1));
    });
  });
}
