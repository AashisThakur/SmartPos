import 'package:drift/drift.dart';

import '../data/db.dart';
import 'pos_service.dart';

/// One dish on a kitchen ticket.
class KitchenLine {
  const KitchenLine(this.line, this.categoryId, this.mark);
  final OrderLine line;
  final String? categoryId;
  final KitchenMark? mark;

  bool get cancelled => line.status != 'active';
  /// Cooked (or a cancellation the kitchen has seen).
  bool get done => mark != null && mark!.state != 'cooking';
  bool get served => mark?.state == 'served';
}

/// A KOT as the kitchen sees it.
class KitchenTicket {
  const KitchenTicket({
    required this.kot,
    required this.order,
    required this.tableName,
    required this.byName,
    required this.lines,
  });
  final Kot kot;
  final PosOrder order;
  /// Null for takeaway orders.
  final String? tableName;
  final String byName;
  final List<KitchenLine> lines;

  List<KitchenLine> get active => [for (final l in lines) if (!l.cancelled) l];

  /// Every dish still on the order is cooked.
  bool get ready => active.isNotEmpty && active.every((l) => l.done);
  bool get served => active.isNotEmpty && active.every((l) => l.served);

  /// When the last dish was marked cooked.
  DateTime? get readyAt => !ready
      ? null
      : active.map((l) => l.mark!.doneAt ?? l.mark!.updatedAt).reduce((a, b) => a.isAfter(b) ? a : b);

  /// The dishes one kitchen screen shows: all of them, or only those of the
  /// categories its station cooks.
  List<KitchenLine> linesFor(Set<String> categories) =>
      categories.isEmpty ? lines : [for (final l in lines) if (categories.contains(l.categoryId)) l];

  /// Still waiting on this station: a dish not cooked yet, or (when nothing
  /// is left on the ticket) a cancellation the kitchen has not seen.
  bool pendingFor(Set<String> categories) {
    final mine = linesFor(categories);
    final left = mine.where((l) => !l.cancelled);
    if (left.isNotEmpty) return left.any((l) => !l.done);
    return mine.any((l) => !l.done);
  }

  /// Everything this station cooked on the ticket is done.
  bool readyFor(Set<String> categories) {
    final mine = linesFor(categories).where((l) => !l.cancelled).toList();
    return mine.isNotEmpty && mine.every((l) => l.done);
  }

  DateTime? readyAtFor(Set<String> categories) {
    final mine = linesFor(categories).where((l) => !l.cancelled && l.done).toList();
    if (mine.isEmpty) return null;
    return mine.map((l) => l.mark!.doneAt ?? l.mark!.updatedAt).reduce((a, b) => a.isAfter(b) ? a : b);
  }
}

/// Reads kitchen tickets of this outlet from the local database. Tickets from
/// other counters arrive through sync like running tables do.
class KitchenService {
  KitchenService(this.db, this.pos);
  final AppDatabase db;
  final PosService pos;

  /// How far back the kitchen looks for unfinished tickets.
  static const window = Duration(hours: 12);

  Future<List<KitchenTicket>> load() async {
    final since = pos.now().subtract(window);
    final kots = await (db.select(db.kots)
          ..where((k) => k.outletId.equals(pos.ctx.outletId) & k.createdAt.isBiggerOrEqualValue(since))
          ..orderBy([(k) => OrderingTerm.asc(k.createdAt), (k) => OrderingTerm.asc(k.kotNo)]))
        .get();
    if (kots.isEmpty) return const [];
    final kotIds = [for (final k in kots) k.id];
    final orders = {
      for (final o in await (db.select(db.orders)..where((o) => o.id.isIn({for (final k in kots) k.orderId}))).get())
        o.id: o
    };
    final lines = await (db.select(db.orderLines)
          ..where((l) => l.kotId.isIn(kotIds))
          ..orderBy([(l) => OrderingTerm.asc(l.createdAt)]))
        .get();
    final marks = {
      for (final m in await (db.select(db.kotLineStatus)..where((m) => m.kotId.isIn(kotIds))).get()) m.id: m
    };
    final categoryOf = {for (final i in await db.select(db.items).get()) i.id: i.categoryId};
    final tables = {for (final t in await db.select(db.restaurantTables).get()) t.id: t.name};
    final users = {for (final u in await db.select(db.users).get()) u.id: u.name};
    final byKot = <String, List<KitchenLine>>{};
    for (final l in lines) {
      byKot.putIfAbsent(l.kotId!, () => []).add(KitchenLine(l, categoryOf[l.itemId], marks[l.id]));
    }
    return [
      for (final k in kots)
        if (orders[k.orderId] case final o? when o.status != 'cancelled' && byKot.containsKey(k.id))
          KitchenTicket(
            kot: k,
            order: o,
            tableName: o.tableId == null ? null : tables[o.tableId],
            byName: users[k.createdBy] ?? '',
            lines: byKot[k.id]!,
          ),
    ];
  }

  /// [load] again whenever a ticket, dish, order or mark changes.
  Stream<List<KitchenTicket>> watch() async* {
    yield await load();
    await for (final _ in db.tableUpdates(
        TableUpdateQuery.onAllTables([db.kots, db.orderLines, db.kotLineStatus, db.orders]))) {
      yield await load();
    }
  }

  /// Open orders with food ready in the kitchen and not served yet:
  /// order id → the ready KOT tickets.
  Stream<Map<String, List<KitchenTicket>>> watchReady() => watch().map((all) {
        final out = <String, List<KitchenTicket>>{};
        for (final t in all) {
          if (t.order.status == 'open' && t.ready && !t.served) out.putIfAbsent(t.order.id, () => []).add(t);
        }
        return out;
      });
}
