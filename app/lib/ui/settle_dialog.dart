import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import '../core/bill_math.dart';
import '../core/format.dart';
import '../data/db.dart';
import '../printing/receipt.dart';
import '../services/online_orders.dart';
import '../services/pos_service.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/pin_pad.dart';

class SettleDialog extends StatefulWidget {
  const SettleDialog({super.key, required this.order});
  final PosOrder order;
  @override
  State<SettleDialog> createState() => _SettleDialogState();
}

class _SettleDialogState extends State<SettleDialog> {
  List<OrderLine> _lines = [];
  DiscountKind _kind = DiscountKind.none;
  final _discount = TextEditingController();
  final _reason = TextEditingController();
  final _cash = TextEditingController();
  String _method = 'upi';
  User? _approver;
  bool _saving = false;

  /// Set when this is a Zomato/Swiggy order already paid on the app.
  OnlineOrder? _online;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final online = context.app.sync.onlineForOrder(widget.order.id);
      if (online != null && online.paidOnline) {
        setState(() {
          _online = online;
          _method = 'online';
        });
      }
      final l = await context.app.pos.activeLines(widget.order.id);
      if (mounted) setState(() => _lines = l);
    });
  }

  int get _discountValue {
    final t = _discount.text.trim();
    if (_kind == DiscountKind.percent) {
      final v = double.tryParse(t) ?? 0;
      return (v * 100).round().clamp(0, 10000);
    }
    if (_kind == DiscountKind.flat) return parseRupees(t) ?? 0;
    return 0;
  }

  BillCalc get _calc => computeBill(context.app.pos.billInputs(_lines), discountKind: _kind, discountValue: _discountValue);

  Future<void> _settle() async {
    final app = context.app;
    final calc = _calc;
    if (calc.discountPaise > 0) {
      if (_reason.text.trim().isEmpty) {
        context.toast(context.s.t('discount_reason'), error: true);
        return;
      }
      _approver ??= await requestManagerApproval(context);
      if (_approver == null) return;
    }
    setState(() => _saving = true);
    try {
      final res = await app.pos.settle(
        widget.order,
        app.user!,
        discountKind: _kind,
        discountValue: _discountValue,
        discountReason: _reason.text,
        approver: _approver,
        method: _method,
      );
      if (mounted) Navigator.of(context).pop(res);
    } on PosException catch (e) {
      if (mounted) context.toast('${context.s.t(e.code)} ${e.detail}', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final calc = _calc;
    return context.compact ? _phone(calc) : _wide(calc);
  }

  List<Widget> _itemRows(BillCalc calc) => [
        for (final l in calc.lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              SizedBox(width: 34, child: Text('${l.input.qty}×', style: const TextStyle(color: Brand.muted))),
              Expanded(child: Text(l.input.name, style: const TextStyle(fontWeight: FontWeight.w600))),
              Text(rupees(l.grossPaise)),
            ]),
          ),
      ];

  List<Widget> _totals(BillCalc calc, {double totalSize = 30}) {
    final s = context.s;
    return [
      _row(s.t('subtotal'), rupees(calc.subtotalPaise)),
      if (calc.discountPaise > 0) _row(s.t('discount'), '-${rupees(calc.discountPaise)}', color: Brand.success),
      if (calc.discountPaise > 0) _row(s.t('taxable'), rupees(calc.taxablePaise)),
      _row(s.t('cgst'), rupees(calc.cgstPaise)),
      _row(s.t('sgst'), rupees(calc.sgstPaise)),
      if (calc.roundOffPaise != 0) _row(s.t('round_off'), rupees(calc.roundOffPaise)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: Text(s.t('grand_total'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        Text(rupees(calc.totalPaise),
            style: TextStyle(fontSize: totalSize, fontWeight: FontWeight.w900, color: Brand.maroon, letterSpacing: -0.6)),
      ]),
    ];
  }

  List<Widget> _discountSection() {
    final s = context.s;
    return [
      Row(children: [
        Text(s.t('discount'), style: Theme.of(context).textTheme.titleMedium),
        const Spacer(),
        if (_approver != null)
          Flexible(child: Pill(s.f('approved_by', {'name': _approver!.name}), color: Brand.success, icon: Icons.verified)),
      ]),
      const SizedBox(height: 10),
      Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Segmented<DiscountKind>(
          value: _kind,
          options: {
            DiscountKind.none: s.t('no_discount'),
            DiscountKind.percent: s.t('percent'),
            DiscountKind.flat: s.t('flat'),
          },
          onChanged: (k) => setState(() {
            _kind = k;
            _discount.clear();
          }),
        ),
        if (_kind != DiscountKind.none)
          SizedBox(
            width: 120,
            child: TextField(
              key: const Key('discount_value'),
              controller: _discount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                suffixText: _kind == DiscountKind.percent ? '%' : null,
                prefixText: _kind == DiscountKind.flat ? '₹ ' : null,
              ),
            ),
          ),
      ]),
      if (_kind == DiscountKind.percent) ...[
        const SizedBox(height: 10),
        Wrap(spacing: 8, children: [
          for (final p in [5, 10, 15, 20])
            ActionChip(label: Text('$p%'), onPressed: () => setState(() => _discount.text = '$p')),
        ]),
      ],
      if (_kind != DiscountKind.none) ...[
        const SizedBox(height: 12),
        TextField(
          controller: _reason,
          decoration: InputDecoration(labelText: s.t('discount_reason'), prefixIcon: const Icon(Icons.edit_note)),
        ),
        const SizedBox(height: 6),
        Row(children: [
          const Icon(Icons.lock_outline, size: 15, color: Brand.muted),
          const SizedBox(width: 6),
          Expanded(child: Text(s.t('manager_pin_hint'), style: const TextStyle(color: Brand.muted, fontSize: 12.5))),
        ]),
      ],
    ];
  }

  Widget _methodCards() {
    final methods = [
      if (_online != null) ('online', Icons.cloud_done_outlined),
      ('upi', Icons.qr_code_2),
      ('cash', Icons.payments_outlined),
      ('card', Icons.credit_card),
    ];
    return Row(children: [
        for (final (i, m) in methods.indexed)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: i < methods.length - 1 ? 10 : 0),
              child: _MethodCard(
                label: m.$1 == 'online' ? _online!.channelName : context.s.t(m.$1),
                icon: m.$2,
                selected: _method == m.$1,
                onTap: () => setState(() => _method = m.$1),
              ),
            ),
          ),
      ]);
  }

  Widget _settleButton(BillCalc calc) => FilledButton.icon(
        key: const Key('settle'),
        onPressed: _saving || _lines.isEmpty ? null : _settle,
        icon: _saving
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : const Icon(Icons.print_outlined),
        label: Text('${context.s.t('settle')} · ${rupees(calc.totalPaise, decimals: false)}'),
      );

  /// Phone: one scrolling page, the settle button always in reach.
  Widget _phone(BillCalc calc) {
    final s = context.s;
    return Dialog.fullscreen(
      backgroundColor: Colors.white,
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 16, 0),
            child: Row(children: [
              IconButton(
                  onPressed: _saving ? null : () => Navigator.pop(context), icon: const Icon(Icons.close), tooltip: s.t('cancel')),
              Text(s.t('bill'), style: Theme.of(context).textTheme.titleLarge),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 20), children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: Brand.sand, borderRadius: BorderRadius.circular(16)),
                child: Column(children: [
                  ..._itemRows(calc),
                  const Divider(height: 20),
                  ..._totals(calc, totalSize: 26),
                ]),
              ),
              const SizedBox(height: 20),
              ..._discountSection(),
              const SizedBox(height: 22),
              Text(s.t('payment_method'), style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 10),
              _methodCards(),
              const SizedBox(height: 16),
              _methodDetail(calc.totalPaise),
            ]),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: Brand.line))),
            child: SizedBox(width: double.infinity, child: _settleButton(calc)),
          ),
        ]),
      ),
    );
  }

  Widget _wide(BillCalc calc) {
    final s = context.s;
    return Dialog(
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 700),
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // ---------------------------------------------- summary
          Container(
            width: 380,
            decoration: const BoxDecoration(
              color: Brand.sand,
              borderRadius: BorderRadius.horizontal(left: Radius.circular(24)),
            ),
            padding: const EdgeInsets.all(26),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.t('bill'), style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 14),
              Expanded(child: ListView(children: _itemRows(calc))),
              const Divider(height: 24),
              ..._totals(calc),
            ]),
          ),
          // ---------------------------------------------- controls
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(26),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ..._discountSection(),
                const SizedBox(height: 22),
                Text(s.t('payment_method'), style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 10),
                _methodCards(),
                const SizedBox(height: 16),
                Expanded(child: _methodDetail(calc.totalPaise)),
                Row(children: [
                  TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(s.t('cancel'))),
                  const Spacer(),
                  SizedBox(width: 280, child: _settleButton(calc)),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _methodDetail(int total) {
    final s = context.s;
    if (_method == 'online' && _online != null) {
      return Row(children: [
        const Icon(Icons.cloud_done_outlined, color: Brand.success, size: 30),
        const SizedBox(width: 12),
        Expanded(
          child: Text(s.f('online_paid_on', {'app': _online!.channelName, 'ref': _online!.externalId}),
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ]);
    }
    if (_method == 'cash') {
      final received = parseRupees(_cash.text) ?? 0;
      final change = received - total;
      final quick = <int>{total, ((total + 9999) ~/ 10000) * 10000, 50000, 200000}.where((v) => v >= total).toList()..sort();
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: TextField(
              controller: _cash,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: s.t('cash_received'), prefixText: '₹ '),
            ),
            ),
          ),
          const SizedBox(width: 20),
          if (received > 0)
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.t('change_due'), style: const TextStyle(color: Brand.muted)),
              Text(change >= 0 ? rupees(change) : '—',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: change >= 0 ? Brand.success : Brand.danger)),
            ]),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, children: [
          for (final q in quick.take(4))
            ActionChip(
              label: Text(rupees(q, decimals: false)),
              onPressed: () => setState(() => _cash.text = (q / 100).toStringAsFixed(q % 100 == 0 ? 0 : 2)),
            ),
        ]),
      ]);
    }
    if (_method == 'upi') {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(border: Border.all(color: Brand.line), borderRadius: BorderRadius.circular(14)),
          child: SizedBox(width: context.compact ? 104 : 128, height: context.compact ? 104 : 128, child: CustomPaint(painter: _QrLikePainter('upi:${widget.order.id}:$total'))),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(rupees(total), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Brand.maroon)),
            const SizedBox(height: 6),
            const Text('Guest scans with any UPI app.', style: TextStyle(color: Brand.muted)),
            const SizedBox(height: 10),
            const Pill('Demo QR · Razorpay/Cashfree in M6', color: Brand.saffron, icon: Icons.info_outline),
          ]),
        ),
      ]);
    }
    return const Row(children: [
      Icon(Icons.contactless_outlined, color: Brand.muted),
      SizedBox(width: 10),
      Expanded(child: Text('Swipe or tap on the card machine, then settle.', style: TextStyle(color: Brand.muted))),
    ]);
  }

  Widget _row(String l, String r, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.5),
        child: Row(children: [
          Text(l, style: const TextStyle(color: Brand.muted)),
          const Spacer(),
          Text(r, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
        ]),
      );
}

