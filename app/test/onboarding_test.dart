import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:marwar_pos/core/format.dart';
import 'package:marwar_pos/core/gstin.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/demo_data.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/sync_service.dart';

import 'sqlite_host.dart';

/// A restaurant created on the server's admin page: one outlet, one owner,
/// no menu or tables yet.
class NewRestaurantServer {
  final clientId = newId(), outletId = newId(), ownerId = newId();
  var key = 'abcd-efgh-jkmn';
  var withStaff = true;
  final enrolled = <String>[];
  final pushed = <String>[];

  late final client = MockClient((req) async {
    final path = req.url.path.replaceFirst('/api/v1', '');
    final now = isoUtc(DateTime.now().toUtc());
    http.Response ok(Object o) => http.Response(jsonEncode(o), 200);
    Map<String, dynamic> body() => jsonDecode(req.body) as Map<String, dynamic>;
    switch (path) {
      case '/auth/device':
        final b = body();
        if (b['client_code'] != 'ANNAPURNA' || b['enroll_key'] != key) return http.Response('{}', 401);
        enrolled.add(b['device_id'] as String);
        return ok({
          'token': 't',
          'client_id': clientId,
          'outlet_id': outletId,
          'client': {'id': clientId, 'name': 'Shree Annapurna', 'code': 'ANNAPURNA'},
          'server_time': now,
        });
      case '/sync/pull':
        return ok({
          'server_time': now,
          'changes': {
            'outlets': [
              // optional texts come back NULL from the server
              {'id': outletId, 'client_id': clientId, 'name': 'Annapurna, MI Road', 'address': null, 'gstin': '',
               'fssai': null, 'phone': null, 'bill_prefix': 'ANP', 'gst_rate_bp': 500, 'updated_at': now},
            ],
            'users': [
              if (withStaff)
                {'id': ownerId, 'client_id': clientId, 'outlet_id': outletId, 'name': 'Ramesh', 'role': 'owner',
                 'pin_hash': hashPin(ownerId, '4321'), 'active': true, 'updated_at': now},
            ],
            'restaurant_tables': [], 'categories': [], 'items': [],
          },
        });
      case '/sync/push':
        final ids = [for (final c in (body()['changes'] as List)) (c as Map)['change_id'] as String];
        pushed.addAll([for (final c in (body()['changes'] as List)) (c as Map)['entity'] as String]);
        return ok({'accepted': ids, 'rejected': [], 'server_time': now});
      case '/bill-blocks/reserve':
        final b = body();
        return ok({'id': newId(), 'fy': b['fy'], 'start_no': 1, 'end_no': b['size']});
    }
    return http.Response('not found', 404);
  });
}

late AppDatabase db;
late PosService pos;
late SyncService sync;
late NewRestaurantServer server;

Future<int> count(TableInfo t) async => (await db.select(t).get()).length;

