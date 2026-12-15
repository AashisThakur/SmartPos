import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/inventory.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/report_service.dart';
import 'package:marwar_pos/services/sync_service.dart';
import 'package:marwar_pos/main.dart';
import 'package:marwar_pos/ui/app_state.dart';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'sqlite_host.dart';

void main() {
  useHostSqlite();
  late AppDatabase db;
  late PosService pos;
  late InventoryService inv;
  late User cashier, manager;
  late MenuItem dal, ghewar;

  setUpAll(() async {
    await initializeDateFormatting('en');
  });

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    inv = pos.inventory;
    final users = await pos.activeUsers();
    cashier = users.firstWhere((u) => u.role == 'cashier');
    manager = users.firstWhere((u) => u.role == 'manager');
    final items = await db.select(db.items).get();
    dal = items.firstWhere((i) => i.name == 'Dal Baati Churma');
    ghewar = items.firstWhere((i) => i.name == 'Ghewar');
  });

  tearDown(() => db.close());

  Future<Bill> sell(MenuItem dish, int qty) async {
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, dish, cashier, qty: qty);
    return (await pos.settle(o, cashier, method: 'cash')).bill;
  }

  test('quantities read and type the way the kitchen counts', () {
    expect(formatQty(2500, 'g'), '2.5 kg');
    expect(formatQty(750, 'g'), '750 g');
    expect(formatQty(1250, 'ml'), '1.25 L');
    expect(formatQty(12, 'pcs'), '12 pcs');
    expect(formatQty(-300, 'g'), '-300 g');
    expect(parseQty('2.5', 'g'), 2500);
    expect(parseQty('0,75', 'ml'), 750);
    expect(parseQty('3', 'pcs'), 3);
    expect(parseQty('1.5', 'pcs'), isNull);
    expect(parseQty('abc', 'g'), isNull);
  });

  test('a recipe dish uses its ingredients when billed; a void puts them back', () async {
    final atta = await inv.saveStockItem(name: 'Atta', unit: 'g', lowLevel: 5000);
    final ghee = await inv.saveStockItem(name: 'Ghee', unit: 'g');
    await inv.setDishTracking(dal, Tracking.recipe, recipe: {atta.id: 150, ghee.id: 30});
    expect(await inv.tracking(dal.id), Tracking.recipe);

    await inv.purchase(atta, 25000, manager, costPaise: 100000, supplier: 'Shree Flour Mill');
    await inv.purchase(ghee, 2000, manager, costPaise: 120000);
    final bill = await sell(dal, 2);
    var q = await inv.levels();
    expect((q[atta.id], q[ghee.id]), (25000 - 300, 2000 - 60));

    // stock value at the last purchase price
    final rows = {for (final r in await inv.stock()) r.item.name: r};
    expect(rows['Atta']!.valuePaise, ((25000 - 300) * 100000 / 25000).round());
    expect(rows['Atta']!.isLow, isFalse);

    await pos.voidBill(bill, cashier, manager, 'Wrong table');
    q = await inv.levels();
    expect((q[atta.id], q[ghee.id]), (25000, 2000));

    // every move is queued for the server
    final out = await (db.select(db.syncOutbox)..where((o) => o.entity.equals('stock_moves'))).get();
    expect(out.map((o) => (jsonDecode(o.payloadJson) as Map)['kind']).toList(),
        ['purchase', 'purchase', 'sale', 'sale', 'void', 'void']);
  });

  test('a counted dish: made, sold, sold out, then wastage and a count', () async {
    final flour = await inv.saveStockItem(name: 'Maida', unit: 'g');
    await inv.setDishTracking(ghewar, Tracking.counted, stopAtZero: true, lowLevel: 2, recipe: {flour.id: 80});
    final cake = (await inv.countedItem(ghewar.id))!;
    expect((cake.unit, cake.stopAtZero, cake.lowLevel), ('pcs', true, 2));

    // nothing made yet: sold out
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await expectLater(pos.addItem(o, ghewar, cashier), throwsA(isA<PosException>().having((e) => e.code, 'code', 'sold_out')));

    // a batch of 5 uses 400 g of maida
    await inv.production(cake, 5, cashier);
    expect((await inv.levels())[flour.id], -400);
    await pos.addItem(o, ghewar, cashier, qty: 3);
    expect((await inv.dishStock())[ghewar.id]!.left, 2); // 3 held by the open order
    await expectLater(pos.addItem(o, ghewar, cashier, qty: 3), throwsA(isA<PosException>()));
    await pos.settle(o, cashier, method: 'upi');
    expect((await inv.levels())[cake.id], 2);
    expect((await inv.stock()).firstWhere((r) => r.item.id == cake.id).isLow, isTrue);

    // one dropped, then the count finds none left
    await inv.wastage(cake, 1, 'Dropped', cashier);
    expect(await inv.count(cake, 0, manager), -1);
    expect(await inv.count(cake, 0, manager), 0); // nothing to correct
    expect((await inv.levels())[cake.id], 0);
    expect((await inv.history(cake.id)).map((m) => m.kind), ['count', 'wastage', 'sale', 'production']);
    final audit = await (db.select(db.auditLog)..where((a) => a.action.isIn(['stock_wastage', 'stock_count']))).get();
    expect(audit, hasLength(2));

    // only managers buy and count
    await expectLater(inv.purchase(cake, 5, cashier), throwsA(isA<PosException>()));
    await expectLater(inv.count(cake, 3, cashier), throwsA(isA<PosException>()));
    await expectLater(inv.wastage(cake, 1, '', cashier), throwsA(isA<PosException>()));

    // switching tracking off keeps the history but stops counting the dish
    await inv.setDishTracking(ghewar, Tracking.none);
    expect(await inv.tracking(ghewar.id), Tracking.none);
    expect(await inv.dishStock(), isEmpty);
    final o2 = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o2, ghewar, cashier);
  });

  test("the server's level plus this device's moves it had not counted yet", () async {
    final atta = await inv.saveStockItem(name: 'Atta', unit: 'g');
    await inv.purchase(atta, 10000, manager);
    // a pull: the server counted that purchase and a sale on another counter
    final t = DateTime.now().toUtc();
    await (db.update(db.syncOutbox)..where((o) => o.sentAt.isNull()))
        .write(SyncOutboxCompanion(sentAt: Value(t.subtract(const Duration(seconds: 1)))));
    await db.into(db.stockLevels).insert(
        StockLevel(outletId: pos.ctx.outletId, stockItemId: atta.id, qty: 10000 - 700, updatedAt: t));
    await db.setSetting('stock_pulled_at', t.toIso8601String());
    expect((await inv.levels())[atta.id], 9300);
    // a wastage here, not sent yet
    await inv.wastage(atta, 300, 'Spoiled', manager);
    expect((await inv.levels())[atta.id], 9000);
    // sent, but the next pull has not happened yet: still counted here
    await (db.update(db.syncOutbox)..where((o) => o.sentAt.isNull()))
        .write(SyncOutboxCompanion(sentAt: Value(DateTime.now().toUtc().add(const Duration(seconds: 1)))));
    expect((await inv.levels())[atta.id], 9000);
  });

  testWidgets('the Stock screen: add atta, buy it, count a dish that sells out and is made', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    final state = AppState(db: db, pos: pos, reports: ReportService(db), sync: SyncService(db, pos));
    await tester.runAsync(() async {
      await state.load();
      await state.login(manager);
    });
    await tester.pumpWidget(MarwarApp(state: state));
    await settle();
    await tester.tap(find.text('Stock').first);
    await settle();
    expect(find.textContaining('No stock tracked yet'), findsOneWidget);

    // a raw material
    await tester.tap(find.byKey(const Key('stock_add')));
    await settle();
    await tester.enterText(find.byKey(const Key('stock_name')), 'Atta');
    await tester.enterText(find.byKey(const Key('stock_low_field')), '5');
    await tester.tap(find.byKey(const Key('stock_item_save')));
    await settle();
    expect(find.byKey(const Key('stock_row_Atta')), findsOneWidget);
    expect(find.text('Out of stock'), findsOneWidget);

    // 25 kg arrive
    await tester.tap(find.byKey(const Key('stock_row_Atta')));
    await settle();
    await tester.tap(find.byKey(const Key('stock_purchase')));
    await settle();
    await tester.enterText(find.byKey(const Key('stock_qty_field')), '25');
    await tester.enterText(find.byKey(const Key('stock_cost_field')), '1000');
    await tester.tap(find.byKey(const Key('stock_qty_ok')));
    await settle();
    expect(find.text('25 kg'), findsOneWidget);

    // Ghewar is counted and stops at 0
    await tester.tap(find.byKey(const Key('stock_track_dish')));
    await settle();
    await tester.tap(find.byKey(const Key('pick_Ghewar')));
    await settle();
    await tester.tap(find.text('Count the dish'));
    await settle();
    await tester.tap(find.byKey(const Key('dish_stop_at_zero')));
    await tester.tap(find.byKey(const Key('dish_stock_save')));
    await settle();
    expect(find.byKey(const Key('stock_row_Ghewar')), findsOneWidget);

    // the counter shows it sold out
    await tester.tap(find.text('Tables').first);
    await settle();
    await tester.tap(find.text('T1').first);
    await settle();
    expect(tester.widget<Text>(find.byKey(const Key('left_Ghewar'))).data, 'Sold out');
    await tester.tap(find.byTooltip('Back'));
    await settle();

    // 6 made in the kitchen: 6 left
    await tester.tap(find.text('Stock').first);
    await settle();
    await tester.tap(find.byKey(const Key('stock_row_Ghewar')));
    await settle();
    await tester.tap(find.byKey(const Key('stock_made')));
    await settle();
    await tester.enterText(find.byKey(const Key('stock_qty_field')), '6');
    await tester.tap(find.byKey(const Key('stock_qty_ok')));
    await settle();
    expect(find.text('6 pcs'), findsOneWidget);
    await tester.tap(find.text('Tables').first);
    await settle();
    await tester.tap(find.text('T1').first);
    await settle();
    expect(tester.widget<Text>(find.byKey(const Key('left_Ghewar'))).data, '6 left');

    await tester.pumpWidget(const SizedBox());
    await settle();
    state.sync.dispose();
    await tester.pump(const Duration(seconds: 10)); // the last message's timer
  });
}
