import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/pos_service.dart';

import 'sqlite_host.dart';

late AppDatabase db;
late PosService pos;
late User owner, manager, cashier;

Matcher posError(String code) => throwsA(isA<PosException>().having((e) => e.code, 'code', code));

void main() {
  useHostSqlite();
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    final users = await pos.activeUsers();
    owner = users.firstWhere((u) => u.role == 'owner'); // Ashish, PIN 1111
    manager = users.firstWhere((u) => u.role == 'manager'); // Meena, PIN 2222
    cashier = users.firstWhere((u) => u.role == 'cashier'); // Ravi, PIN 3333
  });
  tearDown(() => db.close());

  test('owner adds a cashier who can sign in; change is synced and audited without the PIN', () async {
    final u = await pos.addStaff(name: '  Pooja ', role: 'cashier', pin: '5555', by: owner);
    expect(u.name, 'Pooja');
    expect((await pos.activeUsers()).map((x) => x.name), contains('Pooja'));
    expect((await pos.verifyPin('5555', userId: u.id))?.id, u.id);

    final outbox = await (db.select(db.syncOutbox)..where((o) => o.entity.equals('users'))).get();
    expect(outbox.single.entityId, u.id);
    final sent = jsonDecode(outbox.single.payloadJson) as Map<String, dynamic>;
    expect(sent['pin_hash'], hasLength(64)); // the server checks PINs on the web dashboard
    expect(sent['outlet_id'], pos.ctx.outletId);

    final a = await (db.select(db.auditLog)..where((x) => x.action.equals('user_added'))).getSingle();
    expect(a.entityId, u.id);
    expect(a.afterJson, isNot(contains('5555')));
    expect(a.afterJson, isNot(contains(u.pinHash)));
  });

  test('names and PINs are validated', () async {
    await expectLater(pos.addStaff(name: ' ', role: 'cashier', pin: '5555', by: owner), posError('staff_name_required'));
    await expectLater(pos.addStaff(name: 'A' * 41, role: 'cashier', pin: '5555', by: owner), posError('staff_name_required'));
    await expectLater(pos.addStaff(name: 'Pooja', role: 'cashier', pin: '55', by: owner), posError('pin_4_digits'));
    await expectLater(pos.addStaff(name: 'Pooja', role: 'cashier', pin: '55a5', by: owner), posError('pin_4_digits'));
    await expectLater(pos.addStaff(name: 'ravi', role: 'captain', pin: '5555', by: owner), posError('staff_name_taken'));
    await expectLater(pos.addStaff(name: 'Pooja', role: 'chef', pin: '5555', by: owner), posError('permission_denied'));
  });

  test('approvers need distinct PINs; cashiers and captains may share one', () async {
    // a cashier may reuse a PIN (they pick their name first)
    await pos.addStaff(name: 'Imran', role: 'captain', pin: '3333', by: owner);
    // a manager may not reuse the owner's PIN: approvals are by PIN alone
    await expectLater(pos.addStaff(name: 'Kavita', role: 'manager', pin: '1111', by: owner), posError('approver_pin_taken'));
    final k = await pos.addStaff(name: 'Kavita', role: 'manager', pin: '8888', by: owner);
    expect((await pos.verifyPin('8888', minRole: 'manager'))?.id, k.id);
    await expectLater(pos.updateStaff(k, owner, pin: '2222'), posError('approver_pin_taken'));
  });

  test('promoting to manager needs a new PIN', () async {
    await expectLater(pos.updateStaff(cashier, owner, role: 'manager'), posError('new_pin_needed'));
    final u = await pos.updateStaff(cashier, owner, role: 'manager', pin: '9090');
    expect(u.role, 'manager');
    expect((await pos.verifyPin('9090', minRole: 'manager'))?.id, cashier.id);
    expect(await pos.verifyPin('3333', userId: cashier.id), isNull);
  });

  test('managers manage cashiers and captains only', () async {
    final c = await pos.addStaff(name: 'Imran', role: 'captain', pin: '6666', by: manager);
    await pos.updateStaff(c, manager, role: 'cashier');
    await expectLater(pos.addStaff(name: 'Vikas', role: 'manager', pin: '7777', by: manager), posError('permission_denied'));
    await expectLater(pos.updateStaff(cashier, manager, role: 'manager', pin: '7777'), posError('permission_denied'));
    await expectLater(pos.updateStaff(owner, manager, active: false), posError('permission_denied'));
    await expectLater(pos.addStaff(name: 'Vikas', role: 'captain', pin: '7777', by: cashier), posError('permission_denied'));
  });

  test('nobody can switch themselves off or change their own role', () async {
    await expectLater(pos.updateStaff(owner, owner, active: false), posError('cannot_change_self'));
    await expectLater(pos.updateStaff(owner, owner, role: 'manager'), posError('cannot_change_self'));
    final me = await pos.updateStaff(owner, owner, name: 'Ashish Ji', pin: '1212');
    expect(me.name, 'Ashish Ji');
    expect((await pos.verifyPin('1212', userId: owner.id))?.id, owner.id);
  });

  test('switched-off staff cannot sign in; switching a manager back on needs a new PIN', () async {
    await pos.updateStaff(cashier, owner, active: false);
    expect((await pos.activeUsers()).map((u) => u.id), isNot(contains(cashier.id)));
    expect(await pos.verifyPin('3333', userId: cashier.id), isNull);
    // their name is free again while they are switched off
    await pos.addStaff(name: 'Ravi', role: 'captain', pin: '4545', by: owner);
    await expectLater(pos.updateStaff(cashier, owner, active: true), posError('staff_name_taken'));

    await pos.updateStaff(manager, owner, active: false);
    await expectLater(pos.updateStaff(manager, owner, active: true), posError('new_pin_needed'));
    await pos.updateStaff(manager, owner, active: true, pin: '2323');
    expect((await pos.verifyPin('2323', minRole: 'manager'))?.id, manager.id);

    final audits = await (db.select(db.auditLog)..where((x) => x.action.equals('user_updated'))).get();
    expect(audits, hasLength(3));
    expect(audits.last.afterJson, contains('"pin_changed":true'));
  });

  test('saving without changes writes nothing', () async {
    final before = (await db.select(db.syncOutbox).get()).length;
    await pos.updateStaff(cashier, owner, name: 'Ravi', role: 'cashier');
    expect((await db.select(db.syncOutbox).get()).length, before);
  });
}
