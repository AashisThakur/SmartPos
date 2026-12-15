import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../core/format.dart';
import '../data/db.dart';
import 'pos_service.dart';

/// Loads the demo client on first launch so the app works with no server.
/// Returns the device context stored in settings.
Future<DeviceContext> bootstrap(AppDatabase db, {String? seedJson}) async {
  final existing = await db.getSetting('device_id');
  if (existing == null) {
    final raw = seedJson ?? await rootBundle.loadString('assets/seed.json');
    await importSeed(db, jsonDecode(raw) as Map<String, dynamic>);
  }
  return DeviceContext(
    clientId: (await db.getSetting('client_id'))!,
    outletId: (await db.getSetting('outlet_id'))!,
    deviceId: (await db.getSetting('device_id'))!,
  );
}

Future<void> importSeed(AppDatabase db, Map<String, dynamic> seed) async {
  final now = DateTime.now().toUtc();
  final c = seed['client'] as Map<String, dynamic>;
  final o = seed['outlet'] as Map<String, dynamic>;
  final d = (seed['devices'] as List).first as Map<String, dynamic>;
  await db.transaction(() async {
    await db.into(db.clients).insertOnConflictUpdate(
        Client(id: c['id'], name: c['name'], code: c['code']));
    await db.into(db.outlets).insertOnConflictUpdate(Outlet(
          id: o['id'],
          clientId: o['client_id'],
          name: o['name'],
          address: o['address'] ?? '',
          gstin: o['gstin'] ?? '',
          fssai: o['fssai'] ?? '',
          phone: o['phone'] ?? '',
          billPrefix: o['bill_prefix'] ?? 'INV',
          gstRateBp: o['gst_rate_bp'] ?? 500,
          updatedAt: now,
        ));
    for (final u in (seed['users'] as List).cast<Map<String, dynamic>>()) {
      await db.into(db.users).insertOnConflictUpdate(User(
            id: u['id'],
            clientId: u['client_id'],
            outletId: u['outlet_id'],
            name: u['name'],
            role: u['role'],
            pinHash: hashPin(u['id'], u['pin'] as String),
            active: true,
            updatedAt: now,
          ));
    }
    await db.into(db.devices).insertOnConflictUpdate(Device(
          id: d['id'],
          clientId: d['client_id'],
          outletId: d['outlet_id'],
          name: d['name'],
          platform: d['platform'] ?? 'android',
        ));
    for (final t in (seed['restaurant_tables'] as List).cast<Map<String, dynamic>>()) {
      await db.into(db.restaurantTables).insertOnConflictUpdate(DiningTable(
            id: t['id'],
            clientId: t['client_id'],
            outletId: t['outlet_id'],
            name: t['name'],
            area: t['area'] ?? '',
            seats: t['seats'] ?? 4,
            sortOrder: t['sort_order'] ?? 0,
            active: true,
            updatedAt: now,
          ));
    }
    for (final k in (seed['categories'] as List).cast<Map<String, dynamic>>()) {
      await db.into(db.categories).insertOnConflictUpdate(Category(
            id: k['id'],
            clientId: k['client_id'],
            name: k['name'],
            nameHi: k['name_hi'] ?? '',
            color: k['color'] ?? '#7A1F2B',
            sortOrder: k['sort_order'] ?? 0,
            active: true,
            updatedAt: now,
          ));
    }
    for (final i in (seed['items'] as List).cast<Map<String, dynamic>>()) {
      await db.into(db.items).insertOnConflictUpdate(MenuItem(
            id: i['id'],
            clientId: i['client_id'],
            categoryId: i['category_id'],
            name: i['name'],
            nameHi: i['name_hi'] ?? '',
            pricePaise: i['price_paise'],
            taxRateBp: i['tax_rate_bp'] ?? 500,
            isVeg: i['is_veg'] ?? true,
            active: i['active'] ?? true,
            sortOrder: i['sort_order'] ?? 0,
            updatedAt: now,
          ));
    }
    await db.setSetting('client_id', c['id']);
    await db.setSetting('outlet_id', o['id']);
    await db.setSetting('device_id', d['id']);
    await db.setSetting('standalone', '1');
    await db.setSetting('locale', 'en');
    await db.setSetting('paper_width', '32');
  });
}

/// Removes all transactional data (orders, bills, audit, outbox) from this
/// device. Used only when a standalone demo device is enrolled with a server.
Future<void> resetTransactions(AppDatabase db) async {
  await db.transaction(() async {
    await db.setSetting('allow_reset', '1');
    for (final t in [
      'payments', 'voids', 'bill_lines', 'bills', 'kot_line_status', 'kots', 'order_lines', 'orders',
      'audit_log', 'bill_number_blocks', 'item_price_history', 'stock_moves', 'stock_levels', 'sync_outbox',
    ]) {
      await db.customStatement('DELETE FROM $t');
    }
    await db.customStatement("DELETE FROM settings WHERE key IN ('allow_reset','audit_head')");
  });
  db.notifyUpdates({
    for (final TableInfo t in [db.bills, db.orders, db.orderLines, db.auditLog, db.syncOutbox, db.voids])
      TableUpdate.onTable(t)
  });
}
