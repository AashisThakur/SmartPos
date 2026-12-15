import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart' show rupees;
import '../platform/alert.dart';
import '../services/inventory.dart';
import '../services/kitchen.dart';
import '../services/pos_service.dart';
import '../services/sync_service.dart';
import 'audit_screen.dart';
import 'bills_screen.dart';
import 'dashboard_screen.dart';
import 'eod_screen.dart';
import 'kitchen_screen.dart';
import 'stock_screen.dart';
import 'login_screen.dart';
import 'menu_screen.dart';
import 'online_screen.dart';
import 'order_screen.dart';
import 'settings_screen.dart';
import 'staff_screen.dart';
import 'tables_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

class _Dest {
  const _Dest(this.key, this.icon, this.builder, {this.minRole = 'captain'});
  final String key;
  final IconData icon;
  final Widget Function() builder;
  final String minRole;
}

final _dests = <_Dest>[
  _Dest('nav_tables', Icons.table_restaurant_outlined, () => const TablesScreen()),
  _Dest('nav_online', Icons.delivery_dining_outlined, () => const OnlineScreen(), minRole: 'cashier'),
  _Dest('nav_bills', Icons.receipt_long_outlined, () => const BillsScreen(), minRole: 'cashier'),
  _Dest('nav_dashboard', Icons.insights_outlined, () => const DashboardScreen(), minRole: 'manager'),
  _Dest('nav_reports', Icons.summarize_outlined, () => const EodScreen(), minRole: 'manager'),
  _Dest('nav_menu', Icons.restaurant_menu_outlined, () => const MenuScreen(), minRole: 'manager'),
  _Dest('nav_stock', Icons.inventory_2_outlined, () => const StockScreen(), minRole: 'cashier'),
  _Dest('nav_staff', Icons.badge_outlined, () => const StaffScreen(), minRole: 'manager'),
  _Dest('nav_audit', Icons.policy_outlined, () => const AuditScreen(), minRole: 'manager'),
  // after the owner's screens, so Dashboard stays a phone tab; cashiers and captains still get it as a tab
  _Dest('nav_kitchen', Icons.soup_kitchen_outlined, () => const KitchenBoard()),
  _Dest('nav_settings', Icons.tune_outlined, () => const SettingsScreen()),
];

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _announced = <String>{};
  SyncService? _sync;
  int _waiting = 0;
  StreamSubscription<Map<String, List<KitchenTicket>>>? _readySub;
  StreamSubscription<List<StockRow>>? _stockSub;
  int _lowStock = 0;

  /// Numbers on the menu: new online orders, stock running low.
  Map<String, int> get _badges => {'nav_online': _waiting, 'nav_stock': _lowStock};
  Set<String>? _readyKots;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sync = context.app.sync;
    if (sync != _sync) {
      _sync?.removeListener(_onSync);
      _sync = sync..addListener(_onSync);
    }
    // a read error only means no food-ready messages; the kitchen screen shows it
    _stockSub ??= context.app.pos.inventory.watchStock().listen((rows) {
      final low = rows.where((r) => r.isLow).length;
      if (low != _lowStock && mounted) setState(() => _lowStock = low);
    }, onError: (Object e) => debugPrint('Stock: $e'));
    _readySub ??= context.app.kitchen.watchReady().listen(_onFoodReady, onError: (Object e) => debugPrint('Food ready: $e'));
  }

  /// Food the kitchen marked ready: tell the waiter, unless they are looking
  /// at the kitchen screen already.
  void _onFoodReady(Map<String, List<KitchenTicket>> ready) {
    final tickets = [for (final l in ready.values) ...l];
    final ids = {for (final t in tickets) t.kot.id};
    final known = _readyKots;
    _readyKots = ids;
    if (known == null || !mounted) return; // what was ready before signing in
    final fresh = tickets.where((t) => !known.contains(t.kot.id)).toList();
    if (fresh.isEmpty) return;
    final app = context.app;
    final dests = _dests.where((d) => Perms.rank(app.user!.role) >= Perms.rank(d.minRole)).toList();
    if (_index < dests.length && dests[_index].key == 'nav_kitchen') return;
    beep();
    final t = fresh.first;
    final s = context.s;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      width: context.snackWidth,
      duration: const Duration(seconds: 8),
      backgroundColor: Brand.success,
      content: Text(s.f('kds_food_ready', {'place': ticketPlace(context, t), 'n': t.kot.kotNo}),
          style: const TextStyle(fontWeight: FontWeight.w700)),
      action: SnackBarAction(
        label: s.t('kds_served'),
        textColor: Colors.white,
        onPressed: () => app.kitchenServed(fresh),
      ),
    ));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final app = context.app;
      final screen = app.initialScreen, table = app.initialTable;
      app.initialScreen = app.initialTable = null;
      if (screen != null) {
        final dests = _dests.where((d) => Perms.rank(app.user!.role) >= Perms.rank(d.minRole)).toList();
        final i = dests.indexWhere((d) => d.key == 'nav_$screen');
        if (i >= 0) setState(() => _index = i);
      }
      if (table != null) {
        final t = await (app.db.select(app.db.restaurantTables)..where((x) => x.name.equals(table))).getSingleOrNull();
        if (t == null || !mounted) return;
        final o = await app.pos.openOrderForTable(t.id);
        if (!mounted) return;
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderScreen(table: t, existing: o)));
      }
    });
  }

  @override
  void dispose() {
    _readySub?.cancel();
    _stockSub?.cancel();
    _sync?.removeListener(_onSync);
    super.dispose();
  }

  /// A new Zomato, Swiggy or WhatsApp order rings and offers to open it.
  void _onSync() {
    final sync = _sync!;
    if (sync.newOnlineCount != _waiting && mounted) setState(() => _waiting = sync.newOnlineCount); // badges
    final fresh = sync.onlineOrders.where((o) => o.isNew && !_announced.contains(o.id)).toList();
    if (fresh.isEmpty || !mounted) return;
    _announced.addAll(fresh.map((o) => o.id));
    final user = context.app.user;
    if (user == null || Perms.rank(user.role) < Perms.rank('cashier')) return;
    beep();
    final o = fresh.first;
    final s = context.s;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      width: context.snackWidth,
      duration: const Duration(seconds: 10),
      backgroundColor: channelColor(o.channel),
      content: Text(s.f('online_new_alert', {'channel': o.channelName, 'ref': o.externalId, 'amount': rupees(o.totalPaise, decimals: false)}),
          style: const TextStyle(fontWeight: FontWeight.w700)),
      action: SnackBarAction(
        label: s.t('online_view'),
        textColor: Colors.white,
        onPressed: () {
          final dests = _dests.where((d) => Perms.rank(user.role) >= Perms.rank(d.minRole)).toList();
          final i = dests.indexWhere((d) => d.key == 'nav_online');
          if (i >= 0 && mounted) setState(() => _index = i);
        },
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final user = app.user!;
    final dests = _dests.where((d) => Perms.rank(user.role) >= Perms.rank(d.minRole)).toList();
    if (_index >= dests.length) _index = 0;
    final current = dests[_index];
    final page = AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      child: KeyedSubtree(key: ValueKey(current.key), child: current.builder()),
    );
    if (context.compact) {
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            _TopBar(title: context.s.t(current.key), compact: true),
            const _OfflineBanner(),
            Expanded(child: page),
          ]),
        ),
        bottomNavigationBar:
            _BottomNav(dests: dests, index: _index, badges: _badges, onTap: (i) => setState(() => _index = i)),
      );
    }
    return Scaffold(
      body: Row(children: [
        _Sidebar(
          dests: dests,
          index: _index,
          badges: _badges,
          onTap: (i) => setState(() => _index = i),
        ),
        Expanded(
          child: Column(children: [
            _TopBar(title: context.s.t(current.key)),
            const _OfflineBanner(),
            Expanded(child: page),
          ]),
        ),
      ]),
    );
  }
}

