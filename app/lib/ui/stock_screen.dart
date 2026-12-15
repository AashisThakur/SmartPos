import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../services/inventory.dart';
import '../services/pos_service.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets/common.dart';

String _qty(BuildContext context, int qty, String unit) => formatQty(qty, unit, pcs: context.s.t('pcs'));

String _typed(int qty, String unit) {
  if (unit == 'pcs') return '$qty';
  final v = qty / 1000;
  return v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';
}

/// Stock: counted dishes and raw materials with what is left, low stock,
/// purchases, things made, wastage and counts.
class StockScreen extends StatefulWidget {
  const StockScreen({super.key});
  @override
  State<StockScreen> createState() => _StockScreenState();
}

class _StockScreenState extends State<StockScreen> {
  String _filter = 'all';

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final manager = Perms.canEditMenu(app.user!.role);
    return StreamBuilder<List<StockRow>>(
      stream: app.pos.inventory.watchStock(),
      builder: (context, snap) {
        final all = snap.data ?? const <StockRow>[];
        final low = all.where((r) => r.isLow).length;
        final value = all.fold<int>(0, (a, r) => a + r.valuePaise);
        final rows = switch (_filter) {
          'low' => all.where((r) => r.isLow),
          'dish' => all.where((r) => r.isDish),
          'raw' => all.where((r) => !r.isDish),
          _ => all,
        }
            .toList()
          ..sort((a, b) => a.isLow == b.isLow ? a.item.name.compareTo(b.item.name) : (a.isLow ? -1 : 1));
        return ListView(padding: context.pagePadding, children: [
          InfoHeader(text: s.t('stock_info'), actions: [
            if (manager)
              FilledButton.icon(
                key: const Key('stock_add'),
                onPressed: () => showDialog(context: context, builder: (_) => const StockItemDialog()),
                icon: const Icon(Icons.add),
                label: Text(s.t('stock_add')),
              ),
            if (manager)
              OutlinedButton.icon(
                key: const Key('stock_track_dish'),
                onPressed: () => _pickDish(context),
                icon: const Icon(Icons.bakery_dining_outlined),
                label: Text(s.t('stock_track_dish')),
              ),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 10, children: [
            Pill(s.f('stock_n_items', {'n': all.length}), icon: Icons.inventory_2_outlined),
            Pill(s.f('stock_n_low', {'n': low}), icon: Icons.warning_amber_rounded, color: low > 0 ? Brand.danger : Brand.success),
            if (manager && value > 0) Pill('${s.t('stock_value')}: ${rupees(value, decimals: false)}', icon: Icons.currency_rupee, color: Brand.muted),
          ]),
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Segmented<String>(
              value: _filter,
              options: {
                'all': s.t('stock_all'),
                'low': s.t('stock_low'),
                'dish': s.t('stock_dishes'),
                'raw': s.t('stock_raw'),
              },
              onChanged: (v) => setState(() => _filter = v),
            ),
          ),
          const SizedBox(height: 14),
          if (snap.hasData && all.isEmpty)
            EmptyState(icon: Icons.inventory_2_outlined, text: s.t('stock_empty'))
          else
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _StockTile(row: rows[i], onTap: () => showDialog(context: context, builder: (_) => _StockItemSheet(row: rows[i]))),
                ],
              ]),
            ),
        ]);
      },
    );
  }

  Future<void> _pickDish(BuildContext context) async {
    final app = context.app;
    final dishes = await (app.db.select(app.db.items)..where((i) => i.active.equals(true))).get();
    if (!context.mounted) return;
    final dish = await showDialog<MenuItem>(context: context, builder: (_) => _DishPicker(dishes: dishes));
    if (dish != null && context.mounted) await showDialog(context: context, builder: (_) => DishStockDialog(dish: dish));
  }
}

