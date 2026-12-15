import 'package:drift/drift.dart';

import '../core/format.dart';
import '../data/db.dart';
import 'pos_service.dart';

/// How a dish uses stock.
enum Tracking {
  /// Not tracked (most dishes).
  none,

  /// The dish itself is counted (bakery items, bottled drinks): selling one
  /// takes one off; "made 20" adds 20 and uses its recipe's ingredients.
  counted,

  /// Selling the dish uses its recipe's ingredients.
  recipe,
}

/// A stock item with its current quantity at this outlet.
class StockRow {
  const StockRow(this.item, this.qty, {this.dish});
  final StockItem item;
  final int qty;
  /// The counted dish, for dish stock.
  final MenuItem? dish;

  bool get isLow => item.lowLevel > 0 ? qty <= item.lowLevel : qty <= 0;
  bool get isDish => item.itemId != null;

  /// Value at the last purchase price, in paise.
  int get valuePaise => item.costQty <= 0 || qty <= 0 ? 0 : (qty * item.costPaise / item.costQty).round();
}

/// What the counter needs to know about a counted dish.
class DishStock {
  const DishStock(this.left, this.stopAtZero);
  /// In stock minus what open orders already hold.
  final int left;
  final bool stopAtZero;
  bool get soldOut => stopAtZero && left <= 0;
}

/// "2.5 kg", "750 g", "1.2 L", "12 pcs" from whole base units.
String formatQty(int qty, String unit, {String pcs = 'pcs'}) {
  String trim(double v) {
    final s = v.toStringAsFixed(v.abs() >= 100 ? 0 : (v.abs() >= 10 ? 1 : 2));
    return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
  }

  switch (unit) {
    case 'g':
      return qty.abs() >= 1000 ? '${trim(qty / 1000)} kg' : '$qty g';
    case 'ml':
      return qty.abs() >= 1000 ? '${trim(qty / 1000)} L' : '$qty ml';
    default:
      return '$qty $pcs';
  }
}

/// The unit staff type quantities in: kg for grams, L for millilitres.
String inputUnit(String unit) => switch (unit) { 'g' => 'kg', 'ml' => 'L', _ => 'pcs' };

/// "2.5" in kg → 2500 g; pieces must be whole. Null when not a number.
int? parseQty(String text, String unit) {
  final v = double.tryParse(text.trim().replaceAll(',', '.'));
  if (v == null || v.isNaN || v.isInfinite) return null;
  if (unit == 'pcs') return v == v.roundToDouble() ? v.round() : null;
  return (v * 1000).round();
}

/// Stock items, recipes and stock moves. Every change of stock is an
/// insert-only move, so counters billing offline never overwrite each other;
/// the server adds them up into levels that every device pulls.
class InventoryService {
  InventoryService(this.pos);
  final PosService pos;
  AppDatabase get db => pos.db;

  // ------------------------------------------------------------------ reading

  /// Current quantity per stock item at this outlet: the server's level at
  /// the last pull, plus this device's moves the server had not counted yet.
  Future<Map<String, int>> levels() async {
    final out = <String, int>{};
    for (final l in await (db.select(db.stockLevels)..where((l) => l.outletId.equals(pos.ctx.outletId))).get()) {
      out[l.stockItemId] = l.qty;
    }
    final pulledAt = DateTime.tryParse(await db.getSetting('stock_pulled_at') ?? '');
    final rows = await db.customSelect(
      'SELECT m.stock_item_id AS sid, SUM(m.qty) AS q FROM stock_moves m '
      "JOIN sync_outbox o ON o.entity = 'stock_moves' AND o.entity_id = m.id "
      'WHERE m.device_id = ? AND m.outlet_id = ? AND (o.sent_at IS NULL OR o.sent_at >= ?) '
      'GROUP BY m.stock_item_id',
      variables: [
        Variable.withString(pos.ctx.deviceId),
        Variable.withString(pos.ctx.outletId),
        Variable.withDateTime(pulledAt?.toUtc() ?? DateTime.utc(2000)),
      ],
    ).get();
    for (final r in rows) {
      final sid = r.read<String>('sid');
      out[sid] = (out[sid] ?? 0) + r.read<int>('q');
    }
    return out;
  }

