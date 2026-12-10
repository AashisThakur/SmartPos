import 'package:flutter/material.dart';

import '../core/format.dart';
import '../data/db.dart';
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
          builder: (context, aSnap) {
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
            return ListView(
              padding: const EdgeInsets.fromLTRB(28, 22, 28, 40),
              children: [
                Row(children: [
                  _Stat(icon: Icons.event_seat_outlined, label: s.f('tables_busy', {'busy': byTable.length, 'total': tables.length})),
                  const SizedBox(width: 12),
                  _Stat(icon: Icons.shopping_bag_outlined, label: '${takeaways.length} ${s.t('takeaway')}'),
                  const SizedBox(width: 12),
                  _Stat(icon: Icons.currency_rupee, label: '${s.t('running')}: ${rupees(running, decimals: false)}'),
                  const Spacer(),
                  _Legend(color: Colors.white, label: s.t('free')),
                  const SizedBox(width: 14),
                  _Legend(color: Brand.saffron, label: s.t('occupied')),
                  const SizedBox(width: 22),
                  if (Perms.canEditMenu(context.app.user!.role)) ...[
                    OutlinedButton.icon(
                      key: const Key('manage_tables'),
                      onPressed: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => const TableSetupScreen())),
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(s.t('manage_tables')),
                    ),
                    const SizedBox(width: 10),
                  ],
                  FilledButton.icon(
                    onPressed: () => _open(context),
                    icon: const Icon(Icons.add),
                    label: Text(s.t('new_takeaway')),
                  ),
                ]),
                if (tables.isEmpty && takeaways.isEmpty)
                  EmptyState(icon: Icons.table_restaurant_outlined, text: s.t('no_tables_yet')),
                if (takeaways.isNotEmpty) ...[
                  _AreaTitle(s.t('takeaway')),
                  Wrap(spacing: 16, runSpacing: 16, children: [
                    for (var i = 0; i < takeaways.length; i++)
                      _TableCard(
                        label: 'P${i + 1}',
                        subtitle: s.t('takeaway'),
                        order: takeaways[i],
                        amount: totals[takeaways[i].id] ?? 0,
                        onTap: () => _open(context, order: takeaways[i]),
                      ),
                  ]),
                ],
                for (final e in areas.entries) ...[
                  _AreaTitle(e.key.isEmpty ? s.t('nav_tables') : e.key),
                  Wrap(spacing: 16, runSpacing: 16, children: [
                    for (final t in e.value)
                      _TableCard(
                        label: t.name,
                        subtitle: s.f('seats', {'n': t.seats}),
                        order: byTable[t.id],
                        amount: totals[byTable[t.id]?.id] ?? 0,
                        onTap: () => _open(context, table: t, order: byTable[t.id]),
                      ),
                  ]),
                ],
              ],
            );
          },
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
        padding: const EdgeInsets.only(top: 28, bottom: 14),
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
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.line)),
        child: Row(children: [
          Icon(icon, size: 18, color: Brand.maroon),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      );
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
  const _TableCard({required this.label, required this.subtitle, required this.order, required this.amount, required this.onTap});
  final String label;
  final String subtitle;
  final PosOrder? order;
  final int amount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final busy = order != null;
    final mins = busy ? DateTime.now().toUtc().difference(order!.openedAt).inMinutes : 0;
    final fg = busy ? Colors.white : Brand.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Ink(
          width: 156,
          height: 128,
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
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(label, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: fg, letterSpacing: -0.5)),
                const Spacer(),
                if (busy)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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
                    style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
                Text('${mins < 60 ? '$mins min' : '${mins ~/ 60}h ${mins % 60}m'} · ${context.s.t('running')}',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12)),
              ] else ...[
                Text(subtitle, style: const TextStyle(color: Brand.muted, fontSize: 13)),
                Text(context.s.t('free'), style: const TextStyle(color: Brand.success, fontWeight: FontWeight.w700, fontSize: 13)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