class _StockTile extends StatelessWidget {
  const _StockTile({required this.row, required this.onTap});
  final StockRow row;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final r = row;
    final name = context.app.lang == 'hi' && r.item.nameHi.isNotEmpty ? r.item.nameHi : r.item.name;
    final color = r.qty <= 0 ? Brand.danger : (r.isLow ? const Color(0xFFB4610E) : Brand.ink);
    return InkWell(
      key: Key('stock_row_${r.item.name}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: r.isDish ? Brand.saffronSoft : Brand.sand, borderRadius: BorderRadius.circular(10)),
            child: Icon(r.isDish ? Icons.bakery_dining_outlined : Icons.scale_outlined, color: r.isDish ? Brand.saffron : Brand.muted, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const SizedBox(height: 2),
              Text(
                [
                  r.isDish ? s.t('stock_counted_dish') : s.t('stock_raw_one'),
                  if (r.item.lowLevel > 0) s.f('stock_low_at', {'q': _qty(context, r.item.lowLevel, r.item.unit)}),
                  if (r.item.stopAtZero) s.t('stock_stops_at_zero'),
                ].join(' · '),
                style: const TextStyle(color: Brand.muted, fontSize: 12.5),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(_qty(context, r.qty, r.item.unit),
                key: Key('stock_qty_${r.item.name}'), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: color)),
            if (r.isLow)
              Text(r.qty <= 0 ? s.t('stock_out') : s.t('stock_low'),
                  style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
          ]),
        ]),
      ),
    );
  }
}

/// One stock item: what is left, its actions and recent changes.
class _StockItemSheet extends StatelessWidget {
  const _StockItemSheet({required this.row});
  final StockRow row;