class _MethodCard extends StatelessWidget {
  const _MethodCard({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: selected ? Brand.maroon : Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            height: 76,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: selected ? Brand.maroon : Brand.line, width: 1.4),
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, color: selected ? Colors.white : Brand.maroon, size: 26),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontWeight: FontWeight.w800, color: selected ? Colors.white : Brand.ink)),
            ]),
          ),
        ),
      );
}

/// Placeholder QR-style pattern for the demo (not a scannable code).
class _QrLikePainter extends CustomPainter {
  _QrLikePainter(this.data);
  final String data;
  @override
  void paint(Canvas canvas, Size size) {
    const n = 25;
    final cell = size.width / n;
    final bits = <int>[];
    var h = sha256.convert(utf8.encode(data)).bytes;
    while (bits.length < n * n) {
      for (final b in h) {
        for (var i = 0; i < 8; i++) {
          bits.add((b >> i) & 1);
        }
      }
      h = sha256.convert(h).bytes;
    }
    final p = Paint()..color = Brand.ink;
    bool finder(int x, int y) {
      for (final (fx, fy) in const [(0, 0), (n - 7, 0), (0, n - 7)]) {
        if (x >= fx && x < fx + 7 && y >= fy && y < fy + 7) return true;
      }
      return false;
    }

    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (finder(x, y)) continue;
        if (bits[y * n + x] == 1) canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), p);
      }
    }
    for (final (fx, fy) in const [(0, 0), (n - 7, 0), (0, n - 7)]) {
      final o = Offset(fx * cell, fy * cell);
      canvas.drawRect(o & Size(cell * 7, cell * 7), p);
      canvas.drawRect((o + Offset(cell, cell)) & Size(cell * 5, cell * 5), Paint()..color = Colors.white);
      canvas.drawRect((o + Offset(cell * 2, cell * 2)) & Size(cell * 3, cell * 3), p);
    }
  }

  @override
  bool shouldRepaint(covariant _QrLikePainter old) => old.data != data;
}

