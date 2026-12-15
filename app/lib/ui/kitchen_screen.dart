import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/db.dart';
import '../platform/alert.dart';
import '../services/kitchen.dart';
import '../services/pos_service.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/pin_pad.dart';

/// Ticket colours: on time, getting late, late.
const _kOnTime = Color(0xFF3A2F26);
const _kAmber = Color(0xFFF2B33D);
const _kLate = Color(0xFFC62828);
const _kitchenDark = Color(0xFF1E1914);

/// "07:32" under an hour, "1h 05m" after.
String kitchenClock(Duration d) {
  if (d.isNegative) d = Duration.zero;
  if (d.inMinutes >= 60) return '${d.inHours}h ${(d.inMinutes % 60).toString().padLeft(2, '0')}m';
  return '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// Where the food goes: the table, the online order, or takeaway.
String ticketPlace(BuildContext context, KitchenTicket t) =>
    context.app.sync.onlineForOrder(t.order.id)?.label ?? t.tableName ?? context.s.t('takeaway');

/// Kitchen display: unfinished KOTs oldest first, each with a running timer
/// that turns amber, then red. Tap a dish when it is cooked, or Ready for
/// the whole ticket; the counter's table card then shows the food is ready.
class KitchenBoard extends StatefulWidget {
  const KitchenBoard({super.key, this.kitchenMode = false});

  /// Full-screen on the kitchen's own device (dark background).
  final bool kitchenMode;

  @override
  State<KitchenBoard> createState() => _KitchenBoardState();
}

class _KitchenBoardState extends State<KitchenBoard> {
  Timer? _clock;
  Timer? _poll;
  StreamSubscription<List<KitchenTicket>>? _sub;
  List<KitchenTicket>? _tickets;
  /// Why the tickets could not be read; shown instead of a blank screen.
  Object? _error;
  final _seen = <String>{};
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    final app = AppScope.read(context);
    _listen(app);
    // the timers on the tickets
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    // tickets from the other counters: faster than the 10-second sync
    _poll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (_error != null) _listen(app); // try again
      if (!app.sync.busy) app.sync.syncNow();
    });
    if (widget.kitchenMode) keepScreenOn(true);
  }

  @override
  void dispose() {
    _clock?.cancel();
    _poll?.cancel();
    _sub?.cancel();
    if (widget.kitchenMode) keepScreenOn(false);
    super.dispose();
  }

  void _listen(AppState app) {
    _sub?.cancel();
    _sub = app.kitchen.watch().listen(_onTickets, onError: (Object e, StackTrace st) {
      debugPrint('Kitchen tickets could not be read: $e\n$st');
      if (mounted) setState(() => _error = e);
    });
  }

  void _onTickets(List<KitchenTicket> all) {
    if (!mounted) return;
    final cats = AppScope.read(context).kitchenCategories;
    final waiting = [for (final t in all) if (t.pendingFor(cats)) t.kot.id];
    // a new ticket beeps (not the ones already there when the screen opened)
    if (_tickets != null && waiting.any((id) => !_seen.contains(id))) beep();
    _seen.addAll(waiting);
    setState(() {
      _tickets = all;
      _error = null;
    });
  }

  Future<void> _guard(String id, Future<void> Function() f) async {
    if (_busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await f();
    } on PosException catch (e) {
      if (mounted) context.toast(context.s.t(e.code), error: true);
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  Future<void> _done(KitchenTicket t, Iterable<KitchenLine> lines) => _guard(t.kot.id, () async {
        final s = context.s;
        final online = await context.app.kitchenDone(t, lines);
        if (online != null && mounted) context.toast(s.f('kds_online_ready', {'ref': online.externalId}));
      });

  Future<void> _toggle(KitchenTicket t, KitchenLine l) =>
      l.done ? _guard(t.kot.id, () => context.app.kitchenRecall([l])) : _done(t, [l]);

  Future<void> _recall(KitchenTicket t) async {
    final s = context.s;
    final app = context.app;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.f('kds_recall_q', {'n': t.kot.kotNo})),
        content: Text(ticketPlace(context, t)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.t('cancel'))),
          FilledButton(key: const Key('kds_recall_ok'), onPressed: () => Navigator.pop(ctx, true), child: Text(s.t('kds_recall'))),
        ],
      ),
    );
    if (ok == true) await _guard(t.kot.id, () => app.kitchenRecall(t.linesFor(app.kitchenCategories)));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final dark = widget.kitchenMode;
    final cats = app.kitchenCategories;
    final now = app.pos.now();
    final all = _tickets ?? const <KitchenTicket>[];
    final waiting = [for (final t in all) if (t.pendingFor(cats)) t];
    final recent = [
      for (final t in all)
        if (!t.pendingFor(cats) && t.readyFor(cats) && !t.served && now.difference(t.readyAtFor(cats)!).inMinutes < 45) t
    ]..sort((a, b) => b.readyAtFor(cats)!.compareTo(a.readyAtFor(cats)!));
    final oldest = waiting.isEmpty ? null : now.difference(waiting.first.kot.createdAt);
    final fg = dark ? Colors.white : Brand.ink;
    final compact = context.compact;

    final toolbar = Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _Stat(text: s.f('kds_cooking_n', {'n': waiting.length}), icon: Icons.soup_kitchen_outlined, dark: dark),
        if (oldest != null)
          _Stat(
            text: s.f('kds_oldest', {'t': kitchenClock(oldest)}),
            icon: Icons.timer_outlined,
            dark: dark,
            color: oldest.inMinutes >= app.kitchenRedMins
                ? _kLate
                : oldest.inMinutes >= app.kitchenAmberMins
                    ? _kAmber
                    : null,
          ),
        if (recent.isNotEmpty) _Stat(text: s.f('kds_ready_n', {'n': recent.length}), icon: Icons.check_circle_outline, dark: dark),
        _ToolButton(
          key: const Key('kds_station'),
          icon: Icons.filter_alt_outlined,
          label: '${s.t('kds_station')}: ${cats.isEmpty ? s.t('kds_all_dishes') : cats.length}',
          dark: dark,
          onPressed: () => showDialog(context: context, builder: (_) => const _StationDialog()),
        ),
        _ToolButton(
          key: const Key('kds_times'),
          icon: Icons.palette_outlined,
          label: s.t('kds_times'),
          dark: dark,
          onPressed: () => showDialog(context: context, builder: (_) => const _TimesDialog()),
        ),
        if (!dark && Perms.canApprove(app.user?.role ?? ''))
          _ToolButton(
            key: const Key('kds_mode_on'),
            icon: Icons.fullscreen,
            label: s.t('kds_full_screen'),
            dark: dark,
            onPressed: () => askKitchenMode(context),
          ),
      ],
    );

    final cardW = compact ? double.infinity : 300.0;
    return Column(children: [
      Padding(
        padding: compact ? const EdgeInsets.fromLTRB(14, 12, 14, 4) : const EdgeInsets.fromLTRB(24, 16, 24, 6),
        child: Align(alignment: Alignment.centerLeft, child: toolbar),
      ),
      Expanded(
        child: _error != null
            ? _LoadError(error: _error!, dark: dark, onRetry: () => _listen(app))
            : _tickets == null
            ? const Center(child: CircularProgressIndicator())
            : waiting.isEmpty
                ? _Empty(dark: dark)
                : SingleChildScrollView(
                    padding: compact ? const EdgeInsets.fromLTRB(14, 8, 14, 20) : const EdgeInsets.fromLTRB(24, 10, 24, 24),
                    child: SizedBox(
                      width: double.infinity,
                      child: Wrap(spacing: 14, runSpacing: 14, children: [
                      for (final t in waiting)
                        SizedBox(
                          width: cardW,
                          child: _TicketCard(
                            ticket: t,
                            lines: t.linesFor(cats),
                            hidden: t.lines.length - t.linesFor(cats).length,
                            elapsed: now.difference(t.kot.createdAt),
                            amberMins: app.kitchenAmberMins,
                            redMins: app.kitchenRedMins,
                            busy: _busy.contains(t.kot.id),
                            onToggle: (l) => _toggle(t, l),
                            onReady: () => _done(t, t.linesFor(cats).where((l) => !l.done)),
                          ),
                        ),
                    ]),
                    ),
                  ),
      ),
      if (recent.isNotEmpty)
        Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(compact ? 14 : 24, 10, compact ? 14 : 24, 10 + MediaQuery.paddingOf(context).bottom),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF2A231C) : Colors.white,
            border: Border(top: BorderSide(color: dark ? const Color(0xFF3A3129) : Brand.line)),
          ),
          child: Row(children: [
            Text(s.t('kds_recent'), style: TextStyle(color: fg.withValues(alpha: 0.75), fontWeight: FontWeight.w700, fontSize: 13)),
            const SizedBox(width: 12),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final t in recent.take(10))
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        key: Key('kds_recent_${t.kot.kotNo}'),
                        avatar: const Icon(Icons.undo, size: 16),
                        label: Text('${ticketPlace(context, t)} · KOT ${t.kot.kotNo} · '
                            '${s.f('kds_min', {'n': now.difference(t.readyAtFor(cats)!).inMinutes})}'),
                        onPressed: () => _recall(t),
                      ),
                    ),
                ]),
              ),
            ),
          ]),
        ),
    ]);
  }
}

