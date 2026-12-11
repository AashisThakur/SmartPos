import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../printing/receipt.dart';
import '../services/pos_service.dart';
import 'settle_dialog.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/pin_pad.dart';

(DateTime, DateTime) rangeFor(String preset) {
  final n = DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final tomorrow = DateTime(n.year, n.month, n.day + 1);
  return switch (preset) {
    'yesterday' => (DateTime(n.year, n.month, n.day - 1), today),
    'last_7' => (DateTime(n.year, n.month, n.day - 6), tomorrow),
    'last_30' => (DateTime(n.year, n.month, n.day - 29), tomorrow),
    _ => (today, tomorrow),
  };
}

class PresetChips extends StatelessWidget {
  const PresetChips({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) => Segmented<String>(
        value: value,
        options: {for (final k in const ['today', 'yesterday', 'last_7', 'last_30']) k: context.s.t(k)},
        onChanged: onChanged,
      );
}

class BillsScreen extends StatefulWidget {
  const BillsScreen({super.key});
  @override
  State<BillsScreen> createState() => _BillsScreenState();
}

class _BillsScreenState extends State<BillsScreen> {
  String _preset = 'today';
  String _q = '';
  Bill? _selected;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final (from, to) = rangeFor(_preset);
    return StreamBuilder<Set<String>>(
      stream: app.reports.watchVoidedIds(),
      builder: (context, vSnap) {
        final voided = vSnap.data ?? const <String>{};
        return StreamBuilder<List<Bill>>(
          stream: app.reports.watchBills(from, to),
          builder: (context, snap) {
            var bills = snap.data ?? const <Bill>[];
            if (_q.isNotEmpty) {
              bills = bills
                  .where((b) => b.billNumber.toLowerCase().contains(_q) || b.tableLabel.toLowerCase().contains(_q))
                  .toList();
            }
            final valid = bills.where((b) => !voided.contains(b.id));
            final total = valid.fold<int>(0, (a, b) => a + b.totalPaise);
            final compact = context.compact;
            final sel = compact || _selected == null ? null : bills.where((b) => b.id == _selected!.id).firstOrNull;
            final search = TextField(
              onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
              decoration: const InputDecoration(isDense: true, hintText: 'MRW/…/000123 · T4', prefixIcon: Icon(Icons.search)),
            );
            final presets = PresetChips(value: _preset, onChanged: (v) => setState(() => _preset = v));
            return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(
                child: Padding(
                  padding: compact ? const EdgeInsets.fromLTRB(14, 14, 14, 12) : const EdgeInsets.fromLTRB(28, 22, 20, 20),
                  child: Column(children: [
                    if (compact) ...[
                      SingleChildScrollView(scrollDirection: Axis.horizontal, child: presets),
                      const SizedBox(height: 10),
                      search,
                    ] else
                      Row(children: [presets, const SizedBox(width: 16), Expanded(child: search)]),
                    SizedBox(height: compact ? 10 : 14),
                    Wrap(spacing: 8, runSpacing: 6, children: [
                      Pill('${valid.length} ${s.t('bills_count')}', icon: Icons.receipt_long_outlined),
                      Pill(rupees(total), color: Brand.success, icon: Icons.currency_rupee),
                      if (bills.length != valid.length)
                        Pill('${bills.length - valid.length} ${s.t('voids')}', color: Brand.danger, icon: Icons.block),
                    ]),
                    SizedBox(height: compact ? 10 : 14),
                    Expanded(
                      child: Card(
                        clipBehavior: Clip.antiAlias,
                        child: bills.isEmpty
                            ? EmptyState(icon: Icons.receipt_long_outlined, text: s.t('no_data'))
                            : Column(children: [
                                if (!compact) ...[_header(s), const Divider()],
                                Expanded(
                                  child: ListView.separated(
                                    itemCount: bills.length,
                                    separatorBuilder: (_, _) => const Divider(),
                                    itemBuilder: (_, i) => _BillRow(
                                      bill: bills[i],
                                      voided: voided.contains(bills[i].id),
                                      selected: sel?.id == bills[i].id,
                                      compact: compact,
                                      onTap: () => compact ? _openPage(bills[i]) : setState(() => _selected = bills[i]),
                                    ),
                                  ),
                                ),
                              ]),
                      ),
                    ),
                  ]),
                ),
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: sel == null ? 0 : 420,
                decoration: const BoxDecoration(color: Colors.white, border: Border(left: BorderSide(color: Brand.line))),
                child: sel == null
                    ? null
                    : _BillDetail(
                        key: ValueKey(sel.id),
                        bill: sel,
                        voided: voided.contains(sel.id),
                        onClose: () => setState(() => _selected = null),
                      ),
              ),
            ]);
          },
        );
      },
    );
  }

  /// Phone: the bill opens as its own page.
  void _openPage(Bill bill) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: Text(bill.billNumber), backgroundColor: Colors.white, surfaceTintColor: Colors.white),
        backgroundColor: Colors.white,
        body: SafeArea(
          top: false,
          child: StreamBuilder<Set<String>>(
            stream: ctx.app.reports.watchVoidedIds(),
            builder: (ctx, v) => _BillDetail(
              key: ValueKey(bill.id),
              bill: bill,
              voided: v.data?.contains(bill.id) ?? false,
              onClose: () => Navigator.pop(ctx),
              showHeader: false,
            ),
          ),
        ),
      ),
    ));
  }

  Widget _header(dynamic s) {
    const st = TextStyle(color: Brand.muted, fontWeight: FontWeight.w700, fontSize: 12.5, letterSpacing: 0.4);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(children: [
        Expanded(flex: 4, child: Text(context.s.t('bill_no').toUpperCase(), style: st)),
        Expanded(flex: 3, child: Text(context.s.t('date').toUpperCase(), style: st)),
        Expanded(flex: 2, child: Text(context.s.t('table').toUpperCase(), style: st)),
        Expanded(flex: 2, child: Text(context.s.t('discount').toUpperCase(), style: st)),
        Expanded(flex: 3, child: Text(context.s.t('total').toUpperCase(), style: st, textAlign: TextAlign.right)),
      ]),
    );
  }
}