  Future<void> _do(BuildContext context, Future<void> Function() f, String done) async {
    final messenger = ScaffoldMessenger.of(context);
    final s = context.s;
    final width = context.snackWidth;
    try {
      await f();
      if (context.mounted) Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text(done), width: width));
    } on PosException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(s.t(e.code)), backgroundColor: Brand.danger, width: width));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final inv = app.pos.inventory;
    final user = app.user!;
    final manager = Perms.canEditMenu(user.role);
    final it = row.item;
    final unit = it.unit;
    final costLine = it.costQty > 0 && it.costPaise > 0
        ? s.f('stock_last_cost', {
            'price': rupees((it.costPaise * (unit == 'pcs' ? 1 : 1000) / it.costQty).round()),
            'unit': unit == 'pcs' ? s.t('pcs_one') : inputUnit(unit),
          })
        : null;
    final kinds = {
      'sale': (s.t('stock_kind_sale'), Icons.receipt_long_outlined),
      'void': (s.t('stock_kind_void'), Icons.undo),
      'purchase': (s.t('stock_kind_purchase'), Icons.local_shipping_outlined),
      'wastage': (s.t('stock_kind_wastage'), Icons.delete_outline),
      'count': (s.t('stock_kind_count'), Icons.fact_check_outlined),
      'production': (s.t('stock_kind_production'), Icons.bakery_dining_outlined),
      'used': (s.t('stock_kind_used'), Icons.blender_outlined),
    };
    return AlertDialog(
      title: Text(app.lang == 'hi' && it.nameHi.isNotEmpty ? it.nameHi : it.name),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_qty(context, row.qty, unit),
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: row.qty <= 0 ? Brand.danger : Brand.maroon)),
            Text(
                [
                  if (it.lowLevel > 0) s.f('stock_low_at', {'q': _qty(context, it.lowLevel, unit)}),
                  ?costLine,
                ].join(' · '),
                style: const TextStyle(color: Brand.muted)),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (manager)
                FilledButton.icon(
                  key: const Key('stock_purchase'),
                  icon: const Icon(Icons.local_shipping_outlined, size: 18),
                  label: Text(s.t('stock_purchase')),
                  onPressed: () async {
                    final r = await showDialog<_QtyResult>(
                        context: context, builder: (_) => _QtyDialog(kind: 'purchase', item: it, current: row.qty));
                    if (r != null && context.mounted) {
                      await _do(context, () => inv.purchase(it, r.qty, user, costPaise: r.costPaise, supplier: r.text),
                          s.f('stock_done_purchase', {'q': _qty(context, r.qty, unit)}));
                    }
                  },
                ),
              if (row.isDish)
                FilledButton.tonalIcon(
                  key: const Key('stock_made'),
                  icon: const Icon(Icons.bakery_dining_outlined, size: 18),
                  label: Text(s.t('stock_made')),
                  onPressed: () async {
                    final r = await showDialog<_QtyResult>(
                        context: context, builder: (_) => _QtyDialog(kind: 'production', item: it, current: row.qty));
                    if (r != null && context.mounted) {
                      await _do(context, () => inv.production(it, r.qty, user), s.f('stock_done_made', {'q': _qty(context, r.qty, unit)}));
                    }
                  },
                ),
              OutlinedButton.icon(
                key: const Key('stock_wastage'),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(s.t('stock_wastage')),
                onPressed: () async {
                  final r = await showDialog<_QtyResult>(
                      context: context, builder: (_) => _QtyDialog(kind: 'wastage', item: it, current: row.qty));
                  if (r != null && context.mounted) {
                    await _do(context, () => inv.wastage(it, r.qty, r.text, user), s.f('stock_done_wastage', {'q': _qty(context, r.qty, unit)}));
                  }
                },
              ),
              if (manager)
                OutlinedButton.icon(
                  key: const Key('stock_count'),
                  icon: const Icon(Icons.fact_check_outlined, size: 18),
                  label: Text(s.t('stock_count')),
                  onPressed: () async {
                    final r = await showDialog<_QtyResult>(
                        context: context, builder: (_) => _QtyDialog(kind: 'count', item: it, current: row.qty));
                    if (r != null && context.mounted) {
                      final diff = r.qty - row.qty;
                      await _do(
                          context,
                          () => inv.count(it, r.qty, user, note: r.text),
                          diff == 0
                              ? s.t('stock_done_count_same')
                              : s.f('stock_done_count', {'q': '${diff > 0 ? '+' : ''}${_qty(context, diff, unit)}'}));
                    }
                  },
                ),
              if (manager)
                TextButton.icon(
                  key: const Key('stock_edit'),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: Text(s.t('edit')),
                  onPressed: () async {
                    Navigator.pop(context);
                    await showDialog(
                        context: context,
                        builder: (_) => row.dish != null ? DishStockDialog(dish: row.dish!) : StockItemDialog(item: it));
                  },
                ),
            ]),
            const SizedBox(height: 18),
            Text(s.t('stock_history'), style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            FutureBuilder<List<StockMove>>(
              future: inv.history(it.id),
              builder: (context, snap) {
                final moves = snap.data ?? const <StockMove>[];
                if (snap.hasData && moves.isEmpty) {
                  return Text(s.t('stock_no_history'), style: const TextStyle(color: Brand.muted));
                }
                return Column(children: [
                  for (final m in moves)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(children: [
                        Icon(kinds[m.kind]?.$2 ?? Icons.swap_vert, size: 18, color: Brand.muted),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text([kinds[m.kind]?.$1 ?? m.kind, if (m.note.isNotEmpty) m.note].join(' · '),
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text(DateFormat('d MMM, h:mm a').format(m.createdAt.toLocal()),
                                style: const TextStyle(color: Brand.muted, fontSize: 12)),
                          ]),
                        ),
                        Text('${m.qty > 0 ? '+' : ''}${_qty(context, m.qty, unit)}',
                            style: TextStyle(fontWeight: FontWeight.w800, color: m.qty > 0 ? Brand.success : Brand.danger)),
                      ]),
                    ),
                ]);
              },
            ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('close')))],
    );
  }
}

class _QtyResult {
  const _QtyResult(this.qty, {this.costPaise = 0, this.text = ''});
  final int qty;
  final int costPaise;
  final String text;
}

/// Quantity for a purchase, a batch made, wastage or a count.
class _QtyDialog extends StatefulWidget {
  const _QtyDialog({required this.kind, required this.item, required this.current});
  final String kind;
  final StockItem item;
  final int current;
  @override
  State<_QtyDialog> createState() => _QtyDialogState();
}

class _QtyDialogState extends State<_QtyDialog> {
  final _qty = TextEditingController();
  final _cost = TextEditingController();
  final _text = TextEditingController();
  String? _error;

