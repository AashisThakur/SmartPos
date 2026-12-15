import 'package:drift/drift.dart';

import '../data/db.dart';

class DayPoint {
  DayPoint(this.day, this.salesPaise, this.bills);
  final DateTime day;
  int salesPaise;
  int bills;
}

class NamedStat {
  NamedStat(this.name, {this.color});
  final String name;
  final String? color;
  int qty = 0;
  int count = 0;
  int paise = 0;
}

class VoidRow {
  VoidRow(this.bill, this.v, this.approver, this.voidedBy);
  final Bill bill;
  final BillVoid v;
  final String approver;
  final String voidedBy;
}

class SalesSummary {
  int netSalesPaise = 0; // total of valid bills incl. GST
  int grossPaise = 0; // subtotal before discount
  int discountPaise = 0;
  int taxablePaise = 0;
  int cgstPaise = 0;
  int sgstPaise = 0;
  int roundOffPaise = 0;
  int bills = 0;
  int covers = 0;
  int voidCount = 0;
  int voidPaise = 0;
  int discountedBills = 0;
  String? firstBill;
  String? lastBill;
  final List<DayPoint> daily = [];
  final List<int> hourly = List.filled(24, 0);
  final Map<String, int> payments = {'cash': 0, 'upi': 0, 'card': 0, 'online': 0};
  final Map<String, int> paymentCounts = {'cash': 0, 'upi': 0, 'card': 0, 'online': 0};
  List<NamedStat> topItems = [];
  List<NamedStat> staff = [];
  List<NamedStat> categories = [];
  final List<VoidRow> voids = [];
  final List<Bill> discounted = [];

  int get avgBillPaise => bills == 0 ? 0 : netSalesPaise ~/ bills;
  int get taxPaise => cgstPaise + sgstPaise;
  bool get isEmpty => bills == 0 && voidCount == 0;
}

/// Computes every dashboard and day-end number from the local database.
/// Voided bills are excluded from sales and reported separately.
class ReportService {
  ReportService(this.db);
  final AppDatabase db;

  Future<SalesSummary> summary(DateTime fromLocal, DateTime toLocalExclusive) async {
    final from = fromLocal.toUtc();
    final to = toLocalExclusive.toUtc();
    final s = SalesSummary();

    final users = {for (final u in await db.select(db.users).get()) u.id: u.name};

    final q = db.select(db.bills).join([
      leftOuterJoin(db.voids, db.voids.billId.equalsExp(db.bills.id)),
      leftOuterJoin(db.orders, db.orders.id.equalsExp(db.bills.orderId)),
      leftOuterJoin(db.payments, db.payments.billId.equalsExp(db.bills.id)),
    ])
      ..where(db.bills.createdAt.isBiggerOrEqualValue(from) & db.bills.createdAt.isSmallerThanValue(to))
      ..orderBy([OrderingTerm.asc(db.bills.createdAt)]);
    final rows = await q.get();

    // one bucket per calendar day in range
    for (var d = DateTime(fromLocal.year, fromLocal.month, fromLocal.day);
        d.isBefore(toLocalExclusive);
        d = DateTime(d.year, d.month, d.day + 1)) {
      s.daily.add(DayPoint(d, 0, 0));
    }
    final staff = <String, NamedStat>{};
    final voided = <String>{};
    for (final r in rows) {
      final b = r.readTable(db.bills);
      final v = r.readTableOrNull(db.voids);
      final o = r.readTableOrNull(db.orders);
      final p = r.readTableOrNull(db.payments);
      s.firstBill ??= b.billNumber;
      s.lastBill = b.billNumber;
      if (v != null) {
        voided.add(b.id);
        s.voidCount++;
        s.voidPaise += b.totalPaise;
        s.voids.add(VoidRow(b, v, users[v.approvedBy] ?? '?', users[v.voidedBy] ?? '?'));
        continue;
      }
      s.bills++;
      s.netSalesPaise += b.totalPaise;
      s.grossPaise += b.subtotalPaise;
      s.discountPaise += b.discountPaise;
      s.taxablePaise += b.taxablePaise;
      s.cgstPaise += b.cgstPaise;
      s.sgstPaise += b.sgstPaise;
      s.roundOffPaise += b.roundOffPaise;
      if (b.discountPaise > 0) {
        s.discountedBills++;
        s.discounted.add(b);
      }
      s.covers += o?.covers ?? 0;
      final local = b.createdAt.toLocal();
      s.hourly[local.hour] += b.totalPaise;
      final dayIdx = DateTime(local.year, local.month, local.day)
          .difference(DateTime(fromLocal.year, fromLocal.month, fromLocal.day))
          .inDays;
      if (dayIdx >= 0 && dayIdx < s.daily.length) {
        s.daily[dayIdx].salesPaise += b.totalPaise;
        s.daily[dayIdx].bills++;
      }
      if (p != null) {
        s.payments[p.method] = (s.payments[p.method] ?? 0) + p.amountPaise;
        s.paymentCounts[p.method] = (s.paymentCounts[p.method] ?? 0) + 1;
      }
      final st = staff.putIfAbsent(b.createdBy, () => NamedStat(users[b.createdBy] ?? '?'));
      st.count++;
      st.paise += b.totalPaise;
    }
    s.staff = staff.values.toList()..sort((a, b) => b.paise.compareTo(a.paise));

    // item and category stats from bill lines
    final lq = db.select(db.billLines).join([
      innerJoin(db.bills, db.bills.id.equalsExp(db.billLines.billId)),
      leftOuterJoin(db.items, db.items.id.equalsExp(db.billLines.itemId)),
      leftOuterJoin(db.categories, db.categories.id.equalsExp(db.items.categoryId)),
    ])
      ..where(db.bills.createdAt.isBiggerOrEqualValue(from) & db.bills.createdAt.isSmallerThanValue(to));
    final items = <String, NamedStat>{};
    final cats = <String, NamedStat>{};
    for (final r in await lq.get()) {
      final l = r.readTable(db.billLines);
      if (voided.contains(l.billId)) continue;
      final it = items.putIfAbsent(l.itemId, () => NamedStat(l.itemName));
      it.qty += l.qty;
      it.paise += l.taxablePaise;
      final c = r.readTableOrNull(db.categories);
      final cs = cats.putIfAbsent(c?.id ?? '-', () => NamedStat(c?.name ?? 'Other', color: c?.color));
      cs.qty += l.qty;
      cs.paise += l.taxablePaise;
    }
    s.topItems = items.values.toList()..sort((a, b) => b.paise.compareTo(a.paise));
    s.categories = cats.values.toList()..sort((a, b) => b.paise.compareTo(a.paise));
    return s;
  }

  Future<SalesSummary> day(DateTime localDay) {
    final start = DateTime(localDay.year, localDay.month, localDay.day);
    return summary(start, DateTime(start.year, start.month, start.day + 1));
  }

  Stream<List<Bill>> watchBills(DateTime fromLocal, DateTime toLocalExclusive) =>
      (db.select(db.bills)
            ..where((b) =>
                b.createdAt.isBiggerOrEqualValue(fromLocal.toUtc()) &
                b.createdAt.isSmallerThanValue(toLocalExclusive.toUtc()))
            ..orderBy([(b) => OrderingTerm.desc(b.createdAt)]))
          .watch();

  Stream<Set<String>> watchVoidedIds() =>
      db.select(db.voids).watch().map((v) => v.map((e) => e.billId).toSet());
}