class _BillRow extends StatelessWidget {
  const _BillRow({required this.bill, required this.voided, required this.selected, required this.onTap, this.compact = false});
  final Bill bill;
  final bool voided;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final strike = voided ? const TextStyle(decoration: TextDecoration.lineThrough, color: Brand.muted) : null;
    final where = bill.orderType == 'takeaway' ? context.s.t('takeaway') : bill.tableLabel;
    if (compact) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(bill.billNumber,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700).merge(strike)),
                const SizedBox(height: 2),
                Text('${DateFormat('dd MMM, hh:mm a').format(bill.createdAt.toLocal())} · $where',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
              ]),
            ),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(rupees(bill.totalPaise), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15).merge(strike)),
              if (voided)
                Pill(context.s.t('voided'), color: Brand.danger)
              else if (bill.discountPaise > 0)
                Pill('-${rupees(bill.discountPaise, decimals: false)}', color: Brand.success),
            ]),
            const Icon(Icons.chevron_right, color: Brand.muted),
          ]),
        ),
      );
    }
    return Material(
      color: selected ? Brand.saffronSoft.withValues(alpha: 0.6) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(children: [
            Expanded(
              flex: 4,
              child: Row(children: [
                Text(bill.billNumber, style: const TextStyle(fontWeight: FontWeight.w700).merge(strike)),
                if (voided) ...[const SizedBox(width: 8), Pill(context.s.t('voided'), color: Brand.danger)],
              ]),
            ),
            Expanded(flex: 3, child: Text(DateFormat('dd MMM, hh:mm a').format(bill.createdAt.toLocal()), style: strike)),
            Expanded(
              flex: 2,
              child: Text(bill.orderType == 'takeaway' ? context.s.t('takeaway') : bill.tableLabel, style: strike),
            ),
            Expanded(
              flex: 2,
              child: bill.discountPaise > 0
                  ? Align(alignment: Alignment.centerLeft, child: Pill('-${rupees(bill.discountPaise, decimals: false)}', color: Brand.success))
                  : const Text('—', style: TextStyle(color: Brand.muted)),
            ),
            Expanded(
              flex: 3,
              child: Text(rupees(bill.totalPaise),
                  textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15).merge(strike)),
            ),
          ]),
        ),
      ),
    );
  }
}

