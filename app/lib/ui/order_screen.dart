import 'package:flutter/material.dart';

import '../core/bill_math.dart';
import '../core/format.dart';
import '../data/db.dart';
import '../printing/receipt.dart';
import '../services/inventory.dart';
import '../services/kitchen.dart';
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
  bool _showCart = false; // phone layout: order shown instead of the menu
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
        final kotNo = t.kot.kotNo;
        final title = 'KOT-$kotNo';
        final printed = await printAndTell(context, lines,
            auto: true, title: title, tellSuccess: false, failMessage: context.s.f('kot_not_printed', {'n': kotNo}));
        if (!mounted || (!printed && app.autoPrints)) return; // the red message with Retry stays
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          width: context.snackWidth,
          content: Text('${context.s.f('kot_sent', {'n': kotNo})}${printed ? ' 🖨' : ''}'),
          action: SnackBarAction(
            label: context.s.t('kot'),
            textColor: Brand.saffron,
            onPressed: () => showDialog(
              context: context,
              builder: (ctx) => Dialog(
                backgroundColor: Brand.sand,
                insetPadding: ctx.compact ? const EdgeInsets.all(12) : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
                child: Padding(
                  padding: EdgeInsets.all(ctx.compact ? 14 : 24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: SingleChildScrollView(child: ReceiptPreview(lines, width: app.paperWidth))),
                    const SizedBox(height: 16),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      OutlinedButton.icon(
                          onPressed: () => printAndTell(ctx, lines, title: title),
                          icon: const Icon(Icons.print_outlined),
                          label: Text(ctx.s.t('print'))),
                      const SizedBox(width: 12),
                      FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.s.t('close'))),
                    ]),
                  ]),
                ),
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
    final compact = context.compact;
    return PopScope(
      canPop: !(compact && _showCart),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _leave();
        } else if (_showCart) {
          setState(() => _showCart = false);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          toolbarHeight: compact ? 56 : 72,
          titleSpacing: compact ? 0 : 8,
          title: Row(children: [
            Flexible(
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: 6),
                decoration: BoxDecoration(color: Brand.maroon, borderRadius: BorderRadius.circular(10)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(widget.table == null ? Icons.shopping_bag_outlined : Icons.table_restaurant, color: Colors.white, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(_title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: compact ? 16 : null)),
                  ),
                ]),
              ),
            ),
            if (widget.table != null && !compact) ...[
              const SizedBox(width: 12),
              Text(widget.table!.area, style: const TextStyle(color: Brand.muted, fontSize: 15)),
            ],
            if (!compact) const Spacer(),
            if (widget.table != null) _coversStepper(compact),
          ]),
          bottom: const PreferredSize(preferredSize: Size.fromHeight(1), child: Divider()),
        ),
        body: compact
            ? (_showCart
                ? Container(color: Colors.white, child: _cart())
                : Column(children: [
                    _categoryChips(),
                    Expanded(child: _itemsPane(app.lang)),
                    _cartBar(),
                  ]))
            : Row(children: [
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

  /// Phone layout: the running total, tapping opens the order.
  Widget _cartBar() {
    final app = context.app;
    final s = context.s;
    return StreamBuilder<List<OrderLine>>(
      stream: _order == null ? Stream.value(const []) : app.pos.watchLines(_order!.id),
      builder: (context, snap) {
        final lines = (snap.data ?? const <OrderLine>[]).where((l) => l.status == 'active').toList();
        if (lines.isEmpty) return const SizedBox.shrink();
        final calc = computeBill(app.pos.billInputs(lines));
        final pending = lines.where((l) => l.kotId == null).length;
        return Container(
          padding: EdgeInsets.fromLTRB(14, 10, 14, 10 + MediaQuery.paddingOf(context).bottom),
          decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Brand.line))),
          child: FilledButton(
            key: const Key('view_order'),
            onPressed: () => setState(() => _showCart = true),
            child: Row(children: [
              const Icon(Icons.room_service_outlined),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${calc.itemCount} ${s.t('items')}${pending > 0 ? ' · ${s.f('new_n', {'n': pending})}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(rupees(calc.totalPaise, decimals: false)),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right),
            ]),
          ),
        );
      },
    );
  }

  Widget _categoryChips() {
    final app = context.app;
    return StreamBuilder<List<Category>>(
      stream: app.pos.watchCategories(),
      builder: (context, snap) {
        final cats = snap.data ?? const [];
        Widget chip(String label, Color color, bool selected, VoidCallback onTap) => Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(label),
                selected: selected,
                showCheckmark: false,
                avatar: selected ? null : CircleAvatar(backgroundColor: color, radius: 5),
                selectedColor: color,
                labelStyle: TextStyle(fontWeight: FontWeight.w700, color: selected ? Colors.white : Brand.ink),
                onSelected: (_) => onTap(),
              ),
            );
        return SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
            children: [
              chip(context.s.t('all'), Brand.ink, _categoryId == null, () => setState(() => _categoryId = null)),
              for (final c in cats)
                chip(app.lang == 'hi' && c.nameHi.isNotEmpty ? c.nameHi : c.name, Brand.hex(c.color), _categoryId == c.id,
                    () => setState(() => _categoryId = c.id)),
            ],
          ),
        );
      },
    );
  }

  Widget _coversStepper(bool compact) => Row(mainAxisSize: MainAxisSize.min, children: [
        if (compact) const SizedBox(width: 6),
        const Icon(Icons.people_alt_outlined, color: Brand.muted),
        if (!compact) ...[
          const SizedBox(width: 6),
          Text(context.s.t('covers'), style: const TextStyle(color: Brand.muted, fontSize: 15)),
        ],
        IconButton(
          visualDensity: compact ? VisualDensity.compact : null,
          onPressed: _covers <= 1 ? null : () => _setCovers(_covers - 1),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        Text('$_covers', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        IconButton(
            visualDensity: compact ? VisualDensity.compact : null,
            onPressed: () => _setCovers(_covers + 1),
            icon: const Icon(Icons.add_circle_outline)),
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
    final compact = context.compact;
    return Column(children: [
      Padding(
        padding: compact ? const EdgeInsets.fromLTRB(14, 6, 14, 4) : const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          decoration: InputDecoration(
            hintText: context.s.t('search_items'),
            prefixIcon: const Icon(Icons.search),
            isDense: compact,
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
                builder: (context, lSnap) => StreamBuilder<Map<String, DishStock>>(
                  stream: app.pos.inventory.watchDishStock(),
                  builder: (context, stSnap) {
                  final stock = stSnap.data ?? const <String, DishStock>{};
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
                    padding: compact ? const EdgeInsets.fromLTRB(14, 8, 14, 16) : const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 210,
                        mainAxisExtent: 124,
                        crossAxisSpacing: compact ? 10 : 14,
                        mainAxisSpacing: compact ? 10 : 14),
                    itemCount: items.length,
                    itemBuilder: (_, i) => _ItemCard(
                      item: items[i],
                      lang: lang,
                      color: colors[items[i].categoryId] ?? Brand.maroon,
                      qty: inCart[items[i].id] ?? 0,
                      stock: stock[items[i].id],
                      onTap: () => _guard(() => _add(items[i])),
                    ),
                  );
                },
                ),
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
          _FoodReadyBanner(orderId: _order!.id),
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
            padding: context.compact
                ? EdgeInsets.fromLTRB(14, 12, 14, 12 + MediaQuery.paddingOf(context).bottom)
                : const EdgeInsets.fromLTRB(20, 14, 20, 20),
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
        padding: context.compact ? const EdgeInsets.fromLTRB(4, 8, 14, 4) : const EdgeInsets.fromLTRB(20, 18, 20, 10),
        child: Row(children: [
          if (context.compact)
            IconButton(
              key: const Key('back_to_menu'),
              tooltip: context.s.t('nav_menu'),
              onPressed: () => setState(() => _showCart = false),
              icon: const Icon(Icons.arrow_back),
            ),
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

/// The kitchen has cooked food of this order: the waiter takes it and
/// marks it served.
class _FoodReadyBanner extends StatelessWidget {
  const _FoodReadyBanner({required this.orderId});
  final String orderId;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return StreamBuilder<Map<String, List<KitchenTicket>>>(
      stream: app.kitchen.watchReady(),
      builder: (context, snap) {
        final tickets = snap.data?[orderId] ?? const <KitchenTicket>[];
        if (tickets.isEmpty) return const SizedBox.shrink();
        final s = context.s;
        return Container(
          key: const Key('food_ready_banner'),
          margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          decoration: BoxDecoration(color: Brand.success, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            const Icon(Icons.room_service, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(s.f('kds_ready_banner', {'n': tickets.map((t) => t.kot.kotNo).join(', ')}),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            TextButton(
              key: const Key('kitchen_served'),
              style: TextButton.styleFrom(foregroundColor: Colors.white, backgroundColor: Colors.white.withValues(alpha: 0.18)),
              onPressed: () => app.kitchenServed(tickets),
              child: Text(s.t('kds_served')),
            ),
          ]),
        );
      },
    );
  }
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
  const _ItemCard(
      {required this.item, required this.lang, required this.color, required this.qty, required this.onTap, this.stock});
  final MenuItem item;
  final String lang;
  final Color color;
  final int qty;
  final VoidCallback onTap;
  /// For a counted dish (bakery, bottled drinks): what is left.
  final DishStock? stock;

  @override
  Widget build(BuildContext context) {
    final primary = lang == 'hi' && item.nameHi.isNotEmpty ? item.nameHi : item.name;
    final secondary = lang == 'hi' ? item.name : item.nameHi;
    final card = Material(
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
                // a long name with its Hindi line is cut off at the card's
                // edge rather than overflowing it
                Expanded(
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      maxHeight: double.infinity,
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(primary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, height: 1.2)),
                        if (secondary.isNotEmpty)
                          Text(secondary,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.muted, fontSize: 12)),
                      ]),
                    ),
                  ),
                ),
                Row(children: [
                  Text(rupees(item.pricePaise, decimals: false),
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Brand.maroon)),
                  const Spacer(),
                  if (stock != null)
                    Flexible(
                      child: Text(
                        key: Key('left_${item.name}'),
                        stock!.soldOut ? context.s.t('sold_out') : context.s.f('stock_left', {'n': stock!.left}),
                        maxLines: 1,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: stock!.left <= 0 ? Brand.danger : Brand.muted),
                      ),
                    ),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
    return stock?.soldOut == true ? Opacity(opacity: 0.45, child: card) : card;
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
