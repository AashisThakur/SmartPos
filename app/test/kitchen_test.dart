import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/main.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/kitchen.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/report_service.dart';
import 'package:marwar_pos/services/sync_service.dart';
import 'package:marwar_pos/ui/app_state.dart';
import 'package:marwar_pos/ui/kitchen_screen.dart';
import 'package:marwar_pos/ui/login_screen.dart';

import 'sqlite_host.dart';

void main() {
  useHostSqlite();
  late AppDatabase db;
  late PosService pos;
  late User captain, manager;
  late MenuItem dal, chaas;
  late DiningTable t1;

  setUpAll(() async {
    await initializeDateFormatting('en');
  });

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    final users = await pos.activeUsers();
    captain = users.firstWhere((u) => u.role == 'captain');
    manager = users.firstWhere((u) => u.role == 'manager');
    final items = await db.select(db.items).get();
    dal = items.firstWhere((i) => i.name == 'Dal Baati Churma');
    chaas = items.firstWhere((i) => i.name == 'Masala Chaas');
    t1 = (await db.select(db.restaurantTables).get()).firstWhere((t) => t.name == 'T1');
  });

  tearDown(() => db.close());

  Future<PosOrder> sendKot({int dalQty = 2}) async {
    final order = await pos.openOrder(tableId: t1.id, orderType: 'dine_in', by: captain);
    await pos.addItem(order, dal, captain, qty: dalQty, note: 'kam teekha');
    await pos.addItem(order, chaas, captain);
    await pos.sendKot(order, captain);
    return order;
  }

  test('a ticket is ready when every dish is cooked; each station sees only its own dishes', () async {
    final order = await sendKot();
    final kitchen = KitchenService(db, pos);
    var t = (await kitchen.load()).single;
    expect((t.tableName, t.byName, t.kot.kotNo), ('T1', captain.name, 1));
    expect(t.pendingFor({}), isTrue);
    expect(t.ready, isFalse);

    // the drinks counter only sees the chaas, and finishes it
    final drinks = {chaas.categoryId};
    expect(t.linesFor(drinks).map((l) => l.line.itemName), ['Masala Chaas']);
    await pos.markKitchen(t.linesFor(drinks).map((l) => l.line), 'done');
    t = (await kitchen.load()).single;
    expect(t.pendingFor(drinks), isFalse);
    expect(t.readyFor(drinks), isTrue);
    expect(t.pendingFor({}), isTrue); // the dal is still cooking
    expect(await kitchen.watchReady().first, isEmpty);

    // the main kitchen finishes the dal: the whole order is ready
    await pos.markKitchen(t.lines.map((l) => l.line), 'done');
    t = (await kitchen.load()).single;
    expect(t.ready, isTrue);
    expect(t.readyAt, isNotNull);
    expect((await kitchen.watchReady().first).keys, [order.id]);

    // recalled by mistake, then done again
    await pos.markKitchen(t.lines.map((l) => l.line), 'cooking');
    t = (await kitchen.load()).single;
    expect((t.ready, t.lines.first.mark!.doneAt), (false, null));
    await pos.markKitchen(t.lines.map((l) => l.line), 'done');

    // served: no longer waiting anywhere
    await pos.markKitchen((await kitchen.load()).single.active.map((l) => l.line), 'served');
    expect(await kitchen.watchReady().first, isEmpty);
    expect((await kitchen.load()).single.served, isTrue);

    // every change goes to the server for the other devices
    final out = await (db.select(db.syncOutbox)..where((o) => o.entity.equals('kot_line_status'))).get();
    expect(out, hasLength(8));
    final p = jsonDecode(out.last.payloadJson) as Map<String, dynamic>;
    expect(p.keys, containsAll(['id', 'kot_id', 'order_id', 'state', 'done_at', 'served_at', 'device_id', 'updated_at']));
    expect(p['state'], 'served');
  });

  test('a cancelled dish shows until the kitchen clears it, and never counts as ready', () async {
    await sendKot();
    final kitchen = KitchenService(db, pos);
    final first = (await kitchen.load()).single;
    await pos.markKitchen(first.lines.map((l) => l.line), 'done');

    // a second KOT whose only dish is then cancelled
    final order = await pos.orderById(first.order.id);
    await pos.addItem(order, dal, captain);
    await pos.sendKot(order, captain);
    final extra = (await kitchen.load()).last;
    await pos.cancelSentLine(extra.lines.single.line, captain, manager, 'Guest changed mind');
    var t = (await kitchen.load()).last;
    expect(t.lines.single.cancelled, isTrue);
    expect(t.pendingFor({}), isTrue);
    expect(t.ready, isFalse);

    await pos.markKitchen(t.lines.map((l) => l.line), 'done'); // "Clear"
    t = (await kitchen.load()).last;
    expect(t.pendingFor({}), isFalse);
    expect(t.ready, isFalse);
    // the first ticket stays ready for the waiter
    expect((await kitchen.watchReady().first)[order.id]!.map((x) => x.kot.kotNo), [1]);
  });

  test("a mark is always newer than the last one, even when another device's clock is ahead", () async {
    await sendKot();
    final line = (await KitchenService(db, pos).load()).single.lines.first.line;
    final ahead = pos.now().add(const Duration(hours: 1));
    await db.into(db.kotLineStatus).insert(KitchenMark(
        id: line.id,
        clientId: pos.ctx.clientId,
        outletId: pos.ctx.outletId,
        kotId: line.kotId!,
        orderId: line.orderId,
        state: 'done',
        doneAt: ahead,
        deviceId: 'other',
        updatedAt: ahead));
    await pos.markKitchen([line], 'served');
    final m = await (db.select(db.kotLineStatus)..where((x) => x.id.equals(line.id))).getSingle();
    expect(m.state, 'served');
    expect(m.updatedAt.isAfter(ahead), isTrue);
    expect(m.doneAt, ahead);
  });

  test('a counter updated from the version without the kitchen display pulls everything once more', () async {
    // marks made while it still ran the old version were skipped by its pulls
    await db.setSetting('pull_version', '2');
    await db.setSetting('pull_cursor', '2026-12-15T09:00:00.000Z');
    final sync = SyncService(db, pos);
    await sync.init();
    expect(await db.getSetting('pull_cursor'), '');
    expect(await db.getSetting('pull_version'), SyncService.pullVersion);
    sync.dispose();
  });

  test('ticket timers read mm:ss, then hours', () {
    expect(kitchenClock(const Duration(minutes: 7, seconds: 5)), '07:05');
    expect(kitchenClock(const Duration(minutes: 72)), '1h 12m');
    expect(kitchenClock(const Duration(seconds: -3)), '00:00');
  });

  group('screens', () {
    late AppState state;

    setUp(() async {
      state = AppState(db: db, pos: pos, reports: ReportService(db), sync: SyncService(db, pos));
      await state.load();
    });

    tearDown(() => state.sync.dispose());

    Future<void> Function() settler(WidgetTester tester) => () async {
          for (var i = 0; i < 6; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
            await tester.pump(const Duration(milliseconds: 200));
          }
        };

    testWidgets('kitchen mode: no sign-in, a red timer, Ready and recall, a manager PIN to leave', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settle = settler(tester);

      final start = DateTime.now().toUtc();
      pos.clockOverride = start;
      await tester.runAsync(() async {
        await sendKot();
        await state.setKitchenMode(true);
      });
      pos.clockOverride = start.add(const Duration(minutes: 25));

      await tester.pumpWidget(MarwarApp(state: state));
      await settle();
      expect(find.byType(KitchenModeScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byKey(const Key('kds_ticket_1')), findsOneWidget);
      expect(find.text('T1'), findsOneWidget);
      expect(find.text('25:00'), findsOneWidget);
      expect(find.text('kam teekha'), findsOneWidget);
      expect(find.text('Oldest 25:00'), findsOneWidget);

      await tester.tap(find.byKey(const Key('kds_ready_1')));
      await settle();
      expect(find.byKey(const Key('kds_ticket_1')), findsNothing);
      expect(find.byKey(const Key('kds_recent_1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('kds_recent_1')));
      await settle();
      await tester.tap(find.byKey(const Key('kds_recall_ok')));
      await settle();
      expect(find.byKey(const Key('kds_ticket_1')), findsOneWidget);

      // leaving needs a manager PIN
      await tester.tap(find.byKey(const Key('kds_menu')));
      await settle();
      await tester.tap(find.byKey(const Key('kds_exit')));
      await settle();
      for (final d in '2222'.split('')) {
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(d)));
        await settle();
      }
      expect(state.kitchenMode, isFalse);
      expect(find.byType(LoginScreen), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await settle();
    });

    testWidgets('a read error is shown, not a blank screen, and clears by itself', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settle = settler(tester);
      await tester.runAsync(() async {
        await sendKot();
        await state.setKitchenMode(true);
        await db.customStatement('DROP TABLE kot_line_status');
      });
      await tester.pumpWidget(MarwarApp(state: state));
      await settle();
      expect(find.byKey(const Key('kds_load_error')), findsOneWidget);

      await tester.runAsync(() => db.createMigrator().createTable(db.kotLineStatus));
      await tester.pump(const Duration(seconds: 3)); // the next retry
      await settle();
      expect(find.byKey(const Key('kds_load_error')), findsNothing);
      expect(find.byKey(const Key('kds_ticket_1')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await settle();
    });

    testWidgets('the counter: food-ready message, a chip on the table, Served on the order', (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settle = settler(tester);

      late PosOrder order;
      await tester.runAsync(() async {
        order = await sendKot();
        await state.login(captain);
      });
      await tester.pumpWidget(MarwarApp(state: state));
      await settle();
      expect(find.byKey(const Key('food_ready_T1')), findsNothing);

      // the kitchen (another device) finishes the ticket
      await tester.runAsync(() async {
        final t = (await state.kitchen.load()).single;
        await pos.markKitchen(t.lines.map((l) => l.line), 'done');
      });
      await settle();
      expect(find.text('T1: food ready (KOT 1)'), findsOneWidget);
      expect(find.byKey(const Key('food_ready_T1')), findsOneWidget);

      await tester.tap(find.text('T1').first);
      await settle();
      expect(find.byKey(const Key('food_ready_banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('kitchen_served')));
      await settle();
      expect(find.byKey(const Key('food_ready_banner')), findsNothing);
      expect(await tester.runAsync(() => state.kitchen.watchReady().first), isEmpty);
      expect(order.id, isNotEmpty);

      await tester.pumpWidget(const SizedBox());
      await settle();
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