class _BillDetail extends StatefulWidget {
  const _BillDetail({super.key, required this.bill, required this.voided, required this.onClose, this.showHeader = true});
  final Bill bill;
  final bool voided;
  final VoidCallback onClose;
  final bool showHeader;
  @override
  State<_BillDetail> createState() => _BillDetailState();
}

class _BillDetailState extends State<_BillDetail> {
  List<RLine>? _lines;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(covariant _BillDetail old) {
    super.didUpdateWidget(old);
    if (old.voided != widget.voided) _load();
  }

  Future<void> _load() async {
    final app = context.app;
    final db = app.db;
    final b = widget.bill;
    final lines = await (db.select(db.billLines)..where((l) => l.billId.equals(b.id))).get();
    final pay = await (db.select(db.payments)..where((p) => p.billId.equals(b.id))).getSingleOrNull();
    final v = await (db.select(db.voids)..where((x) => x.billId.equals(b.id))).getSingleOrNull();
    final u = await (db.select(db.users)..where((x) => x.id.equals(b.createdBy))).getSingleOrNull();
    final o = await app.pos.outlet();
    final brand = await app.pos.brandName();
    if (!mounted) return;
    setState(() => _lines = billReceipt(
        outlet: o, bill: b, lines: lines, payment: pay, cashierName: u?.name ?? '', brand: brand, voided: v, width: app.paperWidth));
  }

  Future<void> _void() async {
    final app = context.app;
    final s = context.s;
    final approver = await requestManagerApproval(context, title: s.t('void_bill'));
    if (approver == null || !mounted) return;
    final reason = await askReason(context,
        title: '${s.t('void_bill')} ${widget.bill.billNumber}',
        label: s.t('void_reason'),
        quick: const ['Guest cancelled order', 'Wrong table billed', 'Duplicate bill']);
    if (reason == null || !mounted) return;
    try {
      await app.pos.voidBill(widget.bill, app.user!, approver, reason);
      if (mounted) context.toast(s.f('bill_voided', {'no': widget.bill.billNumber}));
    } on PosException catch (e) {
      if (mounted) context.toast(s.t(e.code), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final app = context.app;
    return Column(children: [
      if (widget.showHeader)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
          child: Row(children: [
            Expanded(child: Text(widget.bill.billNumber, style: Theme.of(context).textTheme.titleMedium)),
            IconButton(onPressed: widget.onClose, icon: const Icon(Icons.close)),
          ]),
        ),
      Expanded(
        child: Container(
          color: Brand.sand,
          alignment: Alignment.topCenter,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(context.compact ? 12 : 20),
            child: _lines == null ? const CircularProgressIndicator() : ReceiptPreview(_lines!, width: app.paperWidth),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => showReceiptDialog(context, widget.bill, duplicate: true),
              icon: const Icon(Icons.print_outlined),
              label: Text(s.t('reprint')),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: Brand.danger),
              onPressed: widget.voided || !Perms.canBill(app.user!.role) ? null : _void,
              icon: const Icon(Icons.block),
              label: Text(widget.voided ? s.t('voided') : s.t('void')),
            ),
          ),
        ]),
      ),
    ]);
  }
}
