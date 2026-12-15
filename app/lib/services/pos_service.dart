import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/bill_math.dart';
import '../core/format.dart';
import '../core/gstin.dart';
import '../core/menu_import.dart';
import '../data/db.dart';
import 'inventory.dart';

/// Serialises rows for the sync API: ISO-8601 UTC timestamps, plain bools/ints.
class SyncSerializer extends ValueSerializer {
  const SyncSerializer();

  @override
  T fromJson<T>(dynamic json) {
    if (json == null) return null as T;
    final probe = <T>[];
    if (probe is List<DateTime?>) return DateTime.parse(json as String).toUtc() as T;
    if (probe is List<bool?>) return (json is bool ? json : json == 1 || json == '1') as T;
    if (probe is List<int?>) return (json as num).toInt() as T;
    if (probe is List<double?>) return (json as num).toDouble() as T;
    return json as T;
  }

  @override
  dynamic toJson<T>(T value) {
    if (value is DateTime) return isoUtc(value);
    return value;
  }
}

const syncSerializer = SyncSerializer();

class DeviceContext {
  const DeviceContext({
    required this.clientId,
    required this.outletId,
    required this.deviceId,
  });
  final String clientId;
  final String outletId;
  final String deviceId;
}

/// What each role may do. Captains take orders; cashiers bill;
/// managers approve; owners see everything.
class Perms {
  static const _rank = {'captain': 0, 'cashier': 1, 'manager': 2, 'owner': 3};
  static int rank(String role) => _rank[role] ?? 0;
  static bool canBill(String role) => rank(role) >= 1;
  static bool canApprove(String role) => rank(role) >= 2;
  static bool canSeeReports(String role) => rank(role) >= 2;
  static bool canEditMenu(String role) => rank(role) >= 2;
  static bool canManageStaff(String role) => rank(role) >= 2;

  /// Owners manage everyone; managers manage cashiers and captains.
  static bool canManageRole(String actorRole, String targetRole) =>
      actorRole == 'owner' || (canManageStaff(actorRole) && rank(targetRole) < rank('manager'));

  static const roles = ['owner', 'manager', 'cashier', 'captain'];
}

class PosException implements Exception {
  PosException(this.code, [this.detail = '']);
  final String code;
  final String detail;
  @override
  String toString() => 'PosException($code${detail.isEmpty ? '' : ': $detail'})';
}

class KotTicket {
  KotTicket({required this.kot, required this.tableLabel, required this.lines, required this.orderType});
  final Kot kot;
  final String tableLabel;
  final String orderType;
  final List<OrderLine> lines;
}

class MenuImportResult {
  int categoriesAdded = 0, categoriesUpdated = 0, dishesAdded = 0, dishesUpdated = 0, dishesUnchanged = 0;
  int pricesChanged = 0;
  bool get anyChange => categoriesAdded + categoriesUpdated + dishesAdded + dishesUpdated > 0;
  Map<String, int> toJson() => {
        'categories_added': categoriesAdded,
        'categories_updated': categoriesUpdated,
        'dishes_added': dishesAdded,
        'dishes_updated': dishesUpdated,
        'prices_changed': pricesChanged,
      };
}

class BillResult {
  BillResult({required this.bill, required this.lines, required this.payment, this.kot});
  final Bill bill;
  final List<BillLine> lines;
  final Payment payment;
  final KotTicket? kot;
}

class PosService {
  PosService(this.db, this.ctx);

  final AppDatabase db;

  /// Replaced once when a demo device is enrolled with a server.
  DeviceContext ctx;

  /// Lets the demo-data generator write history at past timestamps.
  DateTime? clockOverride;
  DateTime now() => (clockOverride ?? DateTime.now()).toUtc();

  /// Size of a locally allocated bill-number block in standalone mode.
  static const localBlockSize = 500;

  // ------------------------------------------------------------------ outbox + audit

  /// Stock: counted dishes, recipes, purchases, wastage, counts.
  late final InventoryService inventory = InventoryService(this);

  /// Queues a row for the server (for the services built on this one).
  Future<void> enqueue(String entity, String entityId, String op, Insertable row) =>
      _enqueue(entity, entityId, op, row);

  Future<void> _enqueue(String entity, String entityId, String op, Insertable row) async {
    final dynamic r = row;
    final payload = (r.toJson(serializer: syncSerializer) as Map<String, dynamic>);
    await db.into(db.syncOutbox).insert(OutboxEntry(
          id: newId(),
          entity: entity,
          entityId: entityId,
          op: op,
          payloadJson: jsonEncode(payload),
          createdAt: now(),
          attempts: 0,
        ));
  }

  Future<void> audit(
    String userId,
    String action,
    String entity,
    String entityId, {
    Map<String, Object?>? before,
    Map<String, Object?>? after,
  }) async {
    final prev = await db.getSetting('audit_head') ?? 'GENESIS';
    final id = newId();
    final at = now();
    final afterJson = after == null ? null : jsonEncode(after);
    final hash = auditHash(
      prevHash: prev,
      id: id,
      action: action,
      entity: entity,
      entityId: entityId,
      createdAtIso: isoUtc(at),
      afterJson: afterJson,
    );
    final entry = AuditEntry(
      id: id,
      clientId: ctx.clientId,
      outletId: ctx.outletId,
      deviceId: ctx.deviceId,
      userId: userId,
      action: action,
      entity: entity,
      entityId: entityId,
      beforeJson: before == null ? null : jsonEncode(before),
      afterJson: afterJson,
      createdAt: at,
      prevHash: prev,
      hash: hash,
    );
    await db.into(db.auditLog).insert(entry);
    await db.setSetting('audit_head', hash);
    await _enqueue('audit_log', id, 'insert', entry);
  }

