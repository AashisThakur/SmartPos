import 'package:flutter/material.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../services/kitchen.dart';
import '../services/pos_service.dart';
import 'order_screen.dart';
import 'table_setup_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

class TablesScreen extends StatelessWidget {
  const TablesScreen({super.key});

  void _open(BuildContext context, {DiningTable? table, PosOrder? order}) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderScreen(table: table, existing: order)));
  }

  @override
  Widget build(BuildContext context) {
    final pos = context.app.pos;
    final s = context.s;
    return StreamBuilder<List<DiningTable>>(
      stream: pos.watchTables(),
      builder: (context, tSnap) => StreamBuilder<List<PosOrder>>(
        stream: pos.watchOpenOrders(),
        builder: (context, oSnap) => StreamBuilder<Map<String, int>>(
          stream: pos.watchOpenOrderTotals(),
          builder: (context, aSnap) => StreamBuilder<Map<String, List<KitchenTicket>>>(
            stream: context.app.kitchen.watchReady(),
            builder: (context, rSnap) {
              final ready = rSnap.data ?? const {};
              final tables = tSnap.data ?? const [];
              final orders = oSnap.data ?? const [];
              final totals = aSnap.data ?? const {};
              // oldest open order per table wins, like PosService.openOrderForTable
              final byTable = {for (final o in orders.reversed) if (o.tableId != null) o.tableId!: o};
              final takeaways = orders.where((o) => o.tableId == null).toList();
              final areas = <String, List<DiningTable>>{};
              for (final t in tables) {
                areas.putIfAbsent(t.area, () => []).add(t);
              }
              final running = totals.values.fold<int>(0, (a, b) => a + b);
              final compact = context.compact;
              final canManage = Perms.canEditMenu(context.app.user!.role);
              final stats = [
                _Stat(icon: Icons.event_seat_outlined, label: s.f('tables_busy', {'busy': byTable.length, 'total': tables.length})),
                _Stat(icon: Icons.shopping_bag_outlined, label: '${takeaways.length} ${s.t('takeaway')}'),
                _Stat(icon: Icons.currency_rupee, label: '${s.t('running')}: ${rupees(running, decimals: false)}'),
              ];
              final manage = OutlinedButton.icon(
                key: const Key('manage_tables'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TableSetupScreen())),
                icon: const Icon(Icons.edit_outlined),
                label: Text(s.t('manage_tables')),
              );
              final takeaway = FilledButton.icon(
                onPressed: () => _open(context),
                icon: const Icon(Icons.add),
                label: Text(s.t('new_takeaway')),
              );
              // three cards per row on a phone
              final screenW = MediaQuery.sizeOf(context).width;
              final cardW = compact ? ((screenW - 28 - 20) / 3).floorToDouble().clamp(96.0, 156.0) : 156.0;
              final gap = compact ? 10.0 : 16.0;
              return ListView(
                padding: context.pagePadding,
                children: [
                  if (compact) ...[
                    Wrap(spacing: 8, runSpacing: 8, children: stats),
                    const SizedBox(height: 12),
                    Row(children: [
                      if (canManage) ...[Expanded(child: manage), const SizedBox(width: 10)],
                      Expanded(child: takeaway),
                    ]),
                  ] else
                    Row(children: [
                      // the figures wrap onto a second line on a narrower tablet
                      Expanded(child: Wrap(spacing: 12, runSpacing: 8, children: stats)),
                      const SizedBox(width: 12),
                      _Legend(color: Colors.white, label: s.t('free')),
                      const SizedBox(width: 14),
                      _Legend(color: Brand.saffron, label: s.t('occupied')),
                      const SizedBox(width: 22),
                      if (canManage) ...[manage, const SizedBox(width: 10)],
                      takeaway,
                    ]),
                  if (tables.isEmpty && takeaways.isEmpty)
                    EmptyState(icon: Icons.table_restaurant_outlined, text: s.t('no_tables_yet')),
                  if (takeaways.isNotEmpty) ...[
                    _AreaTitle(s.t('takeaway')),
                    Wrap(spacing: gap, runSpacing: gap, children: [
                      for (var i = 0; i < takeaways.length; i++)
                        _TableCard(
                          width: cardW,
                          label: 'P${i + 1}',
                          // Zomato, Swiggy and WhatsApp orders show where they came from
                          subtitle: context.app.sync.onlineForOrder(takeaways[i].id)?.label ?? s.t('takeaway'),
                          order: takeaways[i],
                          amount: totals[takeaways[i].id] ?? 0,
                          ready: ready.containsKey(takeaways[i].id),
                          onTap: () => _open(context, order: takeaways[i]),
                        ),
                    ]),
                  ],
                  for (final e in areas.entries) ...[
                    _AreaTitle(e.key.isEmpty ? s.t('nav_tables') : e.key),
                    Wrap(spacing: gap, runSpacing: gap, children: [
                      for (final t in e.value)
                        _TableCard(
                          width: cardW,
                          label: t.name,
                          subtitle: s.f('seats', {'n': t.seats}),
                          order: byTable[t.id],
                          amount: totals[byTable[t.id]?.id] ?? 0,
                          ready: ready.containsKey(byTable[t.id]?.id),
                          onTap: () => _open(context, table: t, order: byTable[t.id]),
                        ),
                    ]),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AreaTitle extends StatelessWidget {
  const _AreaTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: context.compact ? 20 : 28, bottom: context.compact ? 10 : 14),
        child: Row(children: [
          Container(width: 4, height: 18, decoration: BoxDecoration(color: Brand.saffron, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 10),
          Text(text.toUpperCase(),
              style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.4, color: Brand.muted, fontSize: 13)),
        ]),
      );
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) {
    final compact = context.compact;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14, vertical: compact ? 7 : 10),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.line)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: compact ? 16 : 18, color: Brand.maroon),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(fontWeight: FontWeight.w700, fontSize: compact ? 13 : 14)),
      ]),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(children: [
        Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4), border: Border.all(color: Brand.line))),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(color: Brand.muted, fontWeight: FontWeight.w600)),
      ]);
}