void main() {
  useHostSqlite();
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    server = NewRestaurantServer();
    sync = SyncService(db, pos, client: server.client);
    await sync.init();
  });
  tearDown(() async {
    sync.dispose();
    await db.close();
  });

  Future<bool> connect([String key = 'abcd-efgh-jkmn']) =>
      sync.connect(url: 'http://server', clientCode: 'annapurna', enrollKey: key);

  test('a demo counter joins a new restaurant: its own owner, outlet and an empty menu', () async {
    final demoDevice = pos.ctx.deviceId;
    expect(await count(db.items), greaterThan(0));
    expect(await connect(), isTrue);

    expect(pos.ctx.clientId, server.clientId);
    expect(pos.ctx.outletId, server.outletId);
    expect(pos.ctx.deviceId, isNot(demoDevice));
    expect(server.enrolled.last, pos.ctx.deviceId);
    expect((await pos.activeUsers()).map((u) => u.name), ['Ramesh']);
    expect((await pos.verifyPin('4321', minRole: 'owner'))?.name, 'Ramesh');
    expect(await pos.brandName(), 'Shree Annapurna');
    final o = await pos.outlet();
    expect((o.name, o.billPrefix, o.fssai, o.address), ('Annapurna, MI Road', 'ANP', '', ''));
    expect(await count(db.items), 0);
    expect(await count(db.categories), 0);
    expect(await count(db.restaurantTables), 0);
    expect(await count(db.outlets), 1);
    expect(await count(db.bills), 0);
    expect(await pos.remainingBillNumbers(), greaterThan(0));

    // fake demo sales can never be generated into a real restaurant
    await expectLater(DemoDataGenerator(pos).generate(days: 1),
        throwsA(isA<PosException>().having((e) => e.code, 'code', 'demo_needs_standalone')));

    // after a restart the device still belongs to the new restaurant
    final again = await bootstrap(db);
    expect((again.clientId, again.outletId, again.deviceId), (server.clientId, server.outletId, pos.ctx.deviceId));

    // the owner sets up the restaurant; changes go to the server
    final owner = (await pos.activeUsers()).single;
    final cat = await pos.saveCategory(name: 'Thali', by: owner);
    await pos.saveMenuItem(name: 'Special Thali', categoryId: cat.id, pricePaise: 25000, by: owner);
    await pos.saveTable(name: 'T1', area: 'Hall', by: owner);
    await sync.syncNow(throwErrors: true);
    expect(server.pushed, containsAll(['categories', 'items', 'restaurant_tables']));
  });

  test('a wrong key or a restaurant without staff leaves the demo counter as it was', () async {
    final before = (pos.ctx.clientId, pos.ctx.deviceId, await count(db.users));
    await expectLater(connect('wrong-key'), throwsA(isA<SyncException>()));
    server.withStaff = false;
    await expectLater(connect(), throwsA(isA<SyncException>()));
    expect((pos.ctx.clientId, pos.ctx.deviceId, await count(db.users)), before);
    expect(sync.standalone, isTrue);
    expect(await db.getSetting('client_id'), before.$1);
  });

  test('a new counter key for the same restaurant keeps the device and its unsent bills', () async {
    await connect();
    final owner = (await pos.activeUsers()).single;
    final o = await pos.openOrder(orderType: 'takeaway', by: owner);
    final cat = await pos.saveCategory(name: 'Thali', by: owner);
    final dish = await pos.saveMenuItem(name: 'Thali', categoryId: cat.id, pricePaise: 20000, by: owner);
    await pos.addItem(o, dish, owner);
    await pos.settle(o, owner, method: 'cash');
    final device = pos.ctx.deviceId;

    server.key = 'pqrs-tuvw-xyz2';
    // a typo in the new key changes nothing
    await expectLater(connect('pqrs-tuvw-xyz3'), throwsA(isA<SyncException>()));
    expect(await db.getSetting('enroll_key'), 'abcd-efgh-jkmn');
    expect(sync.serverUrl, 'http://server');
    expect(await connect('pqrs-tuvw-xyz2'), isFalse);
    expect(pos.ctx.deviceId, device);
    expect(await count(db.bills), 1);
    expect(await db.getSetting('enroll_key'), 'pqrs-tuvw-xyz2');
  });

  test('restaurant details: owner only, GSTIN check character, audited', () async {
    final users = await pos.activeUsers();
    final owner = users.firstWhere((u) => u.role == 'owner'), manager = users.firstWhere((u) => u.role == 'manager');
    final o = await pos.outlet();
    Future<Outlet> save(User by, {String? gstin, String? fssai, String? prefix, String? name}) => pos.updateOutlet(by,
        name: name ?? o.name,
        address: o.address,
        phone: o.phone,
        gstin: gstin ?? o.gstin,
        fssai: fssai ?? o.fssai,
        billPrefix: prefix ?? o.billPrefix);

    await expectLater(save(manager, name: 'X'), throwsA(isA<PosException>()));
    await expectLater(save(owner, gstin: '27AAPFU0939F1ZW'), throwsA(isA<PosException>().having((e) => e.code, 'code', 'gstin_invalid')));
    await expectLater(save(owner, fssai: '123'), throwsA(isA<PosException>().having((e) => e.code, 'code', 'fssai_invalid')));
    await expectLater(save(owner, prefix: 'MR/1'), throwsA(isA<PosException>().having((e) => e.code, 'code', 'bill_prefix_invalid')));
    // the demo GSTIN fails the check, but editing other fields still works
    expect(gstinValid(o.gstin), isFalse);
    final u = await save(owner, fssai: '12345678901234', gstin: ' 27aapfu0939f1zv ');
    expect((u.gstin, u.fssai), ('27AAPFU0939F1ZV', '12345678901234'));
    final a = await (db.select(db.auditLog)..where((x) => x.action.equals('outlet_updated'))).getSingle();
    expect(jsonDecode(a.afterJson!), {'gstin': '27AAPFU0939F1ZV', 'fssai': '12345678901234'});
    final sent = await (db.select(db.syncOutbox)..where((x) => x.entity.equals('outlets'))).getSingle();
    expect(jsonDecode(sent.payloadJson)['fssai'], '12345678901234');
  });

  test('a device on schema 1 gains the FSSAI column on upgrade', () async {
    final dir = await Directory.systemTemp.createTemp('marwar_mig');
    final file = File('${dir.path}/pos.sqlite');
    var d = AppDatabase(NativeDatabase(file));
    await bootstrap(d, seedJson: File('assets/seed.json').readAsStringSync());
    await d.customStatement('ALTER TABLE outlets DROP COLUMN fssai');
    await d.customStatement('PRAGMA user_version = 1');
    await d.close();
    d = AppDatabase(NativeDatabase(file));
    final o = await d.select(d.outlets).getSingle();
    expect(o.fssai, '');
    await d.close();
    await dir.delete(recursive: true);
  });
}