/// Shows the thermal-style receipt for a bill, with print/reprint.
Future<void> showReceiptDialog(BuildContext context, Bill bill, {bool autoPrint = false, bool duplicate = false}) async {
  final app = context.app;
  final db = app.db;
  final lines = await (db.select(db.billLines)..where((l) => l.billId.equals(bill.id))).get();
  final pay = await (db.select(db.payments)..where((p) => p.billId.equals(bill.id))).getSingleOrNull();
  final v = await (db.select(db.voids)..where((x) => x.billId.equals(bill.id))).getSingleOrNull();
  final cashier = await (db.select(db.users)..where((u) => u.id.equals(bill.createdBy))).getSingleOrNull();
  final outlet = await app.pos.outlet();
  final rl = billReceipt(
    outlet: outlet,
    bill: bill,
    lines: lines,
    payment: pay,
    cashierName: cashier?.name ?? '',
    brand: await app.pos.brandName(),
    voided: v,
    width: app.paperWidth,
    duplicate: duplicate,
  );
  final title = bill.billNumber.replaceAll('/', '-');
  if (autoPrint && app.autoPrints && context.mounted) await printAndTell(context, rl, auto: true, title: title);
  if (!context.mounted) return;
  await showDialog(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Brand.sand,
      insetPadding: ctx.compact ? const EdgeInsets.all(12) : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      child: Padding(
        padding: EdgeInsets.all(ctx.compact ? 14 : 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.check_circle, color: Brand.success),
            const SizedBox(width: 8),
            Flexible(
                child: Text(ctx.s.f('bill_saved', {'no': bill.billNumber}), style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 16),
          Flexible(child: SingleChildScrollView(child: ReceiptPreview(rl, width: app.paperWidth))),
          const SizedBox(height: 18),
          Row(mainAxisSize: MainAxisSize.min, children: [
            OutlinedButton.icon(
                key: const Key('print_receipt'),
                onPressed: () => printAndTell(ctx, rl, title: title),
                icon: const Icon(Icons.print_outlined),
                label: Text(ctx.s.t('print'))),
            const SizedBox(width: 12),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.s.t('close'))),
          ]),
        ]),
      ),
    ),
  );
}
