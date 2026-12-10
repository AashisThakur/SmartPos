import 'dart:math';

import '../core/bill_math.dart';
import '../data/db.dart';
import 'pos_service.dart';

/// Generates realistic sales history through the real billing code path,
/// so the dashboard has something to show in a pitch.
class DemoDataGenerator {
  DemoDataGenerator(this.pos, {int seed = 7}) : _r = Random(seed);
  final PosService pos;
  final Random _r;

  Future<int> generate({int days = 14, void Function(double)? onProgress}) async {
    final db = pos.db;
    // never on a counter connected to a real restaurant: the bills would sync
    if (await db.getSetting('standalone') == '0') throw PosException('demo_needs_standalone');
    final hasBills = await (db.select(db.bills)..limit(1)).get();
    if (hasBills.isNotEmpty) throw PosException('bills_exist');

    final users = await pos.activeUsers();
    User role(String r) => users.firstWhere((u) => u.role == r);
    final cashier = role('cashier'), manager = role('manager'), captain = role('captain'), owner = role('owner');
    final items = await (db.select(db.items)..where((i) => i.active.equals(true))).get();
    final cats = {for (final c in await db.select(db.categories).get()) c.id: c.name};
    final tables = await (db.select(db.restaurantTables)).get();
    List<MenuItem> inCat(String prefix) =>
        items.where((i) => (cats[i.categoryId] ?? '').startsWith(prefix)).toList();
    final mains = inCat('Rajasthani'), breads = inCat('Breads'), starters = inCat('Starters');
    final sweets = inCat('Sweets'), drinks = inCat('Beverages'), rice = inCat('Rice');

    final today = DateTime.now();
    var count = 0;
    await db.transaction(() async {
      for (var d = days; d >= 0; d--) {
        final day = DateTime(today.year, today.month, today.day - d);
        final weekend = day.weekday >= DateTime.friday;
        var n = (weekend ? 48 : 34) + _r.nextInt(12);
        if (d == 0) n = (n * 0.45).round(); // today is still in progress
        final times = <DateTime>[];
        for (var i = 0; i < n; i++) {
          final slot = _r.nextDouble();
          final (h, span) = slot < 0.45 ? (12, 3.5) : slot < 0.55 ? (16, 2.5) : (19, 3.8);
          final minutes = (_r.nextDouble() * span * 60).round();
          times.add(DateTime(day.year, day.month, day.day, h).add(Duration(minutes: minutes, milliseconds: i * 10)));
        }
        times.sort();
        for (final t in times) {
          if (d == 0 && t.isAfter(today.subtract(const Duration(minutes: 20)))) continue;
          final takeaway = _r.nextDouble() < 0.22;
          final table = takeaway ? null : tables[_r.nextInt(tables.length)];
          final covers = takeaway ? 1 : 1 + _r.nextInt(table!.seats);
          // (takeaways count one guest)
          pos.clockOverride = t.subtract(Duration(minutes: 35 + _r.nextInt(25)));
          final waiter = _r.nextDouble() < 0.7 ? captain : cashier;
          final order = await pos.openOrder(
              tableId: table?.id, orderType: takeaway ? 'takeaway' : 'dine_in', covers: covers, by: waiter);
          Future<void> add(List<MenuItem> from, int qty) =>
              pos.addItem(order, from[_r.nextInt(from.length)], waiter, qty: qty);
          if (_r.nextDouble() < 0.5) await add(starters, 1 + _r.nextInt(2));
          await add(mains, max(1, covers ~/ 2 + _r.nextInt(2)));
          if (covers > 2) await add(mains, 1);
          await add(breads, covers + _r.nextInt(covers + 2));
          if (_r.nextDouble() < 0.3) await add(rice, 1);
          if (_r.nextDouble() < 0.4) await add(sweets, 1 + _r.nextInt(2));
          if (_r.nextDouble() < 0.6) await add(drinks, max(1, covers - _r.nextInt(2)));
          await pos.sendKot(order, waiter);
          pos.clockOverride = t;
          final p = _r.nextDouble();
          final method = p < 0.56 ? 'upi' : p < 0.9 ? 'cash' : 'card';
          final disc = _r.nextDouble() < 0.06;
          final biller = _r.nextDouble() < 0.8 ? cashier : manager;
          final res = await pos.settle(order, biller,
              method: method,
              discountKind: disc ? DiscountKind.percent : DiscountKind.none,
              discountValue: disc ? [500, 1000, 1500][_r.nextInt(3)] : 0,
              discountReason: disc ? ['Regular guest', 'Family function booking', 'Delay in service'][_r.nextInt(3)] : '',
              approver: disc ? manager : null);
          if (_r.nextDouble() < 0.012) {
            // keep audit entries strictly time-ordered: void lands before the next bill
            pos.clockOverride = t.add(const Duration(milliseconds: 5));
            await pos.voidBill(res.bill, biller, _r.nextBool() ? manager : owner,
                ['Guest cancelled order', 'Wrong table billed', 'Duplicate bill'][_r.nextInt(3)]);
          }
          count++;
        }
        onProgress?.call((days - d + 1) / (days + 1));
      }
    });
    pos.clockOverride = null;
    await openRunningTables(cashier: cashier, captain: captain, items: items, tables: tables);
    return count;
  }

  /// Leaves a few tables mid-meal so the floor plan looks like a live service.
  Future<void> openRunningTables({
    required User cashier,
    required User captain,
    required List<MenuItem> items,
    required List<DiningTable> tables,
  }) async {
    final now = DateTime.now();
    final picks = [('T2', 3, 38), ('T5', 4, 22), ('C1', 6, 51), ('F1', 7, 9), ('T7', 2, 64)];
    for (final (name, covers, minsAgo) in picks) {
      final t = tables.where((x) => x.name == name).firstOrNull;
      if (t == null || await pos.openOrderForTable(t.id) != null) continue;
      pos.clockOverride = now.subtract(Duration(minutes: minsAgo));
      final o = await pos.openOrder(tableId: t.id, orderType: 'dine_in', covers: covers, by: captain);
      for (var k = 0; k < 2 + _r.nextInt(4); k++) {
        await pos.addItem(o, items[_r.nextInt(items.length)], captain, qty: 1 + _r.nextInt(3));
      }
      await pos.sendKot(o, captain);
    }
    pos.clockOverride = now.subtract(const Duration(minutes: 6));
    final ta = await pos.openOrder(orderType: 'takeaway', covers: 1, by: cashier);
    await pos.addItem(ta, items.firstWhere((i) => i.name.contains('Kachori'), orElse: () => items.first), cashier, qty: 4);
    pos.clockOverride = null;
  }
}
