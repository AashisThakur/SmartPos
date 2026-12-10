import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/bill_math.dart';
import '../core/format.dart';
import '../data/db.dart';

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

  Stream<List<DiningTable>> watchTables() => (db.select(db.restaurantTables)
        ..where((t) => t.active.equals(true) & t.outletId.equals(ctx.outletId))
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

  Stream<List<Category>> watchCategories() => (db.select(db.categories)
        ..where((c) => c.active.equals(true))
        ..orderBy([(c) => OrderingTerm.asc(c.sortOrder)]))
      .watch();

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
  }) {
    return db.transaction(() async {
      if (tableId != null && await openOrderForTable(tableId) != null) {
        throw PosException('table_busy');
      }
      final t = now();
      final o = PosOrder(
        id: newId(),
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
  Future<void> addItem(PosOrder order, MenuItem item, User by, {int qty = 1, String note = ''}) {
    return db.transaction(() async {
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
      await audit(by.id, 'bill_voided', 'bills', bill.id,
          before: {'bill_number': bill.billNumber, 'total_paise': bill.totalPaise},
          after: {'void': true, 'reason': v.reason, 'approved_by': approver.id});
      return v;
    });
  }

  // ------------------------------------------------------------------ menu

  Future<void> updateItem(MenuItem item, User by, {int? pricePaise, bool? active}) {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    return db.transaction(() async {
      final t = now();
      final u = item.copyWith(
        pricePaise: pricePaise ?? item.pricePaise,
        active: active ?? item.active,
        updatedAt: t,
      );
      await db.update(db.items).replace(u);
      await _enqueue('items', u.id, 'upsert', u);
      if (pricePaise != null && pricePaise != item.pricePaise) {
        final ph = PriceChange(
          id: newId(),
          clientId: ctx.clientId,
          itemId: item.id,
          oldPricePaise: item.pricePaise,
          newPricePaise: pricePaise,
          changedBy: by.id,
          changedAt: t,
        );
        await db.into(db.itemPriceHistory).insert(ph);
        await _enqueue('item_price_history', ph.id, 'insert', ph);
      }
      await audit(by.id, 'item_updated', 'items', item.id,
          before: {'price_paise': item.pricePaise, 'active': item.active},
          after: {'price_paise': u.pricePaise, 'active': u.active});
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
