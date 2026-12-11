import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/db.dart';
import 'theme.dart';
import 'widgets/common.dart';

class AuditScreen extends StatefulWidget {
  const AuditScreen({super.key});
  @override
  State<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<AuditScreen> {
  int? _broken;
  int _count = 0;
  bool _checked = false;
  bool _hideLogins = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _verify());
  }

  Future<void> _verify() async {
    final app = context.app;
    final b = await app.pos.verifyAuditChain();
    final n = await app.db.select(app.db.auditLog).get();
    if (mounted) {
      setState(() {
        _broken = b;
        _count = n.length;
        _checked = true;
      });
    }
  }

  static const _icons = {
    'bill_created': (Icons.receipt_long, Brand.success),
    'bill_voided': (Icons.block, Brand.danger),
    'kot_item_cancelled': (Icons.remove_shopping_cart_outlined, Brand.danger),
    'item_added': (Icons.add_circle_outline, Color(0xFF2477BD)),
    'item_updated': (Icons.edit_outlined, Color(0xFF2477BD)),
    'category_added': (Icons.create_new_folder_outlined, Color(0xFF2477BD)),
    'category_updated': (Icons.folder_outlined, Color(0xFF2477BD)),
    'menu_imported': (Icons.table_view_outlined, Color(0xFF2477BD)),
    'table_added': (Icons.table_restaurant_outlined, Color(0xFF8455C7)),
    'table_updated': (Icons.table_restaurant_outlined, Color(0xFF8455C7)),
    'gst_rate_changed': (Icons.percent, Color(0xFF8455C7)),
    'user_added': (Icons.person_add_alt_1_outlined, Color(0xFF2477BD)),
    'user_updated': (Icons.manage_accounts_outlined, Color(0xFF8455C7)),
    'login': (Icons.login, Brand.muted),
  };

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final db = app.db;
    final compact = context.compact;
    final hide = FilterChip(
      label: const Text('Hide logins'),
      selected: _hideLogins,
      onSelected: (v) => setState(() => _hideLogins = v),
    );
    final Widget? verify = !_checked
        ? null
        : Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: (_broken == null ? Brand.success : Brand.danger).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: (_broken == null ? Brand.success : Brand.danger).withValues(alpha: 0.4)),
                ),
                child: Row(children: [
                  Icon(_broken == null ? Icons.verified : Icons.gpp_bad, color: _broken == null ? Brand.success : Brand.danger),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _broken == null ? s.f('chain_ok', {'n': _count}) : s.f('chain_broken', {'n': _broken!}),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton.icon(onPressed: _verify, icon: const Icon(Icons.refresh), label: const Text('Verify')),
                ]),
              );
    return Column(children: [
      Padding(
        padding: compact ? const EdgeInsets.fromLTRB(14, 14, 14, 10) : const EdgeInsets.fromLTRB(28, 22, 28, 12),
        child: compact
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (verify != null) ...[verify, const SizedBox(height: 10)],
                hide,
              ])
            : Row(children: [
                if (verify != null) Expanded(child: verify),
                const SizedBox(width: 16),
                hide,
              ]),
      ),
      Expanded(
        child: StreamBuilder<List<User>>(
          stream: db.select(db.users).watch(),
          builder: (context, uSnap) {
            final names = {for (final u in uSnap.data ?? const <User>[]) u.id: u.name};
            final q = db.select(db.auditLog)
              ..orderBy([(a) => OrderingTerm.desc(a.createdAt)])
              ..limit(300);
            if (_hideLogins) q.where((a) => a.action.isNotValue('login'));
            return StreamBuilder<List<AuditEntry>>(
              stream: q.watch(),
              builder: (context, snap) {
                final rows = snap.data ?? const <AuditEntry>[];
                if (rows.isEmpty) return EmptyState(icon: Icons.policy_outlined, text: s.t('no_data'));
                return ListView.separated(
                  padding: compact ? const EdgeInsets.fromLTRB(14, 0, 14, 24) : const EdgeInsets.fromLTRB(28, 0, 28, 30),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final r = rows[i];
                    final (icon, color) = _icons[r.action] ?? (Icons.history, Brand.muted);
                    return Card(
                      child: ListTile(
                        leading: CircleAvatar(backgroundColor: color.withValues(alpha: 0.12), child: Icon(icon, color: color, size: 20)),
                        title: Text('${r.action.replaceAll('_', ' ')} · ${names[r.userId] ?? r.userId}',
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(
                          [
                            if (compact) '${DateFormat('dd MMM, hh:mm a').format(r.createdAt.toLocal())} · #${r.hash.substring(0, 10)}',
                            if (r.beforeJson != null) 'before ${r.beforeJson}',
                            if (r.afterJson != null) 'after ${r.afterJson}',
                          ].join('\n'),
                          style: const TextStyle(fontFamily: 'RobotoMono', fontSize: 12),
                        ),
                        trailing: compact ? null : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(DateFormat('dd MMM, hh:mm a').format(r.createdAt.toLocal())),
                          Text('#${r.hash.substring(0, 10)}', style: const TextStyle(fontFamily: 'RobotoMono', color: Brand.muted, fontSize: 11)),
                        ]),
                      ),
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    ]);
  }
}
