import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/pos_service.dart';
import 'audit_screen.dart';
import 'bills_screen.dart';
import 'dashboard_screen.dart';
import 'eod_screen.dart';
import 'login_screen.dart';
import 'menu_screen.dart';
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
  _Dest('nav_bills', Icons.receipt_long_outlined, () => const BillsScreen(), minRole: 'cashier'),
  _Dest('nav_dashboard', Icons.insights_outlined, () => const DashboardScreen(), minRole: 'manager'),
  _Dest('nav_reports', Icons.summarize_outlined, () => const EodScreen(), minRole: 'manager'),
  _Dest('nav_menu', Icons.restaurant_menu_outlined, () => const MenuScreen(), minRole: 'manager'),
  _Dest('nav_staff', Icons.badge_outlined, () => const StaffScreen(), minRole: 'manager'),
  _Dest('nav_audit', Icons.policy_outlined, () => const AuditScreen(), minRole: 'manager'),
  _Dest('nav_settings', Icons.tune_outlined, () => const SettingsScreen()),
];

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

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
  Widget build(BuildContext context) {
    final app = context.app;
    final user = app.user!;
    final dests = _dests.where((d) => Perms.rank(user.role) >= Perms.rank(d.minRole)).toList();
    if (_index >= dests.length) _index = 0;
    final current = dests[_index];
    return Scaffold(
      body: Row(children: [
        _Sidebar(
          dests: dests,
          index: _index,
          onTap: (i) => setState(() => _index = i),
        ),
        Expanded(
          child: Column(children: [
            _TopBar(title: context.s.t(current.key)),
            const _OfflineBanner(),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: KeyedSubtree(key: ValueKey(current.key), child: current.builder()),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.dests, required this.index, required this.onTap});
  final List<_Dest> dests;
  final int index;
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
            child: SingleChildScrollView(
              child: Column(children: [
                for (var i = 0; i < dests.length; i++)
                  _NavItem(
                    icon: dests[i].icon,
                    label: context.s.t(dests[i].key),
                    selected: i == index,
                    onTap: () => onTap(i),
                  ),
              ]),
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
  const _NavItem({required this.icon, required this.label, required this.selected, required this.onTap});
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Material(
          color: selected ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(children: [
                Icon(icon, color: selected ? Brand.saffron : Colors.white70, size: 26),
                const SizedBox(height: 5),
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
  const _TopBar({required this.title});
  final String title;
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
  @override
  Widget build(BuildContext context) {
    final sync = context.app.sync;
    final s = context.s;
    if (sync.standalone) {
      return Pill(s.t('standalone_mode'), color: Brand.muted, icon: Icons.storage_outlined);
    }
    final color = sync.online ? Brand.success : Brand.saffron;
    final label = sync.busy
        ? '${s.t('sync')}…'
        : sync.pending > 0
            ? s.f('pending_changes', {'n': sync.pending})
            : s.t(sync.online ? 'all_synced' : 'offline');
    return InkWell(
      onTap: sync.syncNow,
      borderRadius: BorderRadius.circular(999),
      child: Pill(label, color: color, icon: sync.online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined),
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
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 10),
              child: Row(children: [
                const Icon(Icons.warning_amber_rounded, color: Brand.saffron),
                const SizedBox(width: 10),
                Expanded(child: Text(context.s.f('offline_warning', {'d': sync.daysSinceSync ?? 0}))),
              ]),
            ),
    );
  }
}