  /// Re-computes the per-device hash chain. Returns null if intact, otherwise
  /// the 1-based position of the first broken entry.
  Future<int?> verifyAuditChain() async {
    final rows = await (db.select(db.auditLog)
          ..where((a) => a.deviceId.equals(ctx.deviceId))
          ..orderBy([(a) => OrderingTerm.asc(a.createdAt), (a) => OrderingTerm.asc(a.rowId)]))
        .get();
    var prev = 'GENESIS';
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final h = auditHash(
        prevHash: prev,
        id: r.id,
        action: r.action,
        entity: r.entity,
        entityId: r.entityId,
        createdAtIso: isoUtc(r.createdAt),
        afterJson: r.afterJson,
      );
      if (r.prevHash != prev || r.hash != h) return i + 1;
      prev = r.hash;
    }
    return null;
  }

  // ------------------------------------------------------------------ people

  Future<List<User>> activeUsers() => (db.select(db.users)
        ..where((u) => u.active.equals(true))
        ..orderBy([(u) => OrderingTerm.asc(u.name)]))
      .get();

  /// Finds the active user whose PIN matches. If [userId] is given, only that
  /// user is checked; if [minRole] is given, the user must have at least it.
  Future<User?> verifyPin(String pin, {String? userId, String? minRole}) async {
    final users = await activeUsers();
    for (final u in users) {
      if (userId != null && u.id != userId) continue;
      if (u.pinHash != hashPin(u.id, pin)) continue;
      if (minRole != null && Perms.rank(u.role) < Perms.rank(minRole)) continue;
      return u;
    }
    return null;
  }

  // ------------------------------------------------------------------ staff

  /// Everyone, active first, then by role (owner → captain) and name.
  Stream<List<User>> watchStaff() => db.select(db.users).watch().map((all) => [...all]
    ..sort((a, b) {
      if (a.active != b.active) return a.active ? -1 : 1;
      final r = Perms.rank(b.role).compareTo(Perms.rank(a.role));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    }));

  /// Adds a staff member who can sign in with [pin] (4 digits).
  Future<User> addStaff({required String name, required String role, required String pin, required User by}) {
    return db.transaction(() async {
      final u = User(
        id: newId(),
        clientId: ctx.clientId,
        outletId: ctx.outletId,
        name: name.trim(),
        role: role,
        pinHash: '',
        active: true,
        updatedAt: now(),
      );
      await _checkStaff(u, by, pin: pin, old: null);
      final row = u.copyWith(pinHash: hashPin(u.id, pin));
      await db.into(db.users).insert(row);
      await _enqueue('users', row.id, 'upsert', row);
      await audit(by.id, 'user_added', 'users', row.id, after: {'name': row.name, 'role': row.role});
      return row;
    });
  }

  /// Changes a staff member. A null [pin] keeps the current PIN. Nobody can
  /// switch themselves off or change their own role, so an owner always remains.
  Future<User> updateStaff(User user, User by, {String? name, String? role, String? pin, bool? active}) {
    return db.transaction(() async {
      final current = await (db.select(db.users)..where((u) => u.id.equals(user.id))).getSingle();
      if (!Perms.canManageRole(by.role, current.role)) throw PosException('permission_denied');
      final u = current.copyWith(
        name: name?.trim() ?? current.name,
        role: role ?? current.role,
        active: active ?? current.active,
        pinHash: pin == null ? current.pinHash : hashPin(current.id, pin),
        updatedAt: now(),
      );
      if (current.id == by.id && (u.role != current.role || !u.active)) {
        throw PosException('cannot_change_self');
      }
      await _checkStaff(u, by, pin: pin, old: current);
      final pinChanged = u.pinHash != current.pinHash;
      if (u == current.copyWith(updatedAt: u.updatedAt)) return current; // nothing changed
      await db.update(db.users).replace(u);
      await _enqueue('users', u.id, 'upsert', u);
      // Never log the PIN or its hash; only that it changed.
      await audit(by.id, 'user_updated', 'users', u.id,
          before: {'name': current.name, 'role': current.role, 'active': current.active},
          after: {'name': u.name, 'role': u.role, 'active': u.active, if (pinChanged) 'pin_changed': true});
      return u;
    });
  }

  /// Validates [u] as it will be saved. [old] is the stored row (null when adding).
  Future<void> _checkStaff(User u, User by, {required String? pin, required User? old}) async {
    if (!Perms.canManageRole(by.role, u.role) || !Perms.roles.contains(u.role)) {
      throw PosException('permission_denied');
    }
    if (u.name.isEmpty || u.name.length > 40) throw PosException('staff_name_required');
    if ((old == null || pin != null) && (pin == null || !RegExp(r'^\d{4}$').hasMatch(pin))) {
      throw PosException('pin_4_digits');
    }
    if (!u.active) return;
    final others = (await activeUsers()).where((o) => o.id != u.id).toList();
    if (others.any((o) => o.name.toLowerCase() == u.name.toLowerCase())) throw PosException('staff_name_taken');
    // Approvals are by PIN alone, so active managers and owners need distinct PINs.
    // PINs are hashed per user, so an existing PIN cannot be compared: whoever
    // becomes an active approver (promoted or switched back on) needs a new PIN.
    if (Perms.canApprove(u.role)) {
      final wasApprover = old != null && old.active && Perms.canApprove(old.role);
      if (pin == null) {
        if (!wasApprover) throw PosException('new_pin_needed');
        return;
      }
      if (others.any((o) => Perms.canApprove(o.role) && o.pinHash == hashPin(o.id, pin))) {
        throw PosException('approver_pin_taken');
      }
    }
  }

  // ------------------------------------------------------------------ queries

  Stream<List<DiningTable>> watchTables({bool activeOnly = true}) => (db.select(db.restaurantTables)
        ..where((t) => (activeOnly ? t.active.equals(true) : const Constant(true)) & t.outletId.equals(ctx.outletId))
        ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
      .watch();

  Stream<List<PosOrder>> watchOpenOrders() => (db.select(db.orders)
        ..where((o) => o.status.equals('open') & o.outletId.equals(ctx.outletId))
        ..orderBy([(o) => OrderingTerm.asc(o.openedAt), (o) => OrderingTerm.asc(o.id)]))
      .watch();

  Stream<List<OrderLine>> watchLines(String orderId) => (db.select(db.orderLines)
        ..where((l) => l.orderId.equals(orderId))
        ..orderBy([(l) => OrderingTerm.asc(l.createdAt)]))
      .watch();

  Future<List<OrderLine>> activeLines(String orderId) => (db.select(db.orderLines)
        ..where((l) => l.orderId.equals(orderId) & l.status.equals('active'))
        ..orderBy([(l) => OrderingTerm.asc(l.createdAt)]))
      .get();

  /// Running totals (paise) per open order, for the floor plan.
  Stream<Map<String, int>> watchOpenOrderTotals() {
    final q = db.customSelect(
      'SELECT l.order_id AS oid, SUM(l.qty * l.unit_price_paise) AS amt '
      'FROM order_lines l JOIN orders o ON o.id = l.order_id '
      "WHERE o.status = 'open' AND l.status = 'active' GROUP BY l.order_id",
      readsFrom: {db.orderLines, db.orders},
    );
    return q.watch().map((rows) => {for (final r in rows) r.read<String>('oid'): r.read<int>('amt')});
  }

  Stream<List<Category>> watchCategories({bool activeOnly = true}) {
    final q = db.select(db.categories)..orderBy([(c) => OrderingTerm.asc(c.sortOrder)]);
    if (activeOnly) q.where((c) => c.active.equals(true));
    return q.watch();
  }

  Stream<List<MenuItem>> watchItems({bool activeOnly = true}) {
    final q = db.select(db.items)..orderBy([(i) => OrderingTerm.asc(i.sortOrder)]);
    if (activeOnly) q.where((i) => i.active.equals(true));
    return q.watch();
  }

  Future<String> brandName() async =>
      (await (db.select(db.clients)..where((c) => c.id.equals(ctx.clientId))).getSingleOrNull())?.name ?? '';

  Future<Outlet> outlet() =>
      (db.select(db.outlets)..where((o) => o.id.equals(ctx.outletId))).getSingle();

  /// The table's open order. If two counters opened the same table before
  /// syncing, every device picks the same one: the oldest.
  Future<PosOrder?> openOrderForTable(String tableId) => (db.select(db.orders)
        ..where((o) => o.tableId.equals(tableId) & o.status.equals('open'))
        ..orderBy([(o) => OrderingTerm.asc(o.openedAt), (o) => OrderingTerm.asc(o.id)])
        ..limit(1))
      .getSingleOrNull();

  Future<PosOrder> orderById(String id) =>
      (db.select(db.orders)..where((o) => o.id.equals(id))).getSingle();

  // ------------------------------------------------------------------ orders

  Future<PosOrder> openOrder({
    String? tableId,
    required String orderType,
    int covers = 2,
    required User by,
    String? id,
  }) {
    return db.transaction(() async {
      if (tableId != null && await openOrderForTable(tableId) != null) {
        throw PosException('table_busy');
      }
      final t = now();
      final o = PosOrder(
        id: id ?? newId(),
        clientId: ctx.clientId,
        outletId: ctx.outletId,
        deviceId: ctx.deviceId,
        tableId: tableId,
        orderType: orderType,
        covers: covers,
        status: 'open',
        openedBy: by.id,
        openedAt: t,
        updatedAt: t,
      );
      await db.into(db.orders).insert(o);
      await _enqueue('orders', o.id, 'upsert', o);
      return o;
    });
  }

  Future<void> _touchOrder(String orderId) async {
    final o = await orderById(orderId);
    final u = o.copyWith(updatedAt: now());
    await db.update(db.orders).replace(u);
    await _enqueue('orders', u.id, 'upsert', u);
  }

  /// Adds [qty] of [item]; merges into an existing not-yet-sent line.
  /// Throws `sold_out` for a counted dish set to stop at zero, unless
  /// [checkStock] is false (an online order already accepted).
  Future<void> addItem(PosOrder order, MenuItem item, User by, {int qty = 1, String note = '', bool checkStock = true}) {
    return db.transaction(() async {
      if (checkStock) await inventory.checkCanSell(item, qty);
      final existing = await (db.select(db.orderLines)
            ..where((l) =>
                l.orderId.equals(order.id) &
                l.itemId.equals(item.id) &
                l.kotId.isNull() &
                l.status.equals('active') &
                l.note.equals(note))
            ..limit(1))
          .getSingleOrNull();
      final t = now();
      OrderLine line;
      if (existing != null) {
        line = existing.copyWith(qty: existing.qty + qty, updatedAt: t);
        await db.update(db.orderLines).replace(line);
      } else {
        line = OrderLine(
          id: newId(),
          clientId: ctx.clientId,
          orderId: order.id,
          itemId: item.id,
          itemName: item.name,
          unitPricePaise: item.pricePaise,
          taxRateBp: item.taxRateBp,
          qty: qty,
          note: note,
          status: 'active',
          createdBy: by.id,
          createdAt: t,
          updatedAt: t,
        );
        await db.into(db.orderLines).insert(line);
      }
      await _enqueue('order_lines', line.id, 'upsert', line);
      await _touchOrder(order.id);
    });
  }

  /// Changes quantity of a line not yet sent to the kitchen.
  Future<void> changeQty(OrderLine line, int delta) {
    return db.transaction(() async {
      if (line.kotId != null) throw PosException('line_already_sent');
      if (delta > 0) {
        final dish = await (db.select(db.items)..where((i) => i.id.equals(line.itemId))).getSingleOrNull();
        if (dish != null) await inventory.checkCanSell(dish, delta);
      }
      final q = line.qty + delta;
      final u = q <= 0
          ? line.copyWith(status: 'cancelled', updatedAt: now())
          : line.copyWith(qty: q, updatedAt: now());
      await db.update(db.orderLines).replace(u);
      await _enqueue('order_lines', u.id, 'upsert', u);
      await _touchOrder(line.orderId);
    });
  }

  /// Cancels a line the kitchen has already seen; needs a manager.
  Future<void> cancelSentLine(OrderLine line, User by, User approver, String reason) {
    if (!Perms.canApprove(approver.role)) throw PosException('not_manager');
    if (reason.trim().isEmpty) throw PosException('reason_required');
    return db.transaction(() async {
      final u = line.copyWith(status: 'cancelled', updatedAt: now());
      await db.update(db.orderLines).replace(u);
      await _enqueue('order_lines', u.id, 'upsert', u);
      await _touchOrder(line.orderId);
      await audit(by.id, 'kot_item_cancelled', 'order_lines', line.id,
          before: {'qty': line.qty, 'item': line.itemName},
          after: {'status': 'cancelled', 'reason': reason, 'approved_by': approver.id});
    });
  }

  Future<void> setCovers(String orderId, int covers) {
    return db.transaction(() async {
      final o = await orderById(orderId);
      final u = o.copyWith(covers: covers < 1 ? 1 : covers, updatedAt: now());
      await db.update(db.orders).replace(u);
      await _enqueue('orders', u.id, 'upsert', u);
    });
  }

  Future<void> cancelEmptyOrder(PosOrder order) {
    return db.transaction(() async {
      final lines = await activeLines(order.id);
      if (lines.isNotEmpty) return;
      final o = await orderById(order.id);
      if (o.status != 'open') return;
      final u = o.copyWith(status: 'cancelled', closedAt: Value(now()), updatedAt: now());
      await db.update(db.orders).replace(u);
      await _enqueue('orders', u.id, 'upsert', u);
    });
  }

  Future<String> _tableLabel(PosOrder o) async {
    if (o.tableId == null) return 'Takeaway';
    final t = await (db.select(db.restaurantTables)..where((t) => t.id.equals(o.tableId!)))
        .getSingleOrNull();
    return t?.name ?? '';
  }

  // ------------------------------------------------------------------ KOT

  /// Sends all unsent lines to the kitchen as one KOT. Null if nothing new.
  Future<KotTicket?> sendKot(PosOrder order, User by) {
    return db.transaction(() async {
      final pending = await (db.select(db.orderLines)
            ..where((l) => l.orderId.equals(order.id) & l.kotId.isNull() & l.status.equals('active')))
          .get();
      if (pending.isEmpty) return null;
      final t = now();
      final local = t.toLocal();
      final dayStart = DateTime(local.year, local.month, local.day).toUtc();
      final maxNo = db.kots.kotNo.max();
      final last = await (db.selectOnly(db.kots)
            ..addColumns([maxNo])
            ..where(db.kots.deviceId.equals(ctx.deviceId) &
                db.kots.createdAt.isBiggerOrEqualValue(dayStart)))
          .map((r) => r.read(maxNo))
          .getSingle();
      final kot = Kot(
        id: newId(),
        clientId: ctx.clientId,
        outletId: ctx.outletId,
        orderId: order.id,
        deviceId: ctx.deviceId,
        kotNo: (last ?? 0) + 1,
        createdBy: by.id,
        createdAt: t,
      );
      await db.into(db.kots).insert(kot);
      await _enqueue('kots', kot.id, 'insert', kot);
      final sent = <OrderLine>[];
      for (final l in pending) {
        final u = l.copyWith(kotId: Value(kot.id), updatedAt: t);
        await db.update(db.orderLines).replace(u);
        await _enqueue('order_lines', u.id, 'upsert', u);
        sent.add(u);
      }
      await _touchOrder(order.id);
      final fresh = await orderById(order.id);
      return KotTicket(
          kot: kot, tableLabel: await _tableLabel(fresh), lines: sent, orderType: fresh.orderType);
    });
  }

  // ------------------------------------------------------------------ kitchen display

  /// Marks sent order lines as cooked (`done`), back to cooking (`cooking`,
  /// when the kitchen recalls a ticket) or `served`. The newest change wins
  /// across devices, so the time never goes backwards for a line.
  Future<void> markKitchen(Iterable<OrderLine> lines, String state) {
    assert(const ['cooking', 'done', 'served'].contains(state));
    return db.transaction(() async {
      for (final l in lines) {
        if (l.kotId == null) continue;
        final old = await (db.select(db.kotLineStatus)..where((x) => x.id.equals(l.id))).getSingleOrNull();
        if (old?.state == state) continue;
        var t = now();
        if (old != null && !t.isAfter(old.updatedAt)) t = old.updatedAt.add(const Duration(milliseconds: 1));
        final row = KitchenMark(
          id: l.id,
          clientId: ctx.clientId,
          outletId: ctx.outletId,
          kotId: l.kotId!,
          orderId: l.orderId,
          state: state,
          doneAt: state == 'cooking' ? null : (old?.doneAt ?? t),
          servedAt: state == 'served' ? t : null,
          deviceId: ctx.deviceId,
          updatedAt: t,
        );
        // toCompanion(false): a null done_at (a recall) must overwrite the old time
        await db.into(db.kotLineStatus).insertOnConflictUpdate(row.toCompanion(false));
        await _enqueue('kot_line_status', row.id, 'upsert', row);
      }
    });
  }

  // ------------------------------------------------------------------ bill numbers

  /// Next gap-free bill number for this device from its reserved blocks.
  /// In standalone mode a new local block is created when none is left.
  Future<int> _nextBillNo(String fy) async {
    final blocks = await (db.select(db.billNumberBlocks)
          ..where((b) => b.deviceId.equals(ctx.deviceId) & b.fy.equals(fy) & b.outletId.equals(ctx.outletId))
          ..orderBy([(b) => OrderingTerm.asc(b.startNo)]))
        .get();
    final maxNo = db.bills.billNo.max();
    final used = await (db.selectOnly(db.bills)
          ..addColumns([maxNo])
          ..where(db.bills.deviceId.equals(ctx.deviceId) & db.bills.fy.equals(fy)))
        .map((r) => r.read(maxNo))
        .getSingle();
    for (final b in blocks) {
      if (used == null || used < b.startNo) return b.startNo;
      if (used < b.endNo) return used + 1;
    }
    if (await db.getSetting('standalone') != '1') {
      throw PosException('no_bill_numbers', 'Sync to reserve more bill numbers');
    }
    final maxEnd = db.billNumberBlocks.endNo.max();
    final top = await (db.selectOnly(db.billNumberBlocks)
          ..addColumns([maxEnd])
          ..where(db.billNumberBlocks.outletId.equals(ctx.outletId) & db.billNumberBlocks.fy.equals(fy)))
        .map((r) => r.read(maxEnd))
        .getSingle();
    final block = BillBlock(
      id: newId(),
      clientId: ctx.clientId,
      outletId: ctx.outletId,
      deviceId: ctx.deviceId,
      fy: fy,
      startNo: (top ?? 0) + 1,
      endNo: (top ?? 0) + localBlockSize,
      createdAt: now(),
    );
    await db.into(db.billNumberBlocks).insert(block);
    await _enqueue('bill_number_blocks', block.id, 'insert', block);
    return block.startNo;
  }

  /// Bill numbers still available to this device in the current FY.
  Future<int> remainingBillNumbers() async {
    final fy = financialYear(now().toLocal());
    final blocks = await (db.select(db.billNumberBlocks)
          ..where((b) => b.deviceId.equals(ctx.deviceId) & b.fy.equals(fy)))
        .get();
    final maxNo = db.bills.billNo.max();
    final used = await (db.selectOnly(db.bills)
          ..addColumns([maxNo])
          ..where(db.bills.deviceId.equals(ctx.deviceId) & db.bills.fy.equals(fy)))
        .map((r) => r.read(maxNo))
        .getSingle();
    var left = 0;
    for (final b in blocks) {
      if (used == null || used < b.startNo) {
        left += b.endNo - b.startNo + 1;
      } else if (used < b.endNo) {
        left += b.endNo - used;
      }
    }
    return left;
  }

  // ------------------------------------------------------------------ billing

  /// Groups active order lines into bill inputs (same item + price + tax).
  List<LineInput> billInputs(List<OrderLine> lines) {
    final map = <String, LineInput>{};
    for (final l in lines.where((l) => l.status == 'active')) {
      final k = '${l.itemId}|${l.unitPricePaise}|${l.taxRateBp}';
      final prev = map[k];
      map[k] = LineInput(
        itemId: l.itemId,
        name: l.itemName,
        qty: (prev?.qty ?? 0) + l.qty,
        unitPricePaise: l.unitPricePaise,
        taxRateBp: l.taxRateBp,
      );
    }
    return map.values.toList();
  }

  /// Creates the bill (insert-only), its lines and the payment, closes the
  /// order and frees the table. Unsent lines get a KOT first.
  Future<BillResult> settle(
    PosOrder order,
    User by, {
    DiscountKind discountKind = DiscountKind.none,
    int discountValue = 0,
    String discountReason = '',
    User? approver,
    required String method,
    String reference = '',
  }) {
    if (!Perms.canBill(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final fresh = await orderById(order.id);
      if (fresh.status != 'open') throw PosException('order_closed');
      final kot = await sendKot(fresh, by);
      final lines = await activeLines(order.id);
      if (lines.isEmpty) throw PosException('empty_order');
      final calc = computeBill(billInputs(lines), discountKind: discountKind, discountValue: discountValue);
      if (calc.discountPaise > 0) {
        if (approver == null || !Perms.canApprove(approver.role)) throw PosException('not_manager');
        if (discountReason.trim().isEmpty) throw PosException('reason_required');
      }
      final t = now();
      final fy = financialYear(t.toLocal());
      final billNo = await _nextBillNo(fy);
      final outlet = await this.outlet();
      final bill = Bill(
        id: newId(),
        clientId: ctx.clientId,
        outletId: ctx.outletId,
        deviceId: ctx.deviceId,
        orderId: order.id,
        fy: fy,
        billNo: billNo,
        billNumber: formatBillNumber(outlet.billPrefix, fy, billNo),
        tableLabel: await _tableLabel(fresh),
        orderType: fresh.orderType,
        subtotalPaise: calc.subtotalPaise,
        discountKind: calc.discountKind.name,
        discountValue: calc.discountValue,
        discountPaise: calc.discountPaise,
        discountReason: calc.discountPaise > 0 ? discountReason.trim() : '',
        discountApprovedBy: calc.discountPaise > 0 ? approver!.id : null,
        taxablePaise: calc.taxablePaise,
        cgstPaise: calc.cgstPaise,
        sgstPaise: calc.sgstPaise,
        roundOffPaise: calc.roundOffPaise,
        totalPaise: calc.totalPaise,
        createdBy: by.id,
        createdAt: t,
      );
      await db.into(db.bills).insert(bill);
      await _enqueue('bills', bill.id, 'insert', bill);
      final billLines = <BillLine>[];
      for (final l in calc.lines) {
        final bl = BillLine(
          id: newId(),
          clientId: ctx.clientId,
          billId: bill.id,
          itemId: l.input.itemId,
          itemName: l.input.name,
          qty: l.input.qty,
          unitPricePaise: l.input.unitPricePaise,
          taxRateBp: l.input.taxRateBp,
          grossPaise: l.grossPaise,
          discountPaise: l.discountPaise,
          taxablePaise: l.taxablePaise,
          taxPaise: l.taxPaise,
        );
        await db.into(db.billLines).insert(bl);
        await _enqueue('bill_lines', bl.id, 'insert', bl);
        billLines.add(bl);
      }
      await inventory.onBilled(bill, billLines, by);
      final pay = Payment(
        id: newId(),
        clientId: ctx.clientId,
        billId: bill.id,
        method: method,
        amountPaise: calc.totalPaise,
        reference: reference,
        createdBy: by.id,
        createdAt: t,
      );
      await db.into(db.payments).insert(pay);
      await _enqueue('payments', pay.id, 'insert', pay);

      final closed = (await orderById(order.id))
          .copyWith(status: 'billed', closedAt: Value(t), updatedAt: t);
      await db.update(db.orders).replace(closed);
      await _enqueue('orders', closed.id, 'upsert', closed);

      await audit(by.id, 'bill_created', 'bills', bill.id, after: {
        'bill_number': bill.billNumber,
        'total_paise': bill.totalPaise,
        'method': method,
        if (calc.discountPaise > 0) 'discount_paise': calc.discountPaise,
        if (calc.discountPaise > 0) 'discount_reason': bill.discountReason,
        if (calc.discountPaise > 0) 'approved_by': approver!.id,
      });
      return BillResult(bill: bill, lines: billLines, payment: pay, kot: kot);
    });
  }

  // ------------------------------------------------------------------ voids

  Future<BillVoid> voidBill(Bill bill, User by, User approver, String reason) {
    if (!Perms.canApprove(approver.role)) throw PosException('not_manager');
    if (reason.trim().isEmpty) throw PosException('reason_required');
    return db.transaction(() async {
      final existing =
          await (db.select(db.voids)..where((v) => v.billId.equals(bill.id))).getSingleOrNull();
      if (existing != null) throw PosException('already_void');
      final v = BillVoid(
        id: newId(),
        clientId: ctx.clientId,
        billId: bill.id,
        reason: reason.trim(),
        voidedBy: by.id,
        approvedBy: approver.id,
        deviceId: ctx.deviceId,
        createdAt: now(),
      );
      await db.into(db.voids).insert(v);
      await _enqueue('voids', v.id, 'insert', v);
      await inventory.onVoided(bill, by);
      await audit(by.id, 'bill_voided', 'bills', bill.id,
          before: {'bill_number': bill.billNumber, 'total_paise': bill.totalPaise},
          after: {'void': true, 'reason': v.reason, 'approved_by': approver.id});
      return v;
    });
  }

  // ------------------------------------------------------------------ menu

  /// Colours offered for new categories (the seed menu uses the same family).
  static const categoryColors = [
    '#E07A2E', '#B5452B', '#C99A3B', '#6B8E4E', '#C2477A', '#2E7DA6', '#7A1F2B', '#8455C7',
  ];

  static bool _same(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

  Future<int> _nextSort(TableInfo t, GeneratedColumn<int> sortCol) async {
    final m = sortCol.max();
    final r = await (db.selectOnly(t)..addColumns([m])).getSingle();
    return (r.read(m) ?? 0) + 1;
  }

  /// Quick edits from the menu list: price or on/off.
  Future<void> updateItem(MenuItem item, User by, {int? pricePaise, bool? active}) => saveMenuItem(
        item: item,
        name: item.name,
        nameHi: item.nameHi,
        categoryId: item.categoryId,
        pricePaise: pricePaise ?? item.pricePaise,
        isVeg: item.isVeg,
        active: active ?? item.active,
        by: by,
      );

  /// Adds a dish ([item] null) or changes one. Dishes are never deleted, only
  /// switched off, so old bills and reports keep pointing at them.
  Future<MenuItem> saveMenuItem({
    MenuItem? item,
    required String name,
    String nameHi = '',
    required String categoryId,
    required int pricePaise,
    bool isVeg = true,
    bool? active,
    required User by,
  }) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final t = now();
      final old = item == null ? null : await (db.select(db.items)..where((i) => i.id.equals(item.id))).getSingle();
      final u = old == null
          ? MenuItem(
              id: newId(),
              clientId: ctx.clientId,
              categoryId: categoryId,
              name: name.trim(),
              nameHi: nameHi.trim(),
              pricePaise: pricePaise,
              taxRateBp: (await outlet()).gstRateBp,
              isVeg: isVeg,
              active: active ?? true,
              sortOrder: await _nextSort(db.items, db.items.sortOrder),
              updatedAt: t,
            )
          : old.copyWith(
              categoryId: categoryId,
              name: name.trim(),
              nameHi: nameHi.trim(),
              pricePaise: pricePaise,
              isVeg: isVeg,
              active: active ?? old.active,
              updatedAt: t,
            );
      await _checkItem(u);
      final before = old == null ? null : _itemFields(old);
      final after = _itemFields(u);
      if (before != null && _changed(before, after).isEmpty) return old!;
      await _putItem(old, u, by);
      if (before == null) {
        await audit(by.id, 'item_added', 'items', u.id, after: after);
      } else {
        final keys = _changed(before, after);
        await audit(by.id, 'item_updated', 'items', u.id,
            before: {for (final k in keys) k: before[k]}, after: {for (final k in keys) k: after[k]});
      }
      return u;
    });
  }

  Map<String, Object?> _itemFields(MenuItem i) => {
        'name': i.name,
        'name_hi': i.nameHi,
        'category_id': i.categoryId,
        'price_paise': i.pricePaise,
        'is_veg': i.isVeg,
        'active': i.active,
      };

  static List<String> _changed(Map<String, Object?> a, Map<String, Object?> b) =>
      [for (final k in b.keys) if (a[k] != b[k]) k];

  Future<void> _checkItem(MenuItem u) async {
    if (u.name.isEmpty || u.name.length > maxDishName) throw PosException('dish_name_required');
    if (u.nameHi.length > maxDishName) throw PosException('dish_name_required');
    if (u.pricePaise < 0 || u.pricePaise > maxPricePaise) throw PosException('price_invalid');
    final cat = await (db.select(db.categories)..where((c) => c.id.equals(u.categoryId))).getSingleOrNull();
    if (cat == null) throw PosException('category_missing');
    if (!u.active) return;
    final others = await (db.select(db.items)..where((i) => i.active.equals(true) & i.id.isNotValue(u.id))).get();
    if (others.any((o) => _same(o.name, u.name))) throw PosException('dish_name_taken');
  }

  Future<void> _putItem(MenuItem? old, MenuItem u, User by) async {
    await db.into(db.items).insertOnConflictUpdate(u);
    await _enqueue('items', u.id, 'upsert', u);
    if (old != null && old.pricePaise != u.pricePaise) {
      final ph = PriceChange(
        id: newId(),
        clientId: ctx.clientId,
        itemId: u.id,
        oldPricePaise: old.pricePaise,
        newPricePaise: u.pricePaise,
        changedBy: by.id,
        changedAt: u.updatedAt,
      );
      await db.into(db.itemPriceHistory).insert(ph);
      await _enqueue('item_price_history', ph.id, 'insert', ph);
    }
  }

  /// Adds a category ([category] null) or changes one. Switching a category
  /// off hides its dishes from ordering.
  Future<Category> saveCategory({
    Category? category,
    required String name,
    String nameHi = '',
    String? color,
    bool? active,
    required User by,
  }) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final t = now();
      final old = category == null
          ? null
          : await (db.select(db.categories)..where((c) => c.id.equals(category.id))).getSingle();
      final u = old == null
          ? Category(
              id: newId(),
              clientId: ctx.clientId,
              name: name.trim(),
              nameHi: nameHi.trim(),
              color: color ?? await _nextColor(),
              sortOrder: await _nextSort(db.categories, db.categories.sortOrder),
              active: active ?? true,
              updatedAt: t,
            )
          : old.copyWith(
              name: name.trim(),
              nameHi: nameHi.trim(),
              color: color ?? old.color,
              active: active ?? old.active,
              updatedAt: t,
            );
      await _checkCategory(u);
      Map<String, Object?> f(Category c) => {'name': c.name, 'name_hi': c.nameHi, 'color': c.color, 'active': c.active};
      final before = old == null ? null : f(old);
      final keys = before == null ? const <String>[] : _changed(before, f(u));
      if (before != null && keys.isEmpty) return old!;
      await db.into(db.categories).insertOnConflictUpdate(u);
      await _enqueue('categories', u.id, 'upsert', u);
      if (before == null) {
        await audit(by.id, 'category_added', 'categories', u.id, after: f(u));
      } else {
        await audit(by.id, 'category_updated', 'categories', u.id,
            before: {for (final k in keys) k: before[k]}, after: {for (final k in keys) k: f(u)[k]});
      }
      return u;
    });
  }

  Future<String> _nextColor() async {
    final n = (await db.select(db.categories).get()).length;
    return categoryColors[n % categoryColors.length];
  }

  Future<void> _checkCategory(Category u) async {
    if (u.name.isEmpty || u.name.length > maxCategoryName) throw PosException('category_name_required');
    if (u.nameHi.length > maxCategoryName) throw PosException('category_name_required');
    if (!RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(u.color)) throw PosException('permission_denied', 'bad colour');
    if (!u.active) return;
    final others =
        await (db.select(db.categories)..where((c) => c.active.equals(true) & c.id.isNotValue(u.id))).get();
    if (others.any((o) => _same(o.name, u.name))) throw PosException('category_name_taken');
  }

  /// Adds a table ([table] null) or changes one. A table with a running order
  /// cannot be switched off.
  Future<DiningTable> saveTable({
    DiningTable? table,
    required String name,
    String area = '',
    int seats = 4,
    bool? active,
    required User by,
  }) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final t = now();
      final old = table == null
          ? null
          : await (db.select(db.restaurantTables)..where((x) => x.id.equals(table.id))).getSingle();
      final u = old == null
          ? DiningTable(
              id: newId(),
              clientId: ctx.clientId,
              outletId: ctx.outletId,
              name: name.trim(),
              area: area.trim(),
              seats: seats,
              sortOrder: await _nextSort(db.restaurantTables, db.restaurantTables.sortOrder),
              active: active ?? true,
              updatedAt: t,
            )
          : old.copyWith(name: name.trim(), area: area.trim(), seats: seats, active: active ?? old.active, updatedAt: t);
      if (u.name.isEmpty || u.name.length > 20) throw PosException('table_name_required');
      if (u.area.length > 30) throw PosException('table_area_too_long');
      if (u.seats < 1 || u.seats > 99) throw PosException('seats_invalid');
      if (u.active) {
        final others = await (db.select(db.restaurantTables)
              ..where((x) => x.active.equals(true) & x.outletId.equals(u.outletId) & x.id.isNotValue(u.id)))
            .get();
        if (others.any((o) => _same(o.name, u.name))) throw PosException('table_name_taken');
      } else if (old != null && old.active && await openOrderForTable(u.id) != null) {
        throw PosException('table_busy');
      }
      Map<String, Object?> f(DiningTable x) => {'name': x.name, 'area': x.area, 'seats': x.seats, 'active': x.active};
      final before = old == null ? null : f(old);
      final keys = before == null ? const <String>[] : _changed(before, f(u));
      if (before != null && keys.isEmpty) return old!;
      await db.into(db.restaurantTables).insertOnConflictUpdate(u);
      await _enqueue('restaurant_tables', u.id, 'upsert', u);
      if (before == null) {
        await audit(by.id, 'table_added', 'restaurant_tables', u.id, after: f(u));
      } else {
        await audit(by.id, 'table_updated', 'restaurant_tables', u.id,
            before: {for (final k in keys) k: before[k]}, after: {for (final k in keys) k: f(u)[k]});
      }
      return u;
    });
  }

  /// Applies a pasted menu: new categories and dishes are added; a dish whose
  /// name already exists gets the sheet's category, price and veg mark (and is
  /// switched on). Nothing is deleted. With [dryRun] only the counts are worked out.
  Future<MenuImportResult> importMenu(List<MenuRow> rows, User by, {bool dryRun = false}) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    final res = MenuImportResult();
    Future<void> run() async {
      final t = now();
      final cats = await db.select(db.categories).get();
      final items = await db.select(db.items).get();
      final gst = (await outlet()).gstRateBp;
      var catSort = await _nextSort(db.categories, db.categories.sortOrder);
      var itemSort = await _nextSort(db.items, db.items.sortOrder);
      // active rows win over switched-off ones with the same name
      T? find<T>(List<T> xs, String name, String Function(T) n, bool Function(T) active) {
        final m = xs.where((x) => _same(n(x), name)).toList()..sort((a, b) => (active(a) ? 0 : 1) - (active(b) ? 0 : 1));
        return m.isEmpty ? null : m.first;
      }

      for (final r in rows) {
        var cat = find(cats, r.category, (c) => c.name, (c) => c.active);
        if (cat == null || !cat.active) {
          final c = cat == null
              ? Category(
                  id: newId(),
                  clientId: ctx.clientId,
                  name: r.category,
                  nameHi: '',
                  color: categoryColors[cats.length % categoryColors.length],
                  sortOrder: catSort++,
                  active: true,
                  updatedAt: t)
              : cat.copyWith(active: true, updatedAt: t);
          if (cat == null) {
            cats.add(c);
            res.categoriesAdded++;
          } else {
            cats[cats.indexOf(cat)] = c;
            res.categoriesUpdated++;
          }
          cat = c;
          if (!dryRun) {
            await db.into(db.categories).insertOnConflictUpdate(c);
            await _enqueue('categories', c.id, 'upsert', c);
          }
        }
        final old = find(items, r.name, (i) => i.name, (i) => i.active);
        final MenuItem u;
        if (old == null) {
          u = MenuItem(
              id: newId(),
              clientId: ctx.clientId,
              categoryId: cat.id,
              name: r.name,
              nameHi: r.nameHi,
              pricePaise: r.pricePaise,
              taxRateBp: gst,
              isVeg: r.isVeg,
              active: true,
              sortOrder: itemSort++,
              updatedAt: t);
          items.add(u);
          res.dishesAdded++;
        } else {
          u = old.copyWith(
              categoryId: cat.id,
              nameHi: r.nameHi.isEmpty ? old.nameHi : r.nameHi,
              pricePaise: r.pricePaise,
              isVeg: r.isVeg,
              active: true,
              updatedAt: t);
          if (_changed(_itemFields(old), _itemFields(u)).isEmpty) {
            res.dishesUnchanged++;
            continue;
          }
          items[items.indexOf(old)] = u;
          res.dishesUpdated++;
          if (old.pricePaise != u.pricePaise) res.pricesChanged++;
        }
        if (!dryRun) await _putItem(old, u, by);
      }
      if (!dryRun && res.anyChange) {
        await audit(by.id, 'menu_imported', 'items', '', after: res.toJson());
      }
    }

    await db.transaction(run);
    return res;
  }

  /// Restaurant details printed on bills. Owners only. GSTIN and FSSAI are
  /// checked when they change, so an older value never blocks other edits.
  Future<Outlet> updateOutlet(
    User by, {
    required String name,
    required String address,
    required String phone,
    required String gstin,
    required String fssai,
    required String billPrefix,
  }) async {
    if (by.role != 'owner') throw PosException('permission_denied');
    return db.transaction(() async {
      final o = await outlet();
      final u = o.copyWith(
        name: name.trim().replaceAll(RegExp(r'\s+'), ' '),
        address: address.trim(),
        phone: phone.trim(),
        gstin: gstin.trim().toUpperCase().replaceAll(' ', ''),
        fssai: fssai.trim().replaceAll(' ', ''),
        billPrefix: billPrefix.trim().toUpperCase(),
        updatedAt: now(),
      );
      if (u.name.isEmpty || u.name.length > 60) throw PosException('outlet_name_required');
      if (u.address.length > 200 || u.phone.length > 30) throw PosException('outlet_text_too_long');
      if (u.gstin != o.gstin && u.gstin.isNotEmpty && !gstinValid(u.gstin)) throw PosException('gstin_invalid');
      if (u.fssai != o.fssai && u.fssai.isNotEmpty && !fssaiValid(u.fssai)) throw PosException('fssai_invalid');
      if (u.billPrefix != o.billPrefix && !RegExp(r'^[A-Z0-9]{1,8}$').hasMatch(u.billPrefix)) {
        throw PosException('bill_prefix_invalid');
      }
      Map<String, Object?> f(Outlet x) => {
            'name': x.name,
            'address': x.address,
            'phone': x.phone,
            'gstin': x.gstin,
            'fssai': x.fssai,
            'bill_prefix': x.billPrefix,
          };
      final keys = _changed(f(o), f(u));
      if (keys.isEmpty) return o;
      await db.update(db.outlets).replace(u);
      await _enqueue('outlets', u.id, 'upsert', u);
      await audit(by.id, 'outlet_updated', 'outlets', o.id,
          before: {for (final k in keys) k: f(o)[k]}, after: {for (final k in keys) k: f(u)[k]});
      return u;
    });
  }

  Future<void> updateGstRate(int bp, User by) {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final o = await outlet();
      final t = now();
      final u = o.copyWith(gstRateBp: bp, updatedAt: t);
      await db.update(db.outlets).replace(u);
      await _enqueue('outlets', u.id, 'upsert', u);
      // Apply to the menu so new orders use the new rate; old bills keep theirs.
      final items = await db.select(db.items).get();
      for (final i in items) {
        final ui = i.copyWith(taxRateBp: bp, updatedAt: t);
        await db.update(db.items).replace(ui);
        await _enqueue('items', ui.id, 'upsert', ui);
      }
      await audit(by.id, 'gst_rate_changed', 'outlets', o.id,
          before: {'gst_rate_bp': o.gstRateBp}, after: {'gst_rate_bp': bp});
    });
  }
}