class _TicketCard extends StatelessWidget {
  const _TicketCard({
    required this.ticket,
    required this.lines,
    required this.hidden,
    required this.elapsed,
    required this.amberMins,
    required this.redMins,
    required this.busy,
    required this.onToggle,
    required this.onReady,
  });
  final KitchenTicket ticket;
  final List<KitchenLine> lines;
  final int hidden;
  final Duration elapsed;
  final int amberMins, redMins;
  final bool busy;
  final ValueChanged<KitchenLine> onToggle;
  final VoidCallback onReady;

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final t = ticket;
    final mins = elapsed.inMinutes;
    final head = mins >= redMins ? _kLate : (mins >= amberMins ? _kAmber : _kOnTime);
    final headFg = head == _kAmber ? Brand.ink : Colors.white;
    final online = context.app.sync.onlineForOrder(t.order.id);
    final onlyCancelled = lines.every((l) => l.cancelled);
    return Container(
      key: Key('kds_ticket_${t.kot.kotNo}'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 12, offset: Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: head,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(ticketPlace(context, t),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: headFg, fontWeight: FontWeight.w900, fontSize: 19, height: 1.15, letterSpacing: -0.3)),
                const SizedBox(height: 2),
                Text(
                  [
                    'KOT ${t.kot.kotNo}',
                    if (t.byName.isNotEmpty) t.byName,
                    DateFormat('h:mm a').format(t.kot.createdAt.toLocal()),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: headFg.withValues(alpha: 0.85), fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            Text(kitchenClock(elapsed),
                key: Key('kds_timer_${t.kot.kotNo}'),
                style: TextStyle(
                    color: headFg, fontWeight: FontWeight.w900, fontSize: 24, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        ),
        if (online != null && online.note.isNotEmpty)
          Container(
            color: Brand.saffronSoft,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Text('📝 ${online.note}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(children: [
            for (final l in lines) _DishRow(line: l, onTap: busy ? null : () => onToggle(l)),
            if (hidden > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(s.f('kds_other_station', {'n': hidden}), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                ),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: onlyCancelled
              ? OutlinedButton.icon(
                  key: Key('kds_clear_${t.kot.kotNo}'),
                  style: OutlinedButton.styleFrom(foregroundColor: Brand.danger, side: const BorderSide(color: Brand.danger)),
                  onPressed: busy ? null : onReady,
                  icon: const Icon(Icons.clear_all),
                  label: Text(s.t('kds_clear')),
                )
              : FilledButton.icon(
                  key: Key('kds_ready_${t.kot.kotNo}'),
                  style: FilledButton.styleFrom(backgroundColor: Brand.success, minimumSize: const Size.fromHeight(48)),
                  onPressed: busy ? null : onReady,
                  icon: busy
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check),
                  label: Text(s.t('kds_ready'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                ),
        ),
      ]),
    );
  }
}

class _DishRow extends StatelessWidget {
  const _DishRow({required this.line, required this.onTap});
  final KitchenLine line;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = line;
    final struck = l.done || l.cancelled;
    final color = l.cancelled ? Brand.danger : (l.done ? Brand.muted : Brand.ink);
    return InkWell(
      key: Key('kds_dish_${l.line.id}'),
      onTap: l.cancelled ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 7, 14, 7),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(
            l.cancelled ? Icons.block : (l.done ? Icons.check_circle : Icons.radio_button_unchecked),
            size: 22,
            color: l.cancelled ? Brand.danger : (l.done ? Brand.success : Brand.line),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${l.line.qty} × ', style: const TextStyle(fontWeight: FontWeight.w900)),
                  TextSpan(text: l.line.itemName),
                ]),
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                  decoration: struck ? TextDecoration.lineThrough : null,
                  decorationColor: color,
                ),
              ),
              if (l.line.note.isNotEmpty)
                Text(l.line.note,
                    style: const TextStyle(color: Color(0xFFB4610E), fontStyle: FontStyle.italic, fontWeight: FontWeight.w600, fontSize: 14)),
              if (l.cancelled)
                Text(context.s.t('kds_cancelled'),
                    style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w900, fontSize: 11.5, letterSpacing: 1)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.text, required this.icon, required this.dark, this.color});
  final String text;
  final IconData icon;
  final bool dark;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final bg = color ?? (dark ? const Color(0xFF2E261F) : Colors.white);
    final fg = color == _kAmber ? Brand.ink : (color != null || dark ? Colors.white : Brand.ink);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: color == null && !dark ? Border.all(color: Brand.line) : null,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 17, color: color == null && !dark ? Brand.maroon : fg),
        const SizedBox(width: 7),
        Text(text, style: TextStyle(fontWeight: FontWeight.w800, color: fg, fontSize: 14)),
      ]),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({super.key, required this.icon, required this.label, required this.dark, required this.onPressed});
  final IconData icon;
  final String label;
  final bool dark;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        style: dark
            ? OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF4A3F35)))
            : null,
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
      );
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.error, required this.dark, required this.onRetry});
  final Object error;
  final bool dark;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 52, color: Brand.danger),
            const SizedBox(height: 12),
            Text(context.s.t('kds_load_error'),
                key: const Key('kds_load_error'),
                textAlign: TextAlign.center,
                style: TextStyle(color: dark ? Colors.white : Brand.ink, fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('$error',
                textAlign: TextAlign.center,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: dark ? const Color(0xFFB9AA9A) : Brand.muted, fontSize: 12.5)),
            const SizedBox(height: 14),
            FilledButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: Text(context.s.t('retry'))),
          ]),
        ),
      );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.dark});
  final bool dark;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.soup_kitchen_outlined, size: 56, color: dark ? const Color(0xFF6B5D50) : Brand.saffron),
            const SizedBox(height: 14),
            Text(context.s.t('kds_empty'),
                textAlign: TextAlign.center,
                style: TextStyle(color: dark ? const Color(0xFFB9AA9A) : Brand.muted, fontSize: 16, height: 1.4)),
          ]),
        ),
      );
}