/// Phone navigation: the first screens as tabs, the rest under "More".
class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.dests, required this.index, required this.badges, required this.onTap});
  final List<_Dest> dests;
  final int index;
  final Map<String, int> badges;
  final ValueChanged<int> onTap;

  static const _tabs = 4;

  Future<void> _more(BuildContext context) async {
    final app = context.app;
    final user = app.user!;
    final s = context.s;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(
            leading: Avatar(user, size: 36),
            title: Text(user.name, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(app.role(user.role)),
          ),
          const Divider(),
          for (var i = _tabs; i < dests.length; i++)
            ListTile(
              key: Key('more_${dests[i].key}'),
              leading: Icon(dests[i].icon, color: i == index ? Brand.maroon : Brand.muted),
              title: Text(s.t(dests[i].key),
                  style: TextStyle(fontWeight: i == index ? FontWeight.w800 : FontWeight.w600, color: i == index ? Brand.maroon : null)),
              selected: i == index,
              onTap: () => Navigator.pop(ctx, i),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout, color: Brand.danger),
            title: Text(s.t('logout'), style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            onTap: () => Navigator.pop(ctx, -1),
          ),
        ]),
      ),
    );
    if (picked == null) return;
    if (picked < 0) {
      app.logout();
    } else {
      onTap(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final overflow = dests.length > _tabs + 1;
    final shown = overflow ? dests.take(_tabs).toList() : dests;
    final selected = overflow && index >= _tabs ? _tabs : index;
    Widget icon(_Dest d, Color c) => (badges[d.key] ?? 0) > 0
        ? Badge(label: Text('${badges[d.key]}'), child: Icon(d.icon, color: c))
        : Icon(d.icon, color: c);
    return NavigationBar(
      height: 66,
      backgroundColor: Colors.white,
      indicatorColor: Brand.saffronSoft,
      surfaceTintColor: Colors.white,
      selectedIndex: selected,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      onDestinationSelected: (i) => i < shown.length ? onTap(i) : _more(context),
      destinations: [
        for (final d in shown)
          NavigationDestination(
            icon: icon(d, Brand.muted),
            selectedIcon: icon(d, Brand.maroon),
            label: s.t(d.key),
          ),
        if (overflow)
          NavigationDestination(
            key: const Key('nav_more'),
            icon: const Icon(Icons.menu, color: Brand.muted),
            selectedIcon: const Icon(Icons.menu, color: Brand.maroon),
            label: s.t('more'),
          ),
      ],
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.dests, required this.index, required this.badges, required this.onTap});
  final List<_Dest> dests;
  final int index;
  final Map<String, int> badges;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final user = app.user!;
    return Container(
      width: 104,
      decoration: const BoxDecoration(
        gradient: LinearGradient(colors: [Brand.maroon, Brand.maroonDark], begin: Alignment.topCenter, end: Alignment.bottomCenter),
      ),
      child: SafeArea(
        child: Column(children: [
          const SizedBox(height: 18),
          const BrandMarkIcon(),
          const SizedBox(height: 22),
          Expanded(
            // shorter items when they would not all fit (an 800 px tall laptop or tablet)
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                child: Column(children: [
                  for (var i = 0; i < dests.length; i++)
                    _NavItem(
                      icon: dests[i].icon,
                      badge: badges[dests[i].key] ?? 0,
                      label: context.s.t(dests[i].key),
                      selected: i == index,
                      dense: box.maxHeight < dests.length * _NavItem.height,
                      onTap: () => onTap(i),
                    ),
                ]),
              ),
            ),
          ),
          Tooltip(
            message: '${user.name} · ${app.role(user.role)}',
            child: Avatar(user, size: 42),
          ),
          const SizedBox(height: 6),
          Text(user.name, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
          IconButton(
            tooltip: context.s.t('logout'),
            onPressed: app.logout,
            icon: const Icon(Icons.logout, color: Brand.saffronSoft, size: 20),
          ),
          const SizedBox(height: 10),
        ]),
      ),
    );
  }
}

