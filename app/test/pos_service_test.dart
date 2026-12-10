import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/core/bill_math.dart';
import 'package:marwar_pos/core/format.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/printing/receipt.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/demo_data.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/report_service.dart';

import 'sqlite_host.dart';

late AppDatabase db;
late PosService pos;
late User owner, manager, cashier, captain;

Future<MenuItem> item(String name) =>
    (db.select(db.items)..where((i) => i.name.equals(name))).getSingle();
Future<DiningTable> table(String name) =>
    (db.select(db.restaurantTables)..where((t) => t.name.equals(name))).getSingle();

void main() {
  useHostSqlite();
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final ctx = await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync());
    pos = PosService(db, ctx);
    final users = await pos.activeUsers();
    User r(String role) => users.firstWhere((u) => u.role == role);
    owner = r('owner');
    manager = r('manager');
    cashier = r('cashier');
    captain = r('captain');
  });
  tearDown(() => db.close());

  test('seed loads demo outlet, users, menu', () async {
    expect((await pos.outlet()).billPrefix, 'MRW');
    expect((await db.select(db.items).get()).length, 26);
    expect((await db.select(db.restaurantTables).get()).length, 14);
    expect(await pos.verifyPin('3333'), isNotNull);
    expect((await pos.verifyPin('3333'))!.name, 'Ravi');
    expect(await pos.verifyPin('9999'), isNull);
    expect(await pos.verifyPin('3333', minRole: 'manager'), isNull);
    expect((await pos.verifyPin('2222', minRole: 'manager'))!.name, 'Meena');
  });

  test('full dine-in flow: order, KOT, bill with discount, numbering, outbox, audit', () async {
    final t1 = await table('T1');
    final o = await pos.openOrder(tableId: t1.id, orderType: 'dine_in', covers: 3, by: captain);
    await expectLater(pos.openOrder(tableId: t1.id, orderType: 'dine_in', by: captain),
        throwsA(isA<PosException>()));

    final thali = await item('Marwari Thali');
    final roti = await item('Bajre ki Roti');
    await pos.addItem(o, thali, captain, qty: 2);
    await pos.addItem(o, roti, captain, qty: 2);
    await pos.addItem(o, roti, captain); // merges into the unsent line
    var lines = await pos.activeLines(o.id);
    expect(lines.length, 2);
    expect(lines.firstWhere((l) => l.itemId == roti.id).qty, 3);

    final kot = await pos.sendKot(o, captain);
    expect(kot!.kot.kotNo, 1);
    expect(kot.lines.length, 2);
    expect(await pos.sendKot(o, captain), isNull);

    await pos.addItem(o, await item('Masala Chaas'), captain, qty: 3);
    final kot2 = await pos.sendKot(o, captain);
    expect(kot2!.kot.kotNo, 2);

    // captains cannot bill, discount needs a manager and a reason
    expect(() => pos.settle(o, captain, method: 'cash'), throwsA(isA<PosException>()));
    await expectLater(
        pos.settle(o, cashier, method: 'upi', discountKind: DiscountKind.percent, discountValue: 1000,
            discountReason: 'Regular', approver: cashier),
        throwsA(isA<PosException>()));

    final res = await pos.settle(o, cashier,
        method: 'upi', discountKind: DiscountKind.percent, discountValue: 1000,
        discountReason: 'Regular guest', approver: manager);
    // 2x380 + 3x30 + 3x50 = 1000.00 ; -10% = 900 ; +5% GST = 945.00
    expect(res.bill.subtotalPaise, 100000);
    expect(res.bill.discountPaise, 10000);
    expect(res.bill.cgstPaise + res.bill.sgstPaise, 4500);
    expect(res.bill.totalPaise, 94500);
    expect(res.bill.billNo, 1);
    expect(res.bill.billNumber, 'MRW/${financialYear(DateTime.now())}/000001');
    expect(res.bill.tableLabel, 'T1');
    expect(res.payment.amountPaise, 94500);
    expect((await pos.orderById(o.id)).status, 'billed');
    expect(await pos.openOrderForTable(t1.id), isNull);

    // second bill gets the next number
    final o2 = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o2, await item('Ghewar'), cashier);
    final res2 = await pos.settle(o2, cashier, method: 'cash');
    expect(res2.bill.billNo, 2);
    expect(res2.kot, isNotNull); // unsent lines are sent to the kitchen automatically

    // outbox has rows for each entity
    final out = await db.select(db.syncOutbox).get();
    final entities = out.map((e) => e.entity).toSet();
    expect(entities, containsAll(['orders', 'order_lines', 'kots', 'bills', 'bill_lines', 'payments', 'audit_log', 'bill_number_blocks']));
    final billPayload = jsonDecode(out.firstWhere((e) => e.entity == 'bills').payloadJson) as Map;
    expect(billPayload['total_paise'], 94500);
    expect(billPayload['table_name'], 'T1');
    expect(billPayload['client_id'], pos.ctx.clientId);
    expect(billPayload['created_at'], endsWith('Z'));

    expect(await pos.verifyAuditChain(), isNull);
  });

  test('bills are insert-only at the database level', () async {
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Ghewar'), cashier);
    final res = await pos.settle(o, cashier, method: 'cash');
    await expectLater(
        db.customStatement("UPDATE bills SET total_paise = 1 WHERE id = '${res.bill.id}'"),
        throwsA(anything));
    await expectLater(db.customStatement("DELETE FROM bills WHERE id = '${res.bill.id}'"), throwsA(anything));
    await expectLater(db.customStatement('DELETE FROM audit_log'), throwsA(anything));
  });

  test('void needs manager + reason, excluded from sales, audited', () async {
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Laal Maas'), cashier);
    final res = await pos.settle(o, cashier, method: 'card');
    expect(() => pos.voidBill(res.bill, cashier, cashier, 'oops'), throwsA(isA<PosException>()));
    expect(() => pos.voidBill(res.bill, cashier, manager, '  '), throwsA(isA<PosException>()));
    await pos.voidBill(res.bill, cashier, manager, 'Guest left');
    await expectLater(pos.voidBill(res.bill, cashier, manager, 'again'), throwsA(isA<PosException>()));

    final s = await ReportService(db).day(DateTime.now());
    expect(s.bills, 0);
    expect(s.netSalesPaise, 0);
    expect(s.voidCount, 1);
    expect(s.voids.single.approver, 'Meena');
    expect(await pos.verifyAuditChain(), isNull);
  });

  test('audit chain detects tampering', () async {
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Ghewar'), cashier);
    await pos.settle(o, cashier, method: 'cash');
    await pos.updateItem(await item('Ghewar'), manager, pricePaise: 13000);
    expect(await pos.verifyAuditChain(), isNull);
    // Simulate an attacker editing the log by bypassing the trigger.
    await db.customStatement('DROP TRIGGER audit_log_no_update');
    await db.customStatement("UPDATE audit_log SET after_json = '{}' WHERE action = 'bill_created'");
    expect(await pos.verifyAuditChain(), 1);
  });

  test('menu price change keeps old bills unchanged and records history', () async {
    final ghewar = await item('Ghewar');
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, ghewar, cashier);
    final res = await pos.settle(o, cashier, method: 'cash');
    expect(() => pos.updateItem(ghewar, cashier, pricePaise: 1), throwsA(isA<PosException>()));
    await pos.updateItem(ghewar, owner, pricePaise: 15000);
    final bl = await (db.select(db.billLines)..where((l) => l.billId.equals(res.bill.id))).getSingle();
    expect(bl.unitPricePaise, 12000);
    final hist = await db.select(db.itemPriceHistory).get();
    expect(hist.single.newPricePaise, 15000);
  });

  test('qty changes and manager-approved cancel of sent items', () async {
    final o = await pos.openOrder(orderType: 'takeaway', by: captain);
    await pos.addItem(o, await item('Mirchi Vada'), captain, qty: 2);
    var l = (await pos.activeLines(o.id)).single;
    await pos.changeQty(l, -2);
    expect(await pos.activeLines(o.id), isEmpty);
    await pos.addItem(o, await item('Mirchi Vada'), captain, qty: 1);
    await pos.sendKot(o, captain);
    l = (await pos.activeLines(o.id)).single;
    expect(() => pos.changeQty(l, 1), throwsA(isA<PosException>()));
    await pos.cancelSentLine(l, captain, manager, 'Guest changed mind');
    expect(await pos.activeLines(o.id), isEmpty);
    await pos.cancelEmptyOrder(o);
    expect((await pos.orderById(o.id)).status, 'cancelled');
  });

  test('without standalone mode, billing stops when bill numbers run out', () async {
    await db.setSetting('standalone', '0');
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Ghewar'), cashier);
    await expectLater(pos.settle(o, cashier, method: 'cash'),
        throwsA(isA<PosException>().having((e) => e.code, 'code', 'no_bill_numbers')));
    // a server-reserved block makes it work, starting at the block start
    await db.into(db.billNumberBlocks).insert(BillBlock(
        id: newId(), clientId: pos.ctx.clientId, outletId: pos.ctx.outletId, deviceId: pos.ctx.deviceId,
        fy: financialYear(DateTime.now()), startNo: 401, endNo: 402, createdAt: DateTime.now().toUtc()));
    expect(await pos.remainingBillNumbers(), 2);
    final res = await pos.settle(o, cashier, method: 'cash');
    expect(res.bill.billNo, 401);
    expect(await pos.remainingBillNumbers(), 1);
  });

  test('demo generator + reports reconcile with raw bills', () async {
    final n = await DemoDataGenerator(pos).generate(days: 3);
    expect(n, greaterThan(50));
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - 3);
    final to = DateTime(now.year, now.month, now.day + 1);
    final s = await ReportService(db).summary(from, to);
    final bills = await db.select(db.bills).get();
    final voided = (await db.select(db.voids).get()).map((v) => v.billId).toSet();
    final valid = bills.where((b) => !voided.contains(b.id));
    expect(s.bills, valid.length);
    expect(s.netSalesPaise, valid.fold<int>(0, (a, b) => a + b.totalPaise));
    expect(s.daily.fold<int>(0, (a, d) => a + d.salesPaise), s.netSalesPaise);
    expect(s.hourly.fold<int>(0, (a, h) => a + h), s.netSalesPaise);
    expect(s.payments.values.fold<int>(0, (a, p) => a + p), s.netSalesPaise);
    expect(s.staff.fold<int>(0, (a, p) => a + p.paise), s.netSalesPaise);
    expect(s.categories.fold<int>(0, (a, c) => a + c.paise), s.taxablePaise);
    expect(s.netSalesPaise, s.taxablePaise + s.taxPaise + s.roundOffPaise);
    // gap-free numbering for this device
    final nos = bills.map((b) => b.billNo).toList()..sort();
    expect(nos, List.generate(nos.length, (i) => i + 1));
    expect(await pos.verifyAuditChain(), isNull);
  });

  test('receipt rendering and ESC/POS bytes', () async {
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Dal Baati Churma'), cashier, qty: 2);
    final res = await pos.settle(o, cashier, method: 'cash');
    final lines = billReceipt(
        outlet: await pos.outlet(), bill: res.bill, lines: res.lines, payment: res.payment, cashierName: 'Ravi');
    for (final l in lines.where((l) => !l.text.contains('धन्य'))) {
      expect(l.text.length, lessThanOrEqualTo(l.big ? 16 : 32), reason: l.text);
    }
    expect(lines.map((l) => l.text).join('\n'), contains('546.00'));
    final bytes = toEscPos(lines);
    expect(bytes.take(2), [0x1B, 0x40]);
    expect(bytes.sublist(bytes.length - 4), [0x1D, 0x56, 0x42, 0x00]);
    expect(bytes.every((b) => b >= 0 && b <= 255), isTrue);
  });

  test('reset clears transactions for server enrolment', () async {
    await DemoDataGenerator(pos).generate(days: 0);
    await resetTransactions(db);
    expect(await db.select(db.bills).get(), isEmpty);
    expect(await db.select(db.syncOutbox).get(), isEmpty);
    expect(await db.getSetting('allow_reset'), isNull);
    // triggers active again
    final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
    await pos.addItem(o, await item('Ghewar'), cashier);
    await pos.settle(o, cashier, method: 'cash');
    await expectLater(db.customStatement('DELETE FROM bills'), throwsA(anything));
    expect(Variable.withString('x'), isNotNull);
  });
}