  void _ok() {
    final s = context.s;
    final unit = widget.item.unit;
    final q = parseQty(_qty.text, unit);
    final count = widget.kind == 'count';
    if (q == null || q < 0 || (!count && q == 0)) {
      setState(() => _error = s.t(unit == 'pcs' ? 'stock_qty_whole' : 'stock_qty_invalid'));
      return;
    }
    var cost = 0;
    if (widget.kind == 'purchase' && _cost.text.trim().isNotEmpty) {
      final c = parseRupees(_cost.text.replaceAll(',', ''));
      if (c == null) {
        setState(() => _error = s.t('price_invalid'));
        return;
      }
      cost = c;
    }
    if (widget.kind == 'wastage' && _text.text.trim().isEmpty) {
      setState(() => _error = s.t('reason_required'));
      return;
    }
    Navigator.pop(context, _QtyResult(q, costPaise: cost, text: _text.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final unit = widget.item.unit;
    final typed = unit == 'pcs' ? s.t('pcs') : inputUnit(unit);
    final title = switch (widget.kind) {
      'purchase' => s.t('stock_purchase'),
      'production' => s.t('stock_made'),
      'wastage' => s.t('stock_wastage'),
      _ => s.t('stock_count'),
    };
    return AlertDialog(
      title: Text('$title · ${widget.item.name}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (widget.kind == 'count')
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(s.f('stock_records_say', {'q': formatQty(widget.current, unit, pcs: s.t('pcs'))}),
                  style: const TextStyle(color: Brand.muted)),
            ),
          TextField(
            key: const Key('stock_qty_field'),
            controller: _qty,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
                labelText: widget.kind == 'count' ? s.t('stock_counted_now') : s.t('stock_quantity'), suffixText: typed),
            onSubmitted: (_) => _ok(),
          ),
          if (widget.kind == 'purchase') ...[
            const SizedBox(height: 12),
            TextField(
              key: const Key('stock_cost_field'),
              controller: _cost,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: s.t('stock_cost_total'), prefixText: '₹ '),
            ),
            const SizedBox(height: 12),
            TextField(controller: _text, decoration: InputDecoration(labelText: s.t('stock_supplier'))),
          ],
          if (widget.kind == 'wastage') ...[
            const SizedBox(height: 12),
            TextField(
                key: const Key('stock_reason_field'), controller: _text, decoration: InputDecoration(labelText: s.t('reason'))),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final k in ['stock_reason_spoiled', 'stock_reason_dropped', 'stock_reason_staff', 'stock_reason_expired'])
                ActionChip(label: Text(s.t(k)), onPressed: () => setState(() => _text.text = s.t(k))),
            ]),
          ],
          if (widget.kind == 'count') ...[
            const SizedBox(height: 12),
            TextField(controller: _text, decoration: InputDecoration(labelText: s.t('stock_note'))),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('stock_qty_ok'), onPressed: _ok, child: Text(s.t('save'))),
      ],
    );
  }
}

/// Add or edit a raw material (or other stock not sold as a dish).
class StockItemDialog extends StatefulWidget {
  const StockItemDialog({super.key, this.item});
  final StockItem? item;
  @override
  State<StockItemDialog> createState() => _StockItemDialogState();
}

class _StockItemDialogState extends State<StockItemDialog> {
  late final _name = TextEditingController(text: widget.item?.name ?? '');
  late final _nameHi = TextEditingController(text: widget.item?.nameHi ?? '');
  late String _unit = widget.item?.unit ?? 'g';
  late final _low = TextEditingController(
      text: widget.item == null || widget.item!.lowLevel == 0 ? '' : _typed(widget.item!.lowLevel, widget.item!.unit));
  late bool _active = widget.item?.active ?? true;
  String? _error;

