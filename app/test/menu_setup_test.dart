import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/core/menu_import.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/l10n/strings.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/pos_service.dart';

import 'sqlite_host.dart';

late AppDatabase db;
late PosService pos;
late User owner, manager, cashier;

Matcher posError(String code) => throwsA(isA<PosException>().having((e) => e.code, 'code', code));

Future<MenuItem> item(String name) => (db.select(db.items)..where((i) => i.name.equals(name))).getSingle();
Future<Category> category(String name) => (db.select(db.categories)..where((c) => c.name.equals(name))).getSingle();
Future<List<OutboxEntry>> outbox(String entity) =>
    (db.select(db.syncOutbox)..where((o) => o.entity.equals(entity))).get();
Future<List<AuditEntry>> audits(String action) =>
    (db.select(db.auditLog)..where((a) => a.action.equals(action))).get();

void main() {
  useHostSqlite();
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    pos = PosService(db, await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync()));
    final users = await pos.activeUsers();
    owner = users.firstWhere((u) => u.role == 'owner');
    manager = users.firstWhere((u) => u.role == 'manager');
    cashier = users.firstWhere((u) => u.role == 'cashier');
  });
  tearDown(() => db.close());

  group('parseMenuSheet', () {
    test('reads rows pasted from Excel, with a heading and an optional Hindi column', () {
      final sheet = parseMenuSheet('Category\tDish\tHindi\tPrice\tVeg\n'
          'Starters\tMirchi Vada\tमिर्ची वड़ा\t60\tveg\n'
          'Mains\tLaal Maas\t\t₹1,250.50\tNon-Veg\n'
          'Mains\tKer Sangri\t\t180\n'
          '\n');
      expect(sheet.errors, isEmpty);
      expect(sheet.rows.map((r) => (r.category, r.name, r.nameHi, r.pricePaise, r.isVeg)), [
        ('Starters', 'Mirchi Vada', 'मिर्ची वड़ा', 6000, true),
        ('Mains', 'Laal Maas', '', 125050, false),
        ('Mains', 'Ker Sangri', '', 18000, true),
      ]);
    });

    test('reads CSV with quotes and no Hindi column', () {
      final sheet = parseMenuSheet('Thali,"Dal, Baati, Churma",320,veg\r\nDrinks,"Masala ""Special"" Chaas",50,Y');
      expect(sheet.errors, isEmpty);
      expect(sheet.rows.map((r) => (r.name, r.pricePaise)), [('Dal, Baati, Churma', 32000), ('Masala "Special" Chaas', 5000)]);
    });

    test('reports bad lines with their line number and keeps the good ones', () {
      final sheet = parseMenuSheet('Starters\tMirchi Vada\t60\n'
          'Starters\tKachori\tforty\n'
          'Starters\tmirchi vada\t70\n'
          'Starters\tPyaaz Kachori\t40\tchicken\n'
          '\tNo Category\t40\n'
          'Sweets\tGold Ghewar\t200000\n');
      expect(sheet.rows.map((r) => r.name), ['Mirchi Vada']);
      expect(sheet.errors, [
        (2, 'import_no_price'),
        (3, 'import_duplicate'),
        (4, 'import_bad_veg'),
        (5, 'import_bad_category'),
        (6, 'price_invalid'),
      ]);
    });
  });

  test('a manager adds a dish: synced, audited, at the outlet GST rate', () async {
    final starters = await category('Starters');
    final d = await pos.saveMenuItem(
        name: ' Paneer Pakoda ', nameHi: 'पनीर पकोड़ा', categoryId: starters.id, pricePaise: 6000, by: manager);
    expect(d.name, 'Paneer Pakoda');
    expect(d.taxRateBp, (await pos.outlet()).gstRateBp);
    expect((await pos.watchItems().first).map((i) => i.id), contains(d.id));
    final sent = jsonDecode((await outbox('items')).single.payloadJson) as Map<String, dynamic>;
    expect(sent['category_id'], starters.id);
    expect(sent['price_paise'], 6000);
    expect((await audits('item_added')).single.entityId, d.id);
  });

  test('dish rules: permission, name, price, category', () async {
    final cat = (await category('Starters')).id;
    await expectLater(pos.saveMenuItem(name: 'X', categoryId: cat, pricePaise: 100, by: cashier), posError('permission_denied'));
    await expectLater(pos.saveMenuItem(name: '  ', categoryId: cat, pricePaise: 100, by: owner), posError('dish_name_required'));
    await expectLater(pos.saveMenuItem(name: 'ghewar', categoryId: cat, pricePaise: 100, by: owner), posError('dish_name_taken'));
    await expectLater(pos.saveMenuItem(name: 'X', categoryId: cat, pricePaise: maxPricePaise + 1, by: owner), posError('price_invalid'));
    await expectLater(pos.saveMenuItem(name: 'X', categoryId: 'nope', pricePaise: 100, by: owner), posError('category_missing'));
  });

  test('editing a dish records only what changed; a price change keeps history', () async {
    final g = await item('Ghewar');
    final sweets = await category('Sweets');
    await pos.saveMenuItem(item: g, name: 'Malai Ghewar', nameHi: g.nameHi, categoryId: sweets.id, pricePaise: 18000, by: owner);
    final a = (await audits('item_updated')).single;
    expect(jsonDecode(a.beforeJson!), {'name': 'Ghewar', 'price_paise': g.pricePaise});
    expect(jsonDecode(a.afterJson!), {'name': 'Malai Ghewar', 'price_paise': 18000});
    final ph = await db.select(db.itemPriceHistory).getSingle();
    expect((ph.oldPricePaise, ph.newPricePaise), (g.pricePaise, 18000));

    // saving again without changes writes nothing
    final n = (await db.select(db.syncOutbox).get()).length;
    await pos.saveMenuItem(item: await item('Malai Ghewar'), name: 'Malai Ghewar', nameHi: g.nameHi, categoryId: sweets.id, pricePaise: 18000, by: owner);
    expect((await db.select(db.syncOutbox).get()).length, n);
  });

  test('categories: add with a colour, names unique, switching off hides them from ordering', () async {
    final c = await pos.saveCategory(name: 'Chaat', nameHi: 'चाट', by: manager);
    expect(PosService.categoryColors, contains(c.color));
    expect((await outbox('categories')).single.entityId, c.id);
    await expectLater(pos.saveCategory(name: 'chaat', by: owner), posError('category_name_taken'));
    await expectLater(pos.saveCategory(name: '', by: owner), posError('category_name_required'));

    final sweets = await category('Sweets');
    await pos.saveCategory(category: sweets, name: sweets.name, nameHi: sweets.nameHi, active: false, by: owner);
    expect((await pos.watchCategories().first).map((x) => x.id), isNot(contains(sweets.id)));
    expect((await pos.watchCategories(activeOnly: false).first).map((x) => x.id), contains(sweets.id));
    expect(jsonDecode((await audits('category_updated')).single.afterJson!), {'active': false});
  });

  test('tables: add, unique names, and a busy table cannot be switched off', () async {
    final t = await pos.saveTable(name: 'R1', area: 'Rooftop', seats: 6, by: manager);
    expect((await pos.watchTables().first).map((x) => x.name), contains('R1'));
    expect((await outbox('restaurant_tables')).single.entityId, t.id);
    await expectLater(pos.saveTable(name: 'r1', by: owner), posError('table_name_taken'));
    await expectLater(pos.saveTable(name: 'R2', seats: 0, by: owner), posError('seats_invalid'));
    await expectLater(pos.saveTable(name: 'R2', by: cashier), posError('permission_denied'));

    await pos.openOrder(tableId: t.id, orderType: 'dine_in', by: cashier);
    await expectLater(pos.saveTable(table: t, name: 'R1', area: 'Rooftop', seats: 6, active: false, by: owner), posError('table_busy'));

    final free = await pos.saveTable(name: 'R3', area: 'Rooftop', by: owner);
    await pos.saveTable(table: free, name: 'R3', area: 'Rooftop', active: false, by: owner);
    expect((await pos.watchTables().first).map((x) => x.name), isNot(contains('R3')));
    // the name is free again while the old table is switched off
    await pos.saveTable(name: 'R3', area: 'Rooftop', by: owner);
  });

  test('menu import: check first, then add and update in one go', () async {
    final ghewar = await item('Ghewar');
    final sheet = parseMenuSheet('Category\tDish\tHindi\tPrice\tVeg\n'
        'Chaat\tPapdi Chaat\tपापड़ी चाट\t90\tveg\n'
        'Chaat\tDahi Bhalla\t\t110\n'
        'sweets\tGhewar\t\t175\tveg\n');
    expect(sheet.errors, isEmpty);
    final outboxBefore = (await db.select(db.syncOutbox).get()).length;

    final plan = await pos.importMenu(sheet.rows, owner, dryRun: true);
    expect((plan.categoriesAdded, plan.dishesAdded, plan.dishesUpdated, plan.pricesChanged), (1, 2, 1, 1));
    expect((await db.select(db.syncOutbox).get()).length, outboxBefore, reason: 'a check writes nothing');
    expect(await audits('menu_imported'), isEmpty);

    final r = await pos.importMenu(sheet.rows, owner);
    expect((r.categoriesAdded, r.dishesAdded, r.dishesUpdated), (1, 2, 1));
    final chaat = await category('Chaat');
    expect((await item('Papdi Chaat')).categoryId, chaat.id);
    expect((await item('Papdi Chaat')).nameHi, 'पापड़ी चाट');
    final g = await item('Ghewar');
    expect(g.pricePaise, 17500);
    expect(g.nameHi, ghewar.nameHi, reason: 'a blank Hindi cell keeps the Hindi name');
    expect(g.categoryId, ghewar.categoryId, reason: '"sweets" matches Sweets');
    expect((await db.select(db.itemPriceHistory).getSingle()).newPricePaise, 17500);
    expect(await outbox('items'), hasLength(3));
    expect((await audits('menu_imported')).single.afterJson, contains('"dishes_added":2'));

    // importing the same sheet again changes nothing
    final again = await pos.importMenu(sheet.rows, owner);
    expect(again.anyChange, isFalse);
    expect(again.dishesUnchanged, 3);
    expect(await audits('menu_imported'), hasLength(1));
  });

  test('every new string has a Hindi translation', () {
    final en = S.all['en']!.keys.toSet(), hi = S.all['hi']!.keys.toSet();
    expect(en.difference(hi), isEmpty);
    expect(hi.difference(en), isEmpty);
  });
}