  Future<List<StockItem>> stockItems({bool activeOnly = true}) => (db.select(db.stockItems)
        ..where((s) => activeOnly ? s.active.equals(true) : const Constant(true))
        ..orderBy([(s) => OrderingTerm.asc(s.name)]))
      .get();

  Future<List<StockRow>> stock() async {
    final q = await levels();
    final dishes = {for (final d in await db.select(db.items).get()) d.id: d};
    return [
      for (final s in await stockItems())
        if (s.itemId == null || dishes.containsKey(s.itemId)) StockRow(s, q[s.id] ?? 0, dish: dishes[s.itemId]),
    ];
  }

  Stream<T> _watch<T>(Future<T> Function() load) async* {
    yield await load();
    await for (final _ in db.tableUpdates(TableUpdateQuery.onAllTables(
        [db.stockItems, db.stockMoves, db.stockLevels, db.recipeLines, db.items, db.orderLines, db.orders]))) {
      yield await load();
    }
  }

  Stream<List<StockRow>> watchStock() => _watch(stock);

  /// The counted stock item of [dishId], if the dish is counted.
  Future<StockItem?> countedItem(String dishId) async => (await (db.select(db.stockItems)
            ..where((s) => s.itemId.equals(dishId) & s.active.equals(true))
            ..orderBy([(s) => OrderingTerm.asc(s.updatedAt)]))
          .get())
      .firstOrNull;

  Future<List<RecipeLine>> recipe(String dishId) =>
      (db.select(db.recipeLines)..where((r) => r.itemId.equals(dishId) & r.active.equals(true))).get();

  Future<Tracking> tracking(String dishId) async {
    if (await countedItem(dishId) != null) return Tracking.counted;
    return (await recipe(dishId)).isNotEmpty ? Tracking.recipe : Tracking.none;
  }

  /// Quantity of each dish held by open orders (not billed yet, so not
  /// taken off stock yet).
  Future<Map<String, int>> _reserved() async {
    final rows = await db.customSelect(
      'SELECT l.item_id AS iid, SUM(l.qty) AS q FROM order_lines l JOIN orders o ON o.id = l.order_id '
      "WHERE o.status = 'open' AND l.status = 'active' GROUP BY l.item_id",
      readsFrom: {db.orderLines, db.orders},
    ).get();
    return {for (final r in rows) r.read<String>('iid'): r.read<int>('q')};
  }

  /// Counted dishes: dish id → what is left.
  Future<Map<String, DishStock>> dishStock() async {
    final counted = (await stockItems()).where((s) => s.itemId != null).toList();
    if (counted.isEmpty) return const {};
    final q = await levels();
    final held = await _reserved();
    return {
      for (final s in counted) s.itemId!: DishStock((q[s.id] ?? 0) - (held[s.itemId] ?? 0), s.stopAtZero),
    };
  }

  Stream<Map<String, DishStock>> watchDishStock() => _watch(dishStock);

  /// Throws `sold_out` when [dish] is counted, set to stop at zero, and
  /// fewer than [qty] more are left.
  Future<void> checkCanSell(MenuItem dish, int qty) async {
    final s = await countedItem(dish.id);
    if (s == null || !s.stopAtZero) return;
    final left = (await dishStock())[dish.id]?.left ?? 0;
    if (left < qty) throw PosException('sold_out', left > 0 ? '($left)' : '');
  }

  Future<List<StockMove>> history(String stockItemId, {int limit = 40}) => (db.select(db.stockMoves)
        ..where((m) => m.stockItemId.equals(stockItemId) & m.outletId.equals(pos.ctx.outletId))
        ..orderBy([(m) => OrderingTerm.desc(m.createdAt)])
        ..limit(limit))
      .get();

  // ------------------------------------------------------------------ setup