  Future<void> _save() async {
    final s = context.s;
    final low = _low.text.trim().isEmpty ? 0 : parseQty(_low.text, _unit);
    if (low == null || low < 0) {
      setState(() => _error = s.t(_unit == 'pcs' ? 'stock_qty_whole' : 'stock_qty_invalid'));
      return;
    }
    try {
      final saved = await context.app.pos.inventory.saveStockItem(
          existing: widget.item, name: _name.text, nameHi: _nameHi.text, unit: _unit, lowLevel: low, active: _active);
      if (mounted) Navigator.pop(context, saved);
    } on PosException catch (e) {
      setState(() => _error = s.t(e.code));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return AlertDialog(
      title: Text(widget.item == null ? s.t('stock_add') : widget.item!.name),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
                key: const Key('stock_name'),
                controller: _name,
                autofocus: widget.item == null,
                decoration: InputDecoration(labelText: s.t('stock_name_hint'))),
            const SizedBox(height: 12),
            TextField(controller: _nameHi, decoration: InputDecoration(labelText: s.t('name_hi'))),
            const SizedBox(height: 16),
            Text(s.t('stock_unit'), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Segmented<String>(
                value: _unit,
                options: {'g': s.t('stock_unit_kg'), 'ml': s.t('stock_unit_l'), 'pcs': s.t('stock_unit_pcs')},
                // the unit of existing stock cannot change: its history is in that unit
                onChanged: widget.item == null ? (v) => setState(() => _unit = v) : (_) {},
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('stock_low_field'),
              controller: _low,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                  labelText: s.t('stock_low_level'), suffixText: _unit == 'pcs' ? s.t('pcs') : inputUnit(_unit)),
            ),
            if (widget.item != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _active,
                activeTrackColor: Brand.maroon,
                title: Text(s.t('active')),
                onChanged: (v) => setState(() => _active = v),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('stock_item_save'), onPressed: _save, child: Text(s.t('save'))),
      ],
    );
  }
}

class _DishPicker extends StatefulWidget {
  const _DishPicker({required this.dishes});
  final List<MenuItem> dishes;
  @override
  State<_DishPicker> createState() => _DishPickerState();
}

class _DishPickerState extends State<_DishPicker> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final list = widget.dishes
        .where((d) => _q.isEmpty || d.name.toLowerCase().contains(_q) || d.nameHi.contains(_q))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return AlertDialog(
      title: Text(s.t('stock_track_dish')),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(children: [
          TextField(
            autofocus: true,
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: s.t('search_items')),
            onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(children: [
              for (final d in list)
                ListTile(
                  key: Key('pick_${d.name}'),
                  dense: true,
                  title: Text(d.name),
                  subtitle: d.nameHi.isEmpty ? null : Text(d.nameHi),
                  onTap: () => Navigator.pop(context, d),
                ),
            ]),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel')))],
    );
  }
}

/// How a dish uses stock: not tracked, counted (with an optional recipe for
/// what making one uses), or by recipe.
class DishStockDialog extends StatefulWidget {
  const DishStockDialog({super.key, required this.dish});
  final MenuItem dish;
  @override
  State<DishStockDialog> createState() => _DishStockDialogState();
}