/// Which categories this kitchen screen cooks.
class _StationDialog extends StatefulWidget {
  const _StationDialog();
  @override
  State<_StationDialog> createState() => _StationDialogState();
}

class _StationDialogState extends State<_StationDialog> {
  late final Set<String> _picked = {...AppScope.read(context).kitchenCategories};

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    return AlertDialog(
      title: Text(s.t('kds_station_title')),
      content: SizedBox(
        width: 420,
        child: StreamBuilder<List<Category>>(
          stream: app.pos.watchCategories(),
          builder: (context, snap) => ListView(shrinkWrap: true, children: [
            Text(s.t('kds_station_hint'), style: const TextStyle(color: Brand.muted, fontSize: 13)),
            const SizedBox(height: 8),
            for (final c in snap.data ?? const <Category>[])
              CheckboxListTile(
                key: Key('kds_cat_${c.name}'),
                contentPadding: EdgeInsets.zero,
                value: _picked.contains(c.id),
                title: Text(app.lang == 'hi' && c.nameHi.isNotEmpty ? c.nameHi : c.name),
                onChanged: (v) => setState(() => v == true ? _picked.add(c.id) : _picked.remove(c.id)),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => setState(_picked.clear), child: Text(s.t('kds_all_dishes'))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(
          key: const Key('kds_station_save'),
          onPressed: () async {
            await app.setKitchenStation(_picked);
            if (context.mounted) Navigator.pop(context);
          },
          child: Text(s.t('save')),
        ),
      ],
    );
  }
}

/// After how many minutes a ticket turns amber, then red.
class _TimesDialog extends StatefulWidget {
  const _TimesDialog();
  @override
  State<_TimesDialog> createState() => _TimesDialogState();
}

class _TimesDialogState extends State<_TimesDialog> {
  late int _amber = AppScope.read(context).kitchenAmberMins;
  late int _red = AppScope.read(context).kitchenRedMins;

  Widget _choices(String label, Color color, List<int> options, int value, ValueChanged<int> onPick) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(width: 14, height: 14, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4))),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in options)
              ChoiceChip(label: Text('$m'), selected: m == value, onSelected: (_) => setState(() => onPick(m))),
          ]),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return AlertDialog(
      title: Text(s.t('kds_times')),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _choices(s.t('kds_amber_after'), _kAmber, const [5, 8, 10, 12, 15, 20], _amber, (m) {
            _amber = m;
            if (_red < m) _red = m;
          }),
          const SizedBox(height: 18),
          _choices(s.t('kds_red_after'), _kLate, const [10, 15, 20, 25, 30, 40], _red, (m) {
            _red = m;
            if (_amber > m) _amber = m;
          }),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(
          onPressed: () async {
            await context.app.setKitchenTimes(_amber, _red);
            if (context.mounted) Navigator.pop(context);
          },
          child: Text(s.t('save')),
        ),
      ],
    );
  }
}