class BrandMarkIcon extends StatelessWidget {
  const BrandMarkIcon({super.key});
  @override
  Widget build(BuildContext context) => const BrandMark(size: 48, light: true, showText: false);
}

class _NavItem extends StatelessWidget {
  const _NavItem(
      {required this.icon, required this.label, required this.selected, required this.onTap, this.badge = 0, this.dense = false});
  final IconData icon;
  final int badge;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool dense;

  /// Height of a normal (not dense) item with a one-line label.
  static const height = 80.0;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: dense ? 1 : 4),
        child: Material(
          color: selected ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(vertical: dense ? 5 : 12),
              child: Column(children: [
                Badge(
                  isLabelVisible: badge > 0,
                  label: Text('$badge'),
                  child: Icon(icon, color: selected ? Brand.saffron : Colors.white70, size: dense ? 22 : 26),
                ),
                SizedBox(height: dense ? 3 : 5),
                Text(label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: TextStyle(
                        color: selected ? Colors.white : Colors.white70,
                        fontSize: 12,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
              ]),
            ),
          ),
        ),
      );
}

class _TopBar extends StatefulWidget {
  const _TopBar({required this.title, this.compact = false});
  final String title;
  final bool compact;
  @override
  State<_TopBar> createState() => _TopBarState();
}