class _DishStockDialogState extends State<DishStockDialog> {
  Tracking? _mode;
  final _low = TextEditingController();
  bool _stop = false;
  List<StockItem> _raw = const [];
  /// (stock item id, grams/ml/pieces per dish)
  final _lines = <(String?, TextEditingController)>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final inv = AppScope.read(context).pos.inventory;
    final mode = await inv.tracking(widget.dish.id);
    final counted = await inv.countedItem(widget.dish.id);
    final recipe = await inv.recipe(widget.dish.id);
    final raw = (await inv.stockItems()).where((s) => s.itemId == null).toList();
    if (!mounted) return;
    setState(() {
      _mode = mode;
      _raw = raw;
      _stop = counted?.stopAtZero ?? false;
      _low.text = counted == null || counted.lowLevel == 0 ? '' : '${counted.lowLevel}';
      _lines
        ..clear()
        ..addAll([for (final r in recipe) (r.stockItemId, TextEditingController(text: '${r.qty}'))]);
    });
  }

  Future<void> _newIngredient(int index) async {
    final created = await showDialog<StockItem>(context: context, builder: (_) => const StockItemDialog());
    if (created == null || !mounted) return;
    setState(() {
      _raw = [..._raw, created];
      _lines[index] = (created.id, _lines[index].$2);
    });
  }

  Future<void> _save() async {
    final s = context.s;
    final recipe = <String, int>{};
    for (final (id, c) in _lines) {
      if (id == null && c.text.trim().isEmpty) continue;
      final q = int.tryParse(c.text.trim());
      if (id == null || q == null || q <= 0) {
        setState(() => _error = s.t('stock_recipe_invalid'));
        return;
      }
      recipe[id] = (recipe[id] ?? 0) + q;
    }
    final low = _low.text.trim().isEmpty ? 0 : int.tryParse(_low.text.trim());
    if (low == null || low < 0) {
      setState(() => _error = s.t('stock_qty_whole'));
      return;
    }
    if (_mode == Tracking.recipe && recipe.isEmpty) {
      setState(() => _error = s.t('stock_recipe_needed'));
      return;
    }
    await context.app.pos.inventory.setDishTracking(widget.dish, _mode!, lowLevel: low, stopAtZero: _stop, recipe: recipe);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final mode = _mode;
    return AlertDialog(
      title: Text('${s.t('stock_for')} ${widget.dish.name}'),
      content: SizedBox(
        width: 480,
        child: mode == null
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Segmented<Tracking>(
                      value: mode,
                      options: {
                        Tracking.none: s.t('stock_mode_none'),
                        Tracking.counted: s.t('stock_mode_counted'),
                        Tracking.recipe: s.t('stock_mode_recipe'),
                      },
                      onChanged: (v) => setState(() => _mode = v),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(s.t('stock_mode_${mode.name}_info'), style: const TextStyle(color: Brand.muted, fontSize: 13)),
                  if (mode == Tracking.counted) ...[
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('dish_low_field'),
                      controller: _low,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: s.t('stock_low_level'), suffixText: s.t('pcs')),
                    ),
                    SwitchListTile(
                      key: const Key('dish_stop_at_zero'),
                      contentPadding: EdgeInsets.zero,
                      value: _stop,
                      activeTrackColor: Brand.maroon,
                      title: Text(s.t('stock_stop_at_zero')),
                      subtitle: Text(s.t('stock_stop_at_zero_info')),
                      onChanged: (v) => setState(() => _stop = v),
                    ),
                  ],
                  if (mode != Tracking.none) ...[
                    const SizedBox(height: 12),
                    Text(mode == Tracking.counted ? s.t('stock_recipe_made') : s.t('stock_recipe_sold'),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    for (var i = 0; i < _lines.length; i++) _lineRow(context, i),
                    TextButton.icon(
                      key: const Key('recipe_add_line'),
                      onPressed: () => setState(() => _lines.add((null, TextEditingController()))),
                      icon: const Icon(Icons.add),
                      label: Text(s.t('stock_add_ingredient')),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
                  ],
                ]),
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('dish_stock_save'), onPressed: mode == null ? null : _save, child: Text(s.t('save'))),
      ],
    );
  }

  Widget _lineRow(BuildContext context, int i) {
    final s = context.s;
    final (id, ctl) = _lines[i];
    final unit = _raw.where((r) => r.id == id).firstOrNull?.unit;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Expanded(
          flex: 3,
          child: DropdownButtonFormField<String>(
            key: Key('recipe_item_$i'),
            value: _raw.any((r) => r.id == id) ? id : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: s.t('stock_ingredient'), isDense: true),
            items: [
              for (final r in _raw) DropdownMenuItem(value: r.id, child: Text(r.name, overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: '+', child: Text('+ ${s.t('stock_add')}', style: const TextStyle(color: Brand.maroon))),
            ],
            onChanged: (v) {
              if (v == '+') {
                _newIngredient(i);
              } else {
                setState(() => _lines[i] = (v, ctl));
              }
            },
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 110,
          child: TextField(
            key: Key('recipe_qty_$i'),
            controller: ctl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
                labelText: s.t('stock_per_dish'), isDense: true, suffixText: unit == null ? null : (unit == 'pcs' ? s.t('pcs') : unit)),
          ),
        ),
        IconButton(
          tooltip: s.t('remove'),
          onPressed: () => setState(() => _lines.removeAt(i)),
          icon: const Icon(Icons.close, size: 18),
        ),
      ]),
    );
  }
}
