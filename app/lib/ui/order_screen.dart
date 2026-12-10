import 'package:flutter/material.dart';

import '../core/bill_math.dart';
import '../core/format.dart';
import '../data/db.dart';
import '../printing/receipt.dart';
import '../services/pos_service.dart';
import 'settle_dialog.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/pin_pad.dart';

class OrderScreen extends StatefulWidget {
  const OrderScreen({super.key, this.table, this.existing});
  final DiningTable? table;
  final PosOrder? existing;
  @override
  State<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends State<OrderScreen> {
  PosOrder? _order;
  String? _categoryId;
  String _query = '';
  bool _busy = false;
  late int _covers;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _order = widget.existing;
    _covers = widget.existing?.covers ?? (widget.table == null ? 1 : (widget.table!.seats / 2).ceil());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String get _title {
    if (widget.table != null) return '${context.s.t('table')} ${widget.table!.name}';
    return context.s.t('takeaway');
  }

  Future<PosOrder> _ensureOrder() async {
    if (_order != null) return _order!;
    final app = context.app;
    final o = await app.pos.openOrder(
      tableId: widget.table?.id,
      orderType: widget.table == null ? 'takeaway' : 'dine_in',
      covers: _covers,
      by: app.user!,
    );
    setState(() => _order = o);
    return o;
  }

  Future<void> _add(MenuItem item) async {
    final app = context.app;
    final o = await _ensureOrder();
    await app.pos.addItem(o, item, app.user!);
  }

  Future<void> _guard(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
    } on PosException catch (e) {
      if (mounted) context.toast(context.s.t(e.code) == e.code ? '${e.code} ${e.detail}' : context.s.t(e.code), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendKot() => _guard(() async {
        if (_order == null) return;
        final app = context.app;
        final t = await app.pos.sendKot(_order!, app.user!);
        if (!mounted) return;
        if (t == null) {
          context.toast(context.s.t('nothing_to_send'));
          return;
        }
        final lines = kotTicket(
            kotNo: t.kot.kotNo,
            tableLabel: t.tableLabel,
            orderType: t.orderType,
            at: t.kot.createdAt,
            byName: app.user!.name,
            lines: t.lines,
            width: app.paperWidth);
        var printed = false;
        try {
          printed = await app.printLines(lines);
        } catch (_) {}
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          width: 460,
          content: Text('${context.s.f('kot_sent', {'n': t.kot.kotNo})}${printed ? ' 🖨' : ''}'),
          action: SnackBarAction(
            label: context.s.t('kot'),
            textColor: Brand.saffron,
            onPressed: () => showDialog(
              context: context,
              builder: (_) => Dialog(
                backgroundColor: Brand.sand,
                child: Padding(padding: const EdgeInsets.all(24), child: ReceiptPreview(lines, width: app.paperWidth)),
              ),
            ),
          ),
        ));
      });

  Future<void> _bill() async {
    if (_order == null) return;
    final res = await showDialog<BillResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SettleDialog(order: _order!),
    );
    if (res != null && mounted) {
      await showReceiptDialog(context, res.bill, autoPrint: true);
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _cancelSent(OrderLine l) async {
    final app = context.app;
    final approver = await requestManagerApproval(context);
    if (approver == null || !mounted) return;
    final reason = await askReason(context,
        title: '${context.s.t('cancel_item')}: ${l.itemName}',
        label: context.s.t('void_reason'),
        quick: const ['Guest changed mind', 'Out of stock', 'Wrong item punched']);
    if (reason == null) return;
    await _guard(() => app.pos.cancelSentLine(l, app.user!, approver, reason));
  }

  Future<bool> _leave() async {
    if (_order != null) await context.app.pos.cancelEmptyOrder(_order!);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          toolbarHeight: 72,
          titleSpacing: 8,
          title: Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(color: Brand.maroon, borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Icon(widget.table == null ? Icons.shopping_bag_outlined : Icons.table_restaurant, color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Text(_title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              ]),
            ),
            if (widget.table != null) ...[
              const SizedBox(width: 12),
              Text(widget.table!.area, style: const TextStyle(color: Brand.muted, fontSize: 15)),
            ],
            const Spacer(),
            if (widget.table != null) _coversStepper(),
          ]),
          bottom: const PreferredSize(preferredSize: Size.fromHeight(1), child: Divider()),
        ),
        body: Row(children: [
          SizedBox(width: 210, child: _categoryRail()),
          const VerticalDivider(width: 1),
          Expanded(child: _itemsPane(app.lang)),
          Container(
            width: 390,
            decoration: const BoxDecoration(color: Colors.white, border: Border(left: BorderSide(color: Brand.line))),
            child: _cart(),
          ),
        ]),
      ),
    );
  }

  Widget _coversStepper() => Row(children: [
        const Icon(Icons.people_alt_outlined, color: Brand.muted),
        const SizedBox(width: 6),
        Text(context.s.t('covers'), style: const TextStyle(color: Brand.muted, fontSize: 15)),
        IconButton(
          onPressed: _covers <= 1 ? null : () => _setCovers(_covers - 1),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        Text('$_covers', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        IconButton(onPressed: () => _setCovers(_covers + 1), icon: const Icon(Icons.add_circle_outline)),
      ]);

  Future<void> _setCovers(int n) async {
    setState(() => _covers = n);
    if (_order != null) await context.app.pos.setCovers(_order!.id, n);
  }

  Widget _categoryRail() {
    final app = context.app;
    return StreamBuilder<List<Category>>(
      stream: app.pos.watchCategories(),
      builder: (context, snap) {
        final cats = snap.data ?? const [];
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            _CatTile(
              label: context.s.t('all'),
              color: Brand.ink,
              selected: _categoryId == null,
              onTap: () => setState(() => _categoryId = null),
            ),
            for (final c in cats)
              _CatTile(
                label: app.lang == 'hi' && c.nameHi.isNotEmpty ? c.nameHi : c.name,
                color: Brand.hex(c.color),
                selected: _categoryId == c.id,
                onTap: () => setState(() => _categoryId = c.id),
              ),
          ],
        );
      },
    );
  }

  Widget _itemsPane(String lang) {
    final app = context.app;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          decoration: InputDecoration(
            hintText: context.s.t('search_items'),
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() {
                          _search.clear();
                          _query = '';
                        })),
          ),
        ),
      ),
      Expanded(
        child: StreamBuilder<List<Category>>(
          stream: app.pos.watchCategories(),
          builder: (context, cSnap) {
            final colors = {for (final c in cSnap.data ?? const <Category>[]) c.id: Brand.hex(c.color)};
            final catOrder = {for (final c in cSnap.data ?? const <Category>[]) c.id: c.sortOrder};
            return StreamBuilder<List<MenuItem>>(
              stream: app.pos.watchItems(),
              builder: (context, snap) => StreamBuilder<List<OrderLine>>(
                stream: _order == null ? Stream.value(const []) : app.pos.watchLines(_order!.id),
                builder: (context, lSnap) {
                  final inCart = <String, int>{};
                  for (final l in (lSnap.data ?? const <OrderLine>[]).where((l) => l.status == 'active')) {
                    inCart[l.itemId] = (inCart[l.itemId] ?? 0) + l.qty;
                  }
                  // dishes in a switched-off category are hidden too
                  var items = [...?snap.data?.where((i) => catOrder.containsKey(i.categoryId))]
                    ..sort((a, b) {
                      final c = (catOrder[a.categoryId] ?? 99).compareTo(catOrder[b.categoryId] ?? 99);
                      return c != 0 ? c : a.sortOrder.compareTo(b.sortOrder);
                    });
                  if (_query.isNotEmpty) {
                    items = items.where((i) => i.name.toLowerCase().contains(_query) || i.nameHi.contains(_query)).toList();
                  } else if (_categoryId != null) {
                    items = items.where((i) => i.categoryId == _categoryId).toList();
                  }
                  if (items.isEmpty && _query.isEmpty && _categoryId == null && snap.hasData) {
                    return EmptyState(icon: Icons.restaurant_menu_outlined, text: context.s.t('no_menu_yet'));
                  }
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 210, mainAxisExtent: 124, crossAxisSpacing: 14, mainAxisSpacing: 14),
                    itemCount: items.length,
                    itemBuilder: (_, i) => _ItemCard(
                      item: items[i],
                      lang: lang,
                      color: colors[items[i].categoryId] ?? Brand.maroon,
                      qty: inCart[items[i].id] ?? 0,
                      onTap: () => _guard(() => _add(items[i])),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    ]);
  }

  Widget _cart() {
    final app = context.app;
    final s = context.s;
    if (_order == null) {
      return Column(children: [
        _cartHeader(0),
        Expanded(child: EmptyState(icon: Icons.room_service_outlined, text: s.t('empty_cart'))),
      ]);
    }
    return StreamBuilder<List<OrderLine>>(
      stream: app.pos.watchLines(_order!.id),
      builder: (context, snap) {
        final lines = (snap.data ?? const <OrderLine>[]).where((l) => l.status == 'active').toList();
        final pending = lines.where((l) => l.kotId == null).toList();
        final sent = lines.where((l) => l.kotId != null).toList();
        final calc = computeBill(app.pos.billInputs(lines));
        return Column(children: [
          _cartHeader(calc.itemCount),
          Expanded(
            child: lines.isEmpty
                ? EmptyState(icon: Icons.room_service_outlined, text: s.t('empty_cart'))
                : ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
                    if (pending.isNotEmpty) _groupLabel(s.t('new'), Brand.saffron),
                    for (final l in pending)
                      _LineTile(
                        line: l,
                        onMinus: () => _guard(() => app.pos.changeQty(l, -1)),
                        onPlus: () => _guard(() => app.pos.changeQty(l, 1)),
                      ),
                    if (sent.isNotEmpty) _groupLabel('${s.t('sent')} · ${s.t('kot')}', Brand.success),
                    for (final l in sent) _LineTile(line: l, onCancel: () => _cancelSent(l)),
                  ]),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            decoration: const BoxDecoration(color: Brand.sand, border: Border(top: BorderSide(color: Brand.line))),
            child: Column(children: [
              _sumRow(s.t('subtotal'), rupees(calc.subtotalPaise)),
              _sumRow('${s.t('gst')} (${s.t('cgst')} + ${s.t('sgst')})', rupees(calc.taxPaise)),
              if (calc.roundOffPaise != 0) _sumRow(s.t('round_off'), rupees(calc.roundOffPaise)),
              const SizedBox(height: 6),
              Row(children: [
                Text(s.t('total'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const Spacer(),
                Text(rupees(calc.totalPaise),
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Brand.maroon, letterSpacing: -0.5)),
              ]),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: pending.isEmpty || _busy ? null : _sendKot,
                    icon: const Icon(Icons.soup_kitchen_outlined),
                    label: Text(s.t('send_kot')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: lines.isEmpty || _busy || !Perms.canBill(app.user!.role) ? null : _bill,
                    icon: const Icon(Icons.receipt_long),
                    label: Text(s.t('bill')),
                  ),
                ),
              ]),
            ]),
          ),
        ]);
      },
    );
  }

  Widget _cartHeader(int count) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
        child: Row(children: [
          Text(context.s.t('order'), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(width: 10),
          if (count > 0) Pill('$count ${context.s.t('items')}'),
        ]),
      );

  Widget _groupLabel(String t, Color c) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Text(t.toUpperCase(), style: TextStyle(color: c, fontWeight: FontWeight.w800, fontSize: 11.5, letterSpacing: 1.2)),
        ]),
      );

  Widget _sumRow(String l, String r) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Text(l, style: const TextStyle(color: Brand.muted)),
          const Spacer(),
          Text(r, style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );
}

