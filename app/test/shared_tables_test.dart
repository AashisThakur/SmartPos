import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:marwar_pos/core/format.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/inventory.dart';
import 'package:marwar_pos/services/kitchen.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/sync_service.dart';

import 'sqlite_host.dart';

/// Minimal in-memory stand-in for the server's sync endpoints: keeps running
/// orders (newer updated_at wins), KOTs (insert-only) and hands out bill blocks.
class FakeServer {
  final orders = <String, Map<String, dynamic>>{};
  final lines = <String, Map<String, dynamic>>{};
  final kots = <String, Map<String, dynamic>>{};
  final marks = <String, Map<String, dynamic>>{};
  final stockItems = <String, Map<String, dynamic>>{};
  final recipes = <String, Map<String, dynamic>>{};
  final moves = <String, Map<String, dynamic>>{};
  var nextBillNo = 1;
  var dropPushes = false; // acknowledge pushes without storing them
  late final String clientId;

  void _lww(Map<String, Map<String, dynamic>> m, Map<String, dynamic> p) {
    final old = m[p['id']];
    if (old == null || DateTime.parse(p['updated_at']).isAfter(DateTime.parse(old['updated_at']))) {
      m[p['id'] as String] = p;
    }
  }

  /// What the server's trigger keeps: the sum of the moves per outlet and item.
  List<Map<String, dynamic>> _levels() {
    final sum = <(String, String), int>{};
    for (final m in moves.values) {
      final k = (m['outlet_id'] as String, m['stock_item_id'] as String);
      sum[k] = (sum[k] ?? 0) + (m['qty'] as int);
    }
    return [
      for (final e in sum.entries)
        {'outlet_id': e.key.$1, 'stock_item_id': e.key.$2, 'qty': e.value, 'updated_at': isoUtc(DateTime.now().toUtc())}
    ];
  }

  late final client = MockClient((req) async {
    final path = req.url.path.replaceFirst('/api/v1', '');
    Map<String, dynamic> body() => jsonDecode(req.body) as Map<String, dynamic>;
    http.Response ok(Object o) => http.Response(jsonEncode(o), 200);
    switch (path) {
      case '/auth/device':
        return ok({'token': 't', 'client_id': clientId, 'server_time': isoUtc(DateTime.now().toUtc())});
      case '/sync/push':
        final ids = <String>[];
        for (final c in (body()['changes'] as List).cast<Map<String, dynamic>>()) {
          final p = c['payload'] as Map<String, dynamic>;
          ids.add(c['change_id'] as String);
          if (dropPushes) continue;
          if (c['entity'] == 'orders') _lww(orders, p);
          if (c['entity'] == 'order_lines') _lww(lines, p);
          if (c['entity'] == 'kots') kots.putIfAbsent(p['id'] as String, () => p);
          if (c['entity'] == 'kot_line_status') _lww(marks, p);
          if (c['entity'] == 'stock_items') stockItems[p['id'] as String] = p;
          if (c['entity'] == 'recipe_lines') recipes[p['id'] as String] = p;
          if (c['entity'] == 'stock_moves') moves.putIfAbsent(p['id'] as String, () => p);
        }
        return ok({'accepted': ids, 'rejected': [], 'server_time': isoUtc(DateTime.now().toUtc())});
      case '/sync/pull':
        return ok({
          'server_time': isoUtc(DateTime.now().toUtc()),
          'changes': {
            'orders': orders.values.toList(),
            'kots': kots.values.toList(),
            'order_lines': lines.values.toList(),
            'kot_line_status': marks.values.toList(),
            'stock_items': stockItems.values.toList(),
            'recipe_lines': recipes.values.toList(),
            'stock_moves': moves.values.toList(),
            'stock_levels': _levels(),
          },
        });
      case '/bill-blocks/reserve':
        final b = body();
        final start = nextBillNo;
        nextBillNo += b['size'] as int;
        return ok({'id': newId(), 'fy': b['fy'], 'start_no': start, 'end_no': nextBillNo - 1});
    }
    return http.Response('not found', 404);
  });
}

