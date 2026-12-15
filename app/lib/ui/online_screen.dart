import 'dart:async';

import 'package:flutter/material.dart';

import '../core/format.dart';
import '../services/online_orders.dart';
import '../services/pos_service.dart';
import '../services/sync_service.dart';
import 'order_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

/// Zomato, Swiggy and WhatsApp orders: accept (opens a takeaway order and
/// prints the KOT), reject, then food ready and picked up.
class OnlineScreen extends StatefulWidget {
  const OnlineScreen({super.key});
  @override
  State<OnlineScreen> createState() => _OnlineScreenState();
}

class _OnlineScreenState extends State<OnlineScreen> {
  Timer? _poll;
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    // faster than the 10-second sync while this screen is open
    WidgetsBinding.instance.addPostFrameCallback((_) => context.app.sync.refreshOnline());
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) context.app.sync.refreshOnline();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _run(OnlineOrder o, Future<void> Function() action) async {
    if (_busy.contains(o.id)) return;
    setState(() => _busy.add(o.id));
    final s = context.s;
    try {
      await action();
    } on OnlineTaken {
      if (mounted) context.toast(s.t('online_taken'), error: true);
    } on PosException catch (e) {
      if (mounted) context.toast('${s.t(e.code)} ${e.detail}'.trim(), error: true);
    } catch (e) {
      if (mounted) context.toast('$e', error: true);
    } finally {
      if (mounted) setState(() => _busy.remove(o.id));
    }
  }

  Future<void> _accept(OnlineOrder o) => _run(o, () async {
        final app = context.app;
        final s = context.s;
        final r = await app.acceptOnline(o);
        if (!mounted) return;
        final printed = await printAndTell(context, r.kot,
            auto: true, title: 'KOT-${r.kotNo}', tellSuccess: false, failMessage: s.f('kot_not_printed', {'n': r.kotNo}));
        if (!mounted || (!printed && app.autoPrints)) return; // the red message with Retry stays
        context.toast('${s.f('online_accepted', {'ref': o.externalId, 'n': r.kotNo})}${printed ? ' 🖨' : ''}');
      });

  Future<void> _reject(OnlineOrder o) async {
    final s = context.s;
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.t('online_reject_title')),
        children: [
          for (final k in ['online_reason_unavailable', 'online_reason_busy', 'online_reason_closing'])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s.t(k)),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(s.t(k))),
            ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    await _run(o, () => context.app.sync.onlineAction(o.id, 'reject', reason: reason));
  }

  Future<void> _step(OnlineOrder o, String action) => _run(o, () => context.app.sync.onlineAction(o.id, action));

  Future<void> _open(OnlineOrder o) async {
    final app = context.app;
    final order = o.orderId == null
        ? null
        : await (app.db.select(app.db.orders)..where((x) => x.id.equals(o.orderId!))).getSingleOrNull();
    if (!mounted) return;
    if (order == null || order.status != 'open') {
      context.toast(context.s.t(order == null ? 'online_taken' : 'online_order_closed'));
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderScreen(existing: order)));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    return ListenableBuilder(
      listenable: app.sync,
      builder: (context, _) {
        final sync = app.sync;
        if (sync.standalone) {
          return EmptyState(icon: Icons.cloud_off_outlined, text: s.t('online_not_connected'));
        }
        final orders = sync.onlineOrders;
        final sections = [
          ('online_new', orders.where((o) => o.status == 'new').toList()),
          ('online_kitchen', orders.where((o) => o.status == 'accepted').toList()),
          ('online_ready_section', orders.where((o) => o.status == 'ready').toList()),
          ('online_done', orders.where((o) => !o.isActive).toList()),
        ];
        return RefreshIndicator(
          onRefresh: sync.refreshOnline,
          child: ListView(padding: context.pagePadding, children: [
            if (sync.onlineDemo)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Pill(s.t('online_demo_hint'), color: Brand.saffron, icon: Icons.science_outlined),
              ),
            if (orders.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 40),
                child: EmptyState(icon: Icons.delivery_dining_outlined, text: s.t('online_empty')),
              ),
            for (final (key, list) in sections)
              if (list.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 10),
                  child: Text('${s.t(key)} (${list.length})', style: Theme.of(context).textTheme.titleMedium),
                ),
                Wrap(spacing: 14, runSpacing: 14, children: [
                  for (final o in list)
                    SizedBox(
                      width: context.compact ? double.infinity : 360,
                      child: _OnlineCard(
                        order: o,
                        busy: _busy.contains(o.id),
                        onAccept: () => _accept(o),
                        onReject: () => _reject(o),
                        onReady: () => _step(o, 'ready'),
                        onPickedUp: () => _step(o, 'picked_up'),
                        onOpen: () => _open(o),
                      ),
                    ),
                ]),
                const SizedBox(height: 18),
              ],
          ]),
        );
      },
    );
  }
}