  Future<StockItem> saveStockItem({
    StockItem? existing,
    required String name,
    String nameHi = '',
    required String unit,
    int lowLevel = 0,
    bool stopAtZero = false,
    bool active = true,
    String? itemId,
  }) async {
    if (name.trim().isEmpty) throw PosException('name_required');
    if (!const ['pcs', 'g', 'ml'].contains(unit)) throw PosException('bad_unit');
    final row = (existing ??
            StockItem(
              id: newId(),
              clientId: pos.ctx.clientId,
              itemId: itemId,
              name: name,
              nameHi: nameHi,
              unit: unit,
              lowLevel: 0,
              stopAtZero: false,
              costPaise: 0,
              costQty: 0,
              active: true,
              updatedAt: pos.now(),
            ))
        .copyWith(
      name: name.trim(),
      nameHi: nameHi.trim(),
      unit: unit,
      lowLevel: lowLevel < 0 ? 0 : lowLevel,
      stopAtZero: stopAtZero,
      active: active,
      updatedAt: pos.now(),
    );
    await db.transaction(() async {
      await db.into(db.stockItems).insertOnConflictUpdate(row.toCompanion(false));
      await pos.enqueue('stock_items', row.id, 'upsert', row);
    });
    return row;
  }

  /// Sets how [dish] uses stock. Counted creates (or switches back on) the
  /// dish's own stock item; [recipe] replaces the dish's ingredients
  /// (stock item id → base units per dish; for a counted dish, per piece made).
  Future<void> setDishTracking(MenuItem dish, Tracking mode,
      {int lowLevel = 0, bool stopAtZero = false, Map<String, int> recipe = const {}}) async {
    await db.transaction(() async {
      final counted = await (db.select(db.stockItems)..where((s) => s.itemId.equals(dish.id))).get();
      if (mode == Tracking.counted) {
        final mine = counted.firstOrNull;
        await saveStockItem(
            existing: mine,
            name: dish.name,
            nameHi: dish.nameHi,
            unit: 'pcs',
            lowLevel: lowLevel,
            stopAtZero: stopAtZero,
            itemId: dish.id);
        for (final other in counted.skip(1).where((s) => s.active)) {
          await saveStockItem(existing: other, name: other.name, unit: other.unit, active: false);
        }
      } else {
        for (final s in counted.where((s) => s.active)) {
          await saveStockItem(
              existing: s, name: s.name, nameHi: s.nameHi, unit: s.unit, lowLevel: s.lowLevel, active: false);
        }
      }
      final wanted = mode == Tracking.none ? const <String, int>{} : recipe;
      final t = pos.now();
      final old = await (db.select(db.recipeLines)..where((r) => r.itemId.equals(dish.id))).get();
      for (final r in old) {
        final q = wanted[r.stockItemId];
        final keep = q != null && q > 0;
        if (r.active == keep && (!keep || r.qty == q)) continue;
        final u = r.copyWith(active: keep, qty: keep ? q : r.qty, updatedAt: t);
        await db.update(db.recipeLines).replace(u);
        await pos.enqueue('recipe_lines', u.id, 'upsert', u);
      }
      for (final e in wanted.entries) {
        if (e.value <= 0 || old.any((r) => r.stockItemId == e.key)) continue;
        final r = RecipeLine(
            id: newId(), clientId: pos.ctx.clientId, itemId: dish.id, stockItemId: e.key, qty: e.value, active: true, updatedAt: t);
        await db.into(db.recipeLines).insert(r);
        await pos.enqueue('recipe_lines', r.id, 'upsert', r);
      }
    });
  }

  // ------------------------------------------------------------------ moves

  Future<StockMove> _move(String stockItemId, String kind, int qty,
      {int? costPaise, String? refId, String note = '', User? by}) async {
    final m = StockMove(
      id: newId(),
      clientId: pos.ctx.clientId,
      outletId: pos.ctx.outletId,
      deviceId: pos.ctx.deviceId,
      stockItemId: stockItemId,
      kind: kind,
      qty: qty,
      costPaise: costPaise,
      refId: refId,
      note: note,
      createdBy: by?.id,
      createdAt: pos.now(),
    );
    await db.into(db.stockMoves).insert(m);
    await pos.enqueue('stock_moves', m.id, 'insert', m);
    return m;
  }

