import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/db.dart';
import '../services/pos_service.dart';
import 'theme.dart';
import 'widgets/common.dart';

/// Owners and managers add, rename and switch off tables. Tables are never
/// deleted, so old bills keep their table name.
class TableSetupScreen extends StatelessWidget {
  const TableSetupScreen({super.key});

  Future<void> _edit(BuildContext context, List<DiningTable> tables, {DiningTable? table}) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _TableDialog(table: table, tables: tables));
    if (saved == true && context.mounted) context.toast(context.s.t('table_saved'));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    return Scaffold(
      appBar: AppBar(title: Text(s.t('manage_tables'))),
      body: StreamBuilder<List<DiningTable>>(
        stream: app.pos.watchTables(activeOnly: false),
        builder: (context, snap) {
          final tables = snap.data ?? const <DiningTable>[];
          final areas = <String, List<DiningTable>>{};
          for (final t in tables) {
            areas.putIfAbsent(t.area, () => []).add(t);
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(28, 22, 28, 40),
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.info_outline, size: 18, color: Brand.muted),
                const SizedBox(width: 8),
                Expanded(child: Text(s.t('tables_info'), style: TextStyle(color: Brand.muted.withValues(alpha: 0.95)))),
                const SizedBox(width: 16),
                FilledButton.icon(
                  key: const Key('add_table'),
                  onPressed: () => _edit(context, tables),
                  icon: const Icon(Icons.add),
                  label: Text(s.t('add_table')),
                ),
              ]),
              for (final e in areas.entries) ...[
                const SizedBox(height: 22),
                Text(e.key.isEmpty ? s.t('nav_tables') : e.key, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Column(children: [
                    for (final (i, t) in e.value.indexed) ...[
                      if (i > 0) const Divider(),
                      Opacity(
                        opacity: t.active ? 1 : 0.55,
                        child: ListTile(
                          leading: const Icon(Icons.table_restaurant_outlined),
                          title: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text(s.f('seats', {'n': t.seats})),
                          onTap: () => _edit(context, tables, table: t),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (!t.active) Pill(s.t('staff_inactive'), color: Brand.muted),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: s.t('edit_table'),
                              onPressed: () => _edit(context, tables, table: t),
                              icon: const Icon(Icons.edit_outlined, size: 18),
                            ),
                            Switch(
                              value: t.active,
                              activeTrackColor: Brand.maroon,
                              onChanged: (v) async {
                                try {
                                  await app.pos.saveTable(
                                      table: t, name: t.name, area: t.area, seats: t.seats, active: v, by: app.user!);
                                } on PosException catch (e) {
                                  if (context.mounted) context.toast(s.t(e.code), error: true);
                                }
                              },
                            ),
                          ]),
                        ),
                      ),
                    ],
                  ]),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _TableDialog extends StatefulWidget {
  const _TableDialog({this.table, required this.tables});
  final DiningTable? table; // null = add
  final List<DiningTable> tables;
  @override
  State<_TableDialog> createState() => _TableDialogState();
}

class _TableDialogState extends State<_TableDialog> {
  late final _name = TextEditingController(text: widget.table?.name ?? _suggestName());
  late final _area = TextEditingController(text: widget.table?.area ?? _lastArea());
  late final _seats = TextEditingController(
      text: '${widget.table?.seats ?? widget.tables.where((t) => t.active).lastOrNull?.seats ?? 4}');
  final _count = TextEditingController(text: '1');
  String? _error;
  bool _saving = false;

  bool get _isNew => widget.table == null;

  String _lastArea() => widget.tables.where((t) => t.active).lastOrNull?.area ?? '';

  /// T7 after T6, so adding tables one after another needs no typing.
  String _suggestName() {
    final last = widget.tables.where((t) => t.active).lastOrNull?.name;
    final m = last == null ? null : RegExp(r'^(.*?)(\d+)$').firstMatch(last);
    return m == null ? '' : '${m.group(1)}${int.parse(m.group(2)!) + 1}';
  }

  /// Names for [n] new tables: "T5" x3 gives T5, T6, T7; "Patio" x3 gives Patio 1..3.
  static List<String> namesFor(String name, int n) {
    final t = name.trim();
    if (n <= 1) return [t];
    final m = RegExp(r'^(.*?)(\d+)$').firstMatch(t);
    if (m == null) return [for (var i = 1; i <= n; i++) '$t $i'];
    final start = int.parse(m.group(2)!);
    return [for (var i = 0; i < n; i++) '${m.group(1)}${start + i}'];
  }

  Future<void> _save() async {
    final app = context.app;
    final s = context.s;
    final seats = int.tryParse(_seats.text.trim());
    final count = _isNew ? (int.tryParse(_count.text.trim()) ?? 0) : 1;
    if (seats == null) return setState(() => _error = s.t('seats_invalid'));
    if (count < 1 || count > 50) return setState(() => _error = s.t('table_count_invalid'));
    setState(() {
      _saving = true;
      _error = null;
    });
    var added = 0;
    try {
      for (final name in namesFor(_name.text, count)) {
        await app.pos.saveTable(
          table: widget.table,
          name: name,
          area: _area.text,
          seats: seats,
          active: widget.table?.active,
          by: app.user!,
        );
        added++;
      }
      if (mounted) Navigator.pop(context, true);
    } on PosException catch (e) {
      // tables added before the error stay; say how many
      if (mounted) setState(() => _error = added == 0 ? s.t(e.code) : '${s.f('tables_added', {'n': added})}. ${s.t(e.code)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final areas = {for (final t in widget.tables) if (t.area.isNotEmpty) t.area};
    final digits = [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(2)];
    return AlertDialog(
      title: Text(s.t(_isNew ? 'add_table' : 'edit_table')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              key: const Key('table_name'),
              controller: _name,
              autofocus: true,
              maxLength: 20,
              decoration: InputDecoration(labelText: s.t('table_name')),
            ),
            TextField(
              key: const Key('table_area'),
              controller: _area,
              maxLength: 30,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: s.t('table_area')),
            ),
            if (areas.isNotEmpty)
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final a in areas)
                  ActionChip(label: Text(a), onPressed: () => setState(() => _area.text = a)),
              ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  key: const Key('table_seats'),
                  controller: _seats,
                  keyboardType: TextInputType.number,
                  inputFormatters: digits,
                  decoration: InputDecoration(labelText: s.t('table_seats')),
                ),
              ),
              if (_isNew) ...[
                const SizedBox(width: 16),
                Expanded(
                  child: TextField(
                    key: const Key('table_count'),
                    controller: _count,
                    keyboardType: TextInputType.number,
                    inputFormatters: digits,
                    decoration: InputDecoration(labelText: s.t('table_count'), helperText: s.t('table_count_help')),
                  ),
                ),
              ],
            ]),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('table_save'), onPressed: _saving ? null : _save, child: Text(s.t('save'))),
      ],
    );
  }
}