/// Brand colours of the order sources, for the badge only.
Color channelColor(String channel) => switch (channel) {
      'zomato' => const Color(0xFFCB202D),
      'swiggy' => const Color(0xFFE8701A),
      _ => const Color(0xFF128C7E),
    };

class _OnlineCard extends StatelessWidget {
  const _OnlineCard({
    required this.order,
    required this.busy,
    required this.onAccept,
    required this.onReject,
    required this.onReady,
    required this.onPickedUp,
    required this.onOpen,
  });
  final OnlineOrder order;
  final bool busy;
  final VoidCallback onAccept, onReject, onReady, onPickedUp, onOpen;

  @override
  Widget build(BuildContext context) {
    final color = channelColor(order.channel);
    // a coloured strip on the left shows the source; rounded borders must be one colour
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Brand.line),
      ),
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 5, color: color),
          Expanded(child: _body(context, color)),
        ]),
      ),
    );
  }

  Widget _body(BuildContext context, Color color) {
    final s = context.s;
    final o = order;
    final mins = DateTime.now().toUtc().difference(o.createdAt).inMinutes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(6)),
            child: Text(o.channelName.toUpperCase(),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 11.5, letterSpacing: .3)),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(o.externalId, style: const TextStyle(fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis)),
          Text(s.f('online_ago', {'n': mins}), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
        ]),
        const SizedBox(height: 6),
        Text(
          '${o.customerName} · ${o.fulfilment == 'pickup' ? s.t('online_pickup') : '${s.t('online_delivery')}${o.address.isEmpty ? '' : ': ${o.address}'}'}',
          style: const TextStyle(color: Brand.muted, fontSize: 13),
        ),
        if (o.note.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: Brand.saffronSoft, borderRadius: BorderRadius.circular(6)),
            child: Text('📝 ${o.note}', style: const TextStyle(fontSize: 13)),
          ),
        const SizedBox(height: 8),
        for (final i in o.items)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text('${i.qty} × ${i.name}${i.note.isEmpty ? '' : '  (${i.note})'}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
        const Divider(height: 16),
        Row(children: [
          Expanded(
            child: Text(o.paidOnline ? s.t('online_paid') : s.t('online_pay_pickup'),
                style: TextStyle(color: o.paidOnline ? Brand.success : Brand.muted, fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          Text(rupees(o.totalPaise), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Brand.maroon)),
        ]),
        const SizedBox(height: 10),
        _actions(context),
      ]),
    );
  }

  Widget _actions(BuildContext context) {
    final s = context.s;
    final spinner = busy
        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
        : null;
    switch (order.status) {
      case 'new':
        return Row(children: [
          Expanded(
            child: FilledButton.icon(
              key: Key('online_accept_${order.externalId}'),
              onPressed: busy ? null : onAccept,
              icon: spinner ?? const Icon(Icons.check),
              label: Text(s.t('online_accept')),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: busy ? null : onReject, child: Text(s.t('online_reject'))),
        ]);
      case 'accepted' || 'ready':
        final ready = order.status == 'accepted';
        return Row(children: [
          Expanded(
            child: FilledButton.icon(
              key: Key('online_${ready ? 'ready' : 'picked'}_${order.externalId}'),
              style: FilledButton.styleFrom(backgroundColor: ready ? Brand.success : Brand.maroon),
              onPressed: busy ? null : (ready ? onReady : onPickedUp),
              icon: spinner ?? Icon(ready ? Icons.room_service_outlined : Icons.delivery_dining_outlined),
              label: Text(s.t(ready ? 'online_food_ready' : 'online_picked_up')),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(onPressed: onOpen, child: Text(s.t('online_open_order'))),
        ]);
      default:
        return Pill(
          order.status == 'rejected'
              ? '${s.t('online_rejected')}${order.rejectReason == null ? '' : ': ${order.rejectReason}'}'
              : s.t('online_picked_up'),
          color: order.status == 'rejected' ? Brand.danger : Brand.muted,
          icon: order.status == 'rejected' ? Icons.block : Icons.check_circle_outline,
        );
    }
  }
}