class Counter {
  Counter(this.db, this.pos, this.sync);
  final AppDatabase db;
  final PosService pos;
  final SyncService sync;

  static Future<Counter> connect(FakeServer server) async {
    final db = AppDatabase(NativeDatabase.memory());
    final pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    final sync = SyncService(db, pos, client: server.client);
    await sync.init();
    await sync.connect(url: 'http://server', clientCode: 'MARWAR', enrollKey: 'demo-1234');
    return Counter(db, pos, sync);
  }

  Future<User> user(String role) async => (await pos.activeUsers()).firstWhere((u) => u.role == role);
  Future<DiningTable> table(String name) =>
      (db.select(db.restaurantTables)..where((t) => t.name.equals(name))).getSingle();
  Future<MenuItem> item(String name) => (db.select(db.items)..where((i) => i.name.equals(name))).getSingle();

  Future<void> close() async {
    sync.dispose();
    await db.close();
  }
}

void main() {
  useHostSqlite();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true; // two counters on purpose

  test('a table opened on one counter is busy on the other; billing frees it on both', () async {
    final server = FakeServer();
    server.clientId = (jsonDecode(File('assets/seed.json').readAsStringSync())['client'] as Map)['id'] as String;
    final a = await Counter.connect(server);
    final b = await Counter.connect(server);
    expect(a.pos.ctx.deviceId, isNot(b.pos.ctx.deviceId));

    // Captain on counter A opens T1 and sends a KOT.
    final t1 = await a.table('T1');
    final order = await a.pos.openOrder(tableId: t1.id, orderType: 'dine_in', by: await a.user('captain'));
    await a.pos.addItem(order, await a.item('Mineral Water'), await a.user('captain'), qty: 2);
    await a.pos.sendKot(order, await a.user('captain'));
    await a.sync.syncNow(throwErrors: true);

    // Counter B sees T1 busy, with the same line and KOT.
    await b.sync.syncNow(throwErrors: true);
    final onB = await b.pos.openOrderForTable(t1.id);
    expect(onB?.id, order.id);
    final bLines = await b.pos.activeLines(order.id);
    expect(bLines.map((l) => (l.itemName, l.qty)), [('Mineral Water', 2)]);
    expect(bLines.single.kotId, isNotNull);
    expect(await b.db.select(b.db.kots).get(), hasLength(1));
    // B cannot open a second order on the busy table.
    expect(b.pos.openOrder(tableId: t1.id, orderType: 'dine_in', by: await b.user('captain')),
        throwsA(isA<PosException>()));

    // Cashier on B adds an item and bills the table.
    final cashier = await b.user('cashier');
    await b.pos.addItem(onB!, await b.item('Mineral Water'), cashier);
    await b.pos.settle(onB, cashier, method: 'cash');
    await b.sync.syncNow(throwErrors: true);

    // Counter A sees the table free again; its order is billed with B's extra item.
    await a.sync.syncNow(throwErrors: true);
    expect(await a.pos.openOrderForTable(t1.id), isNull);
    expect((await a.pos.orderById(order.id)).status, 'billed');
    final aLines = await (a.db.select(a.db.orderLines)..where((l) => l.orderId.equals(order.id))).get();
    expect(aLines.map((l) => l.qty).fold<int>(0, (s, q) => s + q), 3);

    await a.close();
    await b.close();
  });

  test("a counter's own unsent edit is not overwritten by an older pulled copy", () async {
    final server = FakeServer();
    server.clientId = (jsonDecode(File('assets/seed.json').readAsStringSync())['client'] as Map)['id'] as String;
    final a = await Counter.connect(server);
    final captain = await a.user('captain');
    final order = await a.pos.openOrder(tableId: (await a.table('T2')).id, orderType: 'dine_in', by: captain);
    await a.sync.syncNow(throwErrors: true); // server now has covers = 2
    await a.pos.setCovers(order.id, 6); // local edit, newer than the server copy
    // The push is lost on the way, so the pull returns the older server copy: it must not win.
    server.dropPushes = true;
    await a.sync.syncNow(throwErrors: true);
    expect(server.orders[order.id]!['covers'], 2);
    expect((await a.pos.orderById(order.id)).covers, 6);
    await a.close();
  });

  test('the kitchen display marks food ready and the counter that sent the KOT sees it', () async {
    final server = FakeServer();
    server.clientId = (jsonDecode(File('assets/seed.json').readAsStringSync())['client'] as Map)['id'] as String;
    final counter = await Counter.connect(server);
    final kitchen = await Counter.connect(server);
    final captain = await counter.user('captain');
    final order = await counter.pos.openOrder(tableId: (await counter.table('T3')).id, orderType: 'dine_in', by: captain);
    await counter.pos.addItem(order, await counter.item('Dal Baati Churma'), captain, qty: 2, note: 'kam teekha');
    await counter.pos.addItem(order, await counter.item('Masala Chaas'), captain);
    await counter.pos.sendKot(order, captain);
    await counter.sync.syncNow(throwErrors: true);

    // the ticket reaches the kitchen with its table and note
    await kitchen.sync.syncNow(throwErrors: true);
    final onKds = KitchenService(kitchen.db, kitchen.pos);
    final ticket = (await onKds.load()).single;
    expect((ticket.tableName, ticket.byName, ticket.lines.length), ('T3', captain.name, 2));
    expect(ticket.lines.first.line.note, 'kam teekha');

    // the kitchen finishes it; the counter hears about it on its next sync
    await kitchen.pos.markKitchen(ticket.lines.map((l) => l.line), 'done');
    await kitchen.sync.syncNow(throwErrors: true);
    expect(server.marks, hasLength(2));
    final onCounter = KitchenService(counter.db, counter.pos);
    expect(await onCounter.watchReady().first, isEmpty);
    await counter.sync.syncNow(throwErrors: true);
    final ready = await onCounter.watchReady().first;
    expect(ready.keys, [order.id]);

    // the waiter serves it; the kitchen sees that too
    await counter.pos.markKitchen(ready[order.id]!.single.active.map((l) => l.line), 'served');
    await counter.sync.syncNow(throwErrors: true);
    await kitchen.sync.syncNow(throwErrors: true);
    expect((await onKds.load()).single.served, isTrue);

    await counter.close();
    await kitchen.close();
  });

  test('stock bought on one counter and sold on another adds up on both', () async {
    final server = FakeServer();
    server.clientId = (jsonDecode(File('assets/seed.json').readAsStringSync())['client'] as Map)['id'] as String;
    final a = await Counter.connect(server);
    final b = await Counter.connect(server);
    final manager = await a.user('manager');
    final atta = await a.pos.inventory.saveStockItem(name: 'Atta', unit: 'g', lowLevel: 2000);
    await a.pos.inventory.setDishTracking(await a.item('Dal Baati Churma'), Tracking.recipe, recipe: {atta.id: 150});
    await a.pos.inventory.purchase(atta, 10000, manager, costPaise: 40000);
    expect((await a.pos.inventory.levels())[atta.id], 10000); // before any sync
    await a.sync.syncNow(throwErrors: true);
    expect((await a.pos.inventory.levels())[atta.id], 10000); // now counted by the server, not twice

    // counter B gets the item, the recipe and the level, then sells 4 plates
    await b.sync.syncNow(throwErrors: true);
    expect((await b.pos.inventory.levels())[atta.id], 10000);
    final cashier = await b.user('cashier');
    final o = await b.pos.openOrder(orderType: 'takeaway', by: cashier);
    await b.pos.addItem(o, await b.item('Dal Baati Churma'), cashier, qty: 4);
    await b.pos.settle(o, cashier, method: 'cash');
    expect((await b.pos.inventory.levels())[atta.id], 10000 - 600);
    await b.sync.syncNow(throwErrors: true);
    expect((await b.pos.inventory.levels())[atta.id], 10000 - 600);

    await a.sync.syncNow(throwErrors: true);
    expect((await a.pos.inventory.levels())[atta.id], 10000 - 600);
    expect((await a.pos.inventory.history(atta.id)).map((m) => m.kind), ['sale', 'purchase']);

    await a.close();
    await b.close();
  });
}