class _TableCard extends StatelessWidget {
  const _TableCard(
      {required this.width,
      required this.label,
      required this.subtitle,
      required this.order,
      required this.amount,
      required this.onTap,
      this.ready = false});
  final double width;
  final String label;
  final String subtitle;
  final PosOrder? order;
  final int amount;
  final VoidCallback onTap;
  /// The kitchen has marked food of this order ready, not served yet.
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final busy = order != null;
    final mins = busy ? DateTime.now().toUtc().difference(order!.openedAt).inMinutes : 0;
    final fg = busy ? Colors.white : Brand.ink;
    final small = width < 140;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Ink(
          width: width,
          height: small ? 112 : 128,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: busy ? null : Colors.white,
            gradient: busy
                ? const LinearGradient(colors: [Color(0xFFEFA24A), Color(0xFFD9772A)], begin: Alignment.topLeft, end: Alignment.bottomRight)
                : null,
            border: busy ? null : Border.all(color: Brand.line, width: 1.2),
            boxShadow: busy
                ? const [BoxShadow(color: Color(0x40D9772A), blurRadius: 16, offset: Offset(0, 6))]
                : const [BoxShadow(color: Color(0x0A000000), blurRadius: 10, offset: Offset(0, 3))],
          ),
          child: Padding(
            padding: EdgeInsets.all(small ? 11 : 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: small ? 21 : 26, fontWeight: FontWeight.w800, color: fg, letterSpacing: -0.5)),
                ),
                const Spacer(),
                if (busy && ready)
                  Container(
                    key: Key('food_ready_$label'),
                    padding: EdgeInsets.symmetric(horizontal: small ? 5 : 8, vertical: 3),
                    decoration: BoxDecoration(color: Brand.success, borderRadius: BorderRadius.circular(999)),
                    child: Row(children: [
                      const Icon(Icons.room_service, size: 13, color: Colors.white),
                      if (!small) ...[
                        const SizedBox(width: 3),
                        Text(context.s.t('kds_ready'),
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                      ],
                    ]),
                  )
                else if (busy)
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: small ? 5 : 8, vertical: 3),
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(999)),
                    child: Row(children: [
                      const Icon(Icons.people_alt_outlined, size: 13, color: Colors.white),
                      const SizedBox(width: 3),
                      Text('${order!.covers}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
                    ]),
                  ),
              ]),
              const Spacer(),
              if (busy) ...[
                Text(rupees(amount, decimals: false),
                    maxLines: 1, style: TextStyle(color: Colors.white, fontSize: small ? 16 : 19, fontWeight: FontWeight.w800)),
                Text(
                    small
                        ? (mins < 60 ? '$mins min' : '${mins ~/ 60}h ${mins % 60}m')
                        : '${mins < 60 ? '$mins min' : '${mins ~/ 60}h ${mins % 60}m'} · ${context.s.t('running')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12)),
              ] else ...[
                Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.muted, fontSize: 13)),
                Text(context.s.t('free'), style: const TextStyle(color: Brand.success, fontWeight: FontWeight.w700, fontSize: 13)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