class _TopBarState extends State<_TopBar> {
  late Timer _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final now = DateTime.now();
    if (widget.compact) {
      return Container(
        height: 56,
        padding: const EdgeInsets.only(left: 16, right: 12),
        decoration: const BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: Brand.line))),
        child: Row(children: [
          Expanded(
            child: Text(widget.title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleLarge),
          ),
          ListenableBuilder(listenable: app.sync, builder: (context, _) => _SyncPill(compact: true)),
          const SizedBox(width: 10),
          Text(DateFormat('hh:mm a').format(now), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
        ]),
      );
    }
    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.line))),
      child: Row(children: [
        Text(widget.title, style: Theme.of(context).textTheme.headlineSmall),
        const Spacer(),
        ListenableBuilder(listenable: app.sync, builder: (context, _) => _SyncPill()),
        const SizedBox(width: 18),
        Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(DateFormat('hh:mm a').format(now), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
          Text(DateFormat('EEE, d MMM', app.lang).format(now), style: const TextStyle(color: Brand.muted, fontSize: 12)),
        ]),
      ]),
    );
  }
}

class _SyncPill extends StatelessWidget {
  const _SyncPill({this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final sync = context.app.sync;
    final s = context.s;
    if (sync.standalone) {
      return compact
          ? Tooltip(message: s.t('standalone_mode'), child: const Icon(Icons.storage_outlined, color: Brand.muted, size: 20))
          : Pill(s.t('standalone_mode'), color: Brand.muted, icon: Icons.storage_outlined);
    }
    final color = sync.online ? Brand.success : Brand.saffron;
    final label = sync.busy
        ? '${s.t('sync')}…'
        : sync.pending > 0
            ? s.f('pending_changes', {'n': sync.pending})
            : s.t(sync.online ? 'all_synced' : 'offline');
    final icon = sync.online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined;
    return InkWell(
      onTap: sync.syncNow,
      borderRadius: BorderRadius.circular(999),
      child: compact && sync.pending == 0 && !sync.busy
          ? Tooltip(message: label, child: Padding(padding: const EdgeInsets.all(6), child: Icon(icon, color: color, size: 22)))
          : ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 150 : 400),
              child: Pill(label, color: color, icon: icon),
            ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();
  @override
  Widget build(BuildContext context) {
    final sync = context.app.sync;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) => !sync.showOfflineWarning
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              color: Brand.saffronSoft,
              padding: EdgeInsets.symmetric(horizontal: context.compact ? 14 : 28, vertical: 10),
              child: Row(children: [
                const Icon(Icons.warning_amber_rounded, color: Brand.saffron),
                const SizedBox(width: 10),
                Expanded(child: Text(context.s.f('offline_warning', {'d': sync.daysSinceSync ?? 0}))),
              ]),
            ),
    );
  }
}