/// Asks before turning this device into the kitchen display.
Future<void> askKitchenMode(BuildContext context) async {
  final s = context.s;
  final app = context.app;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.t('kds_mode_q_title')),
      content: SizedBox(width: 420, child: Text(s.t('kds_mode_q'))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('kds_mode_ok'), onPressed: () => Navigator.pop(ctx, true), child: Text(s.t('kds_mode_on'))),
      ],
    ),
  );
  if (ok == true) await app.setKitchenMode(true);
}

/// The kitchen's own device: tickets full screen, nobody signs in. A manager
/// PIN switches it back to a counter.
class KitchenModeScreen extends StatelessWidget {
  const KitchenModeScreen({super.key});

  Future<void> _exit(BuildContext context) async {
    final app = context.app;
    final by = await requestManagerApproval(context, title: context.s.t('kds_exit'));
    if (by != null) await app.setKitchenMode(false);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    return Scaffold(
      backgroundColor: _kitchenDark,
      body: SafeArea(
        child: Column(children: [
          Container(
            padding: EdgeInsets.fromLTRB(context.compact ? 14 : 24, 10, 8, 10),
            decoration: const BoxDecoration(color: Color(0xFF15110D)),
            child: Row(children: [
              const Icon(Icons.soup_kitchen, color: Brand.saffron, size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Text(s.t('kds_title'),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 18)),
              ),
              ListenableBuilder(
                listenable: app.sync,
                builder: (context, _) {
                  final sync = app.sync;
                  if (sync.standalone) return const SizedBox.shrink();
                  final live = sync.online;
                  final since = sync.lastSyncAt == null ? '' : DateFormat('h:mm a').format(sync.lastSyncAt!.toLocal());
                  return Pill(live ? s.t('kds_live') : s.f('kds_offline_since', {'t': since}),
                      color: live ? const Color(0xFF5BC27F) : const Color(0xFFFF6B5E), icon: live ? Icons.wifi : Icons.wifi_off);
                },
              ),
              const SizedBox(width: 12),
              StreamBuilder(
                stream: Stream.periodic(const Duration(seconds: 15)),
                builder: (context, _) => Text(DateFormat('h:mm a').format(DateTime.now()),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 18)),
              ),
              PopupMenuButton<String>(
                key: const Key('kds_menu'),
                icon: const Icon(Icons.more_vert, color: Colors.white),
                onSelected: (v) {
                  if (v == 'exit') _exit(context);
                  if (v == 'lang') app.setLang(app.lang == 'en' ? 'hi' : 'en');
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'lang', child: Text(app.lang == 'en' ? 'हिन्दी' : 'English')),
                  PopupMenuItem(key: const Key('kds_exit'), value: 'exit', child: Text(s.t('kds_exit'))),
                ],
              ),
            ]),
          ),
          if (app.sync.standalone)
            Container(
              width: double.infinity,
              color: const Color(0xFF3A2A12),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(s.t('kds_standalone_hint'), style: const TextStyle(color: Color(0xFFFFD596), fontSize: 13)),
            ),
          const Expanded(child: KitchenBoard(kitchenMode: true)),
        ]),
      ),
    );
  }
}
