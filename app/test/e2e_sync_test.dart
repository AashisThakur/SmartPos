// End-to-end: real FastAPI + PostgreSQL server, real sync engine.
// Run with the server up:  MARWAR_E2E_URL=http://localhost:8000 flutter test test/e2e_sync_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:marwar_pos/core/bill_math.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/sync_service.dart';

import 'sqlite_host.dart';

void main() {
  final url = Platform.environment['MARWAR_E2E_URL'];
  useHostSqlite();

  test('enrol, bill offline-first, sync, server reports match', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final ctx = await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync());
    final pos = PosService(db, ctx);
    final sync = SyncService(db, pos);
    await sync.init();

    await sync.connect(url: url!, clientCode: 'MARWAR', enrollKey: 'demo-1234');
    expect(sync.standalone, isFalse);
    expect(pos.ctx.deviceId, isNot(ctx.deviceId));
    expect(await pos.remainingBillNumbers(), greaterThanOrEqualTo(SyncService.lowWaterMark));
    // master data pulled from the server (staff that exist only server-side)
    final names = (await pos.activeUsers()).map((u) => u.name).toSet();
    expect(names, containsAll(['Ashish', 'Meena', 'Ravi', 'Suresh']));

    final users = await pos.activeUsers();
    final cashier = users.firstWhere((u) => u.name == 'Ravi');
    final manager = users.firstWhere((u) => u.name == 'Meena');
    final items = await db.select(db.items).get();
    final made = <Bill>[];
    for (var i = 0; i < 3; i++) {
      final o = await pos.openOrder(orderType: 'takeaway', by: cashier);
      for (var k = 0; k < 3; k++) {
        await pos.addItem(o, items[(i * 5 + k * 3) % items.length], cashier, qty: 1 + k);
      }
      final r = await pos.settle(o, cashier,
          method: ['cash', 'upi', 'card'][i],
          discountKind: i == 1 ? DiscountKind.percent : DiscountKind.none,
          discountValue: i == 1 ? 1250 : 0,
          discountReason: i == 1 ? 'E2E test' : '',
          approver: i == 1 ? manager : null);
      made.add(r.bill);
    }
    await pos.voidBill(made[2], cashier, manager, 'E2E void');
    expect(sync.pending, greaterThan(0));

    expect(await sync.syncNow(throwErrors: true), isTrue);
    final left = await (db.select(db.syncOutbox)..where((o) => o.sentAt.isNull())).get();
    expect(left, isEmpty, reason: left.map((e) => '${e.entity}: ${e.lastError}').join('\n'));
    // pushing again is a no-op (idempotent)
    expect(await sync.syncNow(throwErrors: true), isTrue);

    // check from the owner's side of the server
    final login = await http.post(Uri.parse('$url/api/v1/auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'client_code': 'MARWAR', 'user_name': 'Ashish', 'pin': '1111'}));
    expect(login.statusCode, 200, reason: login.body);
    final token = jsonDecode(login.body)['token'];
    final h = {'Authorization': 'Bearer $token'};
    for (final b in made) {
      final r = await http.get(Uri.parse('$url/api/v1/reports/bills/${b.id}'), headers: h);
      expect(r.statusCode, 200, reason: r.body);
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final bill = (j['bill'] ?? j) as Map<String, dynamic>;
      expect(bill['total_paise'], b.totalPaise);
      expect(bill['bill_number'], b.billNumber);
    }
    final v = await http.get(Uri.parse('$url/api/v1/audit/verify?device_id=${pos.ctx.deviceId}'), headers: h);
    expect(v.statusCode, 200, reason: v.body);
    expect(v.body, contains('true'), reason: v.body);
    // ignore: avoid_print
    print('E2E OK: bills ${made.map((b) => b.billNumber).join(', ')}; audit: ${v.body}');
    sync.dispose();
    await db.close();
  }, skip: url == null ? 'set MARWAR_E2E_URL to run against a live server' : false);
}