class _CatTile extends StatelessWidget {
  const _CatTile({required this.label, required this.color, required this.selected, required this.onTap});
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: selected ? color : Colors.white,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: selected ? color : Brand.line),
              ),
              child: Row(children: [
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: selected ? Colors.white : color, shape: BoxShape.circle)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: selected ? Colors.white : Brand.ink, fontSize: 14.5)),
                ),
              ]),
            ),
          ),
        ),
      );
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.item, required this.lang, required this.color, required this.qty, required this.onTap});
  final MenuItem item;
  final String lang;
  final Color color;
  final int qty;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final primary = lang == 'hi' && item.nameHi.isNotEmpty ? item.nameHi : item.name;
    final secondary = lang == 'hi' ? item.name : item.nameHi;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: qty > 0 ? Brand.saffron : Brand.line, width: qty > 0 ? 2 : 1),
          ),
          child: Stack(children: [
            Positioned(
              left: 0,
              top: 14,
              bottom: 14,
              child: Container(
                  width: 4,
                  decoration: BoxDecoration(color: color, borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)))),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  VegMark(item.isVeg),
                  const Spacer(),
                  if (qty > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: Brand.saffron, borderRadius: BorderRadius.circular(999)),
                      child: Text('× $qty', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                    ),
                ]),
                const SizedBox(height: 8),
                Text(primary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, height: 1.2)),
                if (secondary.isNotEmpty)
                  Text(secondary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.muted, fontSize: 12)),
                const Spacer(),
                Text(rupees(item.pricePaise, decimals: false),
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Brand.maroon)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _LineTile extends StatelessWidget {
  const _LineTile({required this.line, this.onMinus, this.onPlus, this.onCancel});
  final OrderLine line;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final sent = line.kotId != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
        decoration: BoxDecoration(
          color: sent ? Brand.sand.withValues(alpha: 0.6) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Brand.line),
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(line.itemName, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text('${rupees(line.unitPricePaise, decimals: false)} × ${line.qty}',
                  style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
            ]),
          ),
          if (!sent) ...[
            _Round(icon: Icons.remove, onTap: onMinus),
            SizedBox(
                width: 30,
                child: Text('${line.qty}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
            _Round(icon: Icons.add, onTap: onPlus, filled: true),
          ] else ...[
            Text('× ${line.qty}', style: const TextStyle(fontWeight: FontWeight.w800)),
            IconButton(
              tooltip: context.s.t('cancel_item'),
              onPressed: onCancel,
              icon: const Icon(Icons.cancel_outlined, color: Brand.muted, size: 20),
            ),
          ],
          SizedBox(
            width: 72,
            child: Text(rupees(line.qty * line.unitPricePaise, decimals: false),
                textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 6),
        ]),
      ),
    );
  }
}

class _Round extends StatelessWidget {
  const _Round({required this.icon, this.onTap, this.filled = false});
  final IconData icon;
  final VoidCallback? onTap;
  final bool filled;
  @override
  Widget build(BuildContext context) => Material(
        color: filled ? Brand.maroon : Colors.white,
        shape: CircleBorder(side: BorderSide(color: filled ? Brand.maroon : Brand.line)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(6), child: Icon(icon, size: 18, color: filled ? Colors.white : Brand.maroon)),
        ),
      );
}