  /// Goods arrived: [qty] base units for [costPaise] in all.
  Future<void> purchase(StockItem s, int qty, User by, {int costPaise = 0, String supplier = ''}) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    if (qty <= 0) throw PosException('qty_required');
    return db.transaction(() async {
      await _move(s.id, 'purchase', qty, costPaise: costPaise, note: supplier.trim(), by: by);
      if (costPaise > 0) {
        final fresh = await (db.select(db.stockItems)..where((x) => x.id.equals(s.id))).getSingle();
        final u = fresh.copyWith(costPaise: costPaise, costQty: qty, updatedAt: pos.now());
        await db.update(db.stockItems).replace(u);
        await pos.enqueue('stock_items', u.id, 'upsert', u);
      }
    });
  }

  /// Spoiled, dropped, staff meal: anyone may record it, with a reason.
  Future<void> wastage(StockItem s, int qty, String reason, User by) async {
    if (qty <= 0) throw PosException('qty_required');
    if (reason.trim().isEmpty) throw PosException('reason_required');
    return db.transaction(() async {
      final m = await _move(s.id, 'wastage', -qty, note: reason.trim(), by: by);
      await pos.audit(by.id, 'stock_wastage', 'stock_items', s.id, after: {'qty': qty, 'reason': m.note, 'unit': s.unit});
    });
  }

  /// A physical count: the difference to what the records say is recorded.
  /// Returns that difference (0 when they agree).
  Future<int> count(StockItem s, int actual, User by, {String note = ''}) async {
    if (!Perms.canEditMenu(by.role)) throw PosException('permission_denied');
    if (actual < 0) throw PosException('qty_required');
    return db.transaction(() async {
      final expected = (await levels())[s.id] ?? 0;
      final diff = actual - expected;
      if (diff == 0) return 0;
      await _move(s.id, 'count', diff, note: note.trim(), by: by);
      await pos.audit(by.id, 'stock_count', 'stock_items', s.id,
          before: {'qty': expected}, after: {'qty': actual, 'difference': diff, 'unit': s.unit});
      return diff;
    });
  }

  /// Made [qty] of a counted dish (a bakery batch): adds them and uses the
  /// dish's recipe for that many.
  Future<void> production(StockItem s, int qty, User by) async {
    if (!Perms.canBill(by.role)) throw PosException('permission_denied');
    if (qty <= 0) throw PosException('qty_required');
    return db.transaction(() async {
      final made = await _move(s.id, 'production', qty, by: by);
      if (s.itemId == null) return;
      for (final r in await recipe(s.itemId!)) {
        await _move(r.stockItemId, 'used', -r.qty * qty, refId: made.id, note: s.name, by: by);
      }
    });
  }

  // ------------------------------------------------------------------ billing

  /// Takes the stock of a new bill off: counted dishes by the piece, other
  /// dishes by their recipe. One move per stock item. Runs inside the bill's
  /// transaction.
  Future<void> onBilled(Bill bill, List<BillLine> lines, User by) async {
    final use = <String, int>{};
    for (final l in lines) {
      final counted = await countedItem(l.itemId);
      if (counted != null) {
        use[counted.id] = (use[counted.id] ?? 0) + l.qty;
        continue;
      }
      for (final r in await recipe(l.itemId)) {
        use[r.stockItemId] = (use[r.stockItemId] ?? 0) + r.qty * l.qty;
      }
    }
    for (final e in use.entries) {
      if (e.value != 0) await _move(e.key, 'sale', -e.value, refId: bill.id, note: bill.billNumber, by: by);
    }
  }

  /// A voided bill puts its stock back.
  Future<void> onVoided(Bill bill, User by) async {
    final sold = await (db.select(db.stockMoves)..where((m) => m.refId.equals(bill.id) & m.kind.equals('sale'))).get();
    for (final m in sold) {
      await _move(m.stockItemId, 'void', -m.qty, refId: bill.id, note: bill.billNumber, by: by);
    }
  }
}
