import 'package:flutter/material.dart';

import '../core/format.dart';
import '../core/menu_import.dart';
import '../data/db.dart';
import '../services/pos_service.dart';
import 'stock_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

/// Owners and managers build the menu here: categories, dishes, prices and
/// a paste-from-Excel import. Nothing is deleted, only switched off.
class MenuScreen extends StatelessWidget {
  const MenuScreen({super.key});

  Future<void> _dish(BuildContext context, List<Category> cats, {MenuItem? item, String? categoryId}) async {
    final saved = await showDialog<bool>(
        context: context, builder: (_) => _DishDialog(item: item, categories: cats, categoryId: categoryId));
    if (saved == true && context.mounted) context.toast(context.s.t('dish_saved'));
  }

  Future<void> _category(BuildContext context, {Category? category}) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _CategoryDialog(category: category));
    if (saved == true && context.mounted) context.toast(context.s.t('category_saved'));
  }

  Future<void> _run(BuildContext context, Future<Object?> Function() f) async {
    try {
      await f();
    } on PosException catch (e) {
      if (context.mounted) context.toast(context.s.t(e.code), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final hi = app.lang == 'hi';
    return StreamBuilder<List<Category>>(
      stream: app.pos.watchCategories(activeOnly: false),
      builder: (context, cSnap) => StreamBuilder<List<MenuItem>>(
        stream: app.pos.watchItems(activeOnly: false),
        builder: (context, snap) {
          final cats = cSnap.data ?? const <Category>[];
          final items = snap.data ?? const <MenuItem>[];
          return ListView(
            padding: context.pagePadding,
            children: [
              InfoHeader(text: s.t('menu_info'), actions: [
                  OutlinedButton.icon(
                    key: const Key('import_menu'),
                    onPressed: () => showDialog<void>(context: context, builder: (_) => const _ImportDialog()),
                    icon: const Icon(Icons.table_view_outlined),
                    label: Text(s.t('import_menu')),
                  ),
                  OutlinedButton.icon(
                    key: const Key('add_category'),
                    onPressed: () => _category(context),
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text(s.t('add_category')),
                  ),
                  FilledButton.icon(
                    key: const Key('add_dish'),
                    onPressed: cats.any((c) => c.active) ? () => _dish(context, cats) : null,
                    icon: const Icon(Icons.add),
                    label: Text(s.t('add_dish')),
                  ),
              ]),
              if (cats.isEmpty) EmptyState(icon: Icons.restaurant_menu_outlined, text: s.t('menu_empty')),
              for (final c in cats) ...[
                const SizedBox(height: 22),
                Opacity(
                  opacity: c.active ? 1 : 0.55,
                  child: Row(children: [
                    Container(width: 12, height: 12, decoration: BoxDecoration(color: Brand.hex(c.color), shape: BoxShape.circle)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Row(children: [
                        Flexible(
                          child: Text(hi && c.nameHi.isNotEmpty ? c.nameHi : c.name,
                              style: Theme.of(context).textTheme.titleMedium, overflow: TextOverflow.ellipsis),
                        ),
                        if (c.nameHi.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(hi ? c.name : c.nameHi,
                                style: const TextStyle(color: Brand.muted), overflow: TextOverflow.ellipsis),
                          ),
                        ],
                        if (!c.active) ...[const SizedBox(width: 10), Pill(s.t('staff_inactive'), color: Brand.muted)],
                        IconButton(
                          tooltip: s.t('edit_category'),
                          onPressed: () => _category(context, category: c),
                          icon: const Icon(Icons.edit_outlined, size: 18, color: Brand.muted),
                        ),
                      ]),
                    ),
                    if (c.active && context.compact)
                      IconButton(
                        tooltip: s.t('add_dish'),
                        onPressed: () => _dish(context, cats, categoryId: c.id),
                        icon: const Icon(Icons.add, color: Brand.maroon),
                      )
                    else if (c.active)
                      TextButton.icon(
                        onPressed: () => _dish(context, cats, categoryId: c.id),
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(s.t('add_dish')),
                      ),
                    if (!context.compact) ...[
                      const SizedBox(width: 8),
                      Text(s.t('active'), style: const TextStyle(color: Brand.muted)),
                    ],
                    Switch(
                      value: c.active,
                      activeTrackColor: Brand.maroon,
                      onChanged: (v) => _run(context,
                          () => app.pos.saveCategory(category: c, name: c.name, nameHi: c.nameHi, active: v, by: app.user!)),
                    ),
                    SizedBox(width: context.compact ? 10 : 18), // lines up with the dish switches inside the card
                  ]),
                ),
                const SizedBox(height: 6),
                Card(
                  child: Builder(builder: (context) {
                    final mine = items.where((i) => i.categoryId == c.id).toList();
                    if (mine.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(18),
                        child: Text(s.t('no_dishes_yet'), style: const TextStyle(color: Brand.muted)),
                      );
                    }
                    return Column(children: [
                      for (final (i, it) in mine.indexed) ...[
                        if (i > 0) const Divider(),
                        _DishRow(
                          item: it,
                          onEdit: () => _dish(context, cats, item: it),
                          onStock: () => showDialog(context: context, builder: (_) => DishStockDialog(dish: it)),
                          onActive: (v) => _run(context, () => app.pos.updateItem(it, app.user!, active: v)),
                        ),
                      ],
                    ]);
                  }),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _DishRow extends StatelessWidget {
  const _DishRow({required this.item, required this.onEdit, required this.onStock, required this.onActive});
  final MenuItem item;
  final VoidCallback onEdit;
  /// Stock tracking: counted or by recipe.
  final VoidCallback onStock;
  final ValueChanged<bool> onActive;

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final it = item;
    final gst = '${s.t('gst')} ${(it.taxRateBp / 100).toStringAsFixed(it.taxRateBp % 100 == 0 ? 0 : 2)}%';
    if (context.compact) {
      return InkWell(
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
          child: Row(children: [
            VegMark(it.isVeg),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(it.name, style: TextStyle(fontWeight: FontWeight.w700, color: it.active ? Brand.ink : Brand.muted)),
                if (it.nameHi.isNotEmpty) Text(it.nameHi, style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                Text.rich(TextSpan(children: [
                  TextSpan(text: rupees(it.pricePaise), style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.maroon)),
                  TextSpan(text: '  ·  $gst', style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                ])),
              ]),
            ),
            IconButton(
                key: Key('dish_stock_${it.name}'),
                tooltip: s.t('nav_stock'),
                onPressed: onStock,
                icon: const Icon(Icons.inventory_2_outlined, color: Brand.muted)),
            Switch(value: it.active, activeTrackColor: Brand.maroon, onChanged: onActive),
          ]),
        ),
      );
    }
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        child: Row(children: [
          VegMark(it.isVeg),
          const SizedBox(width: 14),
          Expanded(
            flex: 4,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(it.name, style: TextStyle(fontWeight: FontWeight.w700, color: it.active ? Brand.ink : Brand.muted)),
              if (it.nameHi.isNotEmpty) Text(it.nameHi, style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
            ]),
          ),
          Expanded(
            flex: 2,
            child: Text(gst, style: const TextStyle(color: Brand.muted)),
          ),
          TextButton.icon(
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 16),
            label: Text(rupees(it.pricePaise), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
          const SizedBox(width: 6),
          IconButton(
              key: Key('dish_stock_${it.name}'),
              tooltip: s.t('nav_stock'),
              onPressed: onStock,
              icon: const Icon(Icons.inventory_2_outlined, color: Brand.muted)),
          const SizedBox(width: 12),
          Text(s.t('active'), style: const TextStyle(color: Brand.muted)),
          Switch(value: it.active, activeTrackColor: Brand.maroon, onChanged: onActive),
        ]),
      ),
    );
  }
}

/// Shared shell for the small add/edit forms on this screen.
class _FormDialog extends StatelessWidget {
  const _FormDialog({required this.title, required this.children, required this.error, required this.saving, required this.onSave});
  final String title;
  final List<Widget> children;
  final String? error;
  final bool saving;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            ...children,
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: saving ? null : () => Navigator.pop(context, false), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('form_save'), onPressed: saving ? null : onSave, child: Text(s.t('save'))),
      ],
    );
  }
}

mixin _Saving<T extends StatefulWidget> on State<T> {
  String? error;
  bool saving = false;

  Future<void> save(Future<Object?> Function() f) async {
    final s = context.s;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await f();
      if (mounted) Navigator.pop(context, true);
    } on PosException catch (e) {
      if (mounted) setState(() => error = s.t(e.code));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}

class _DishDialog extends StatefulWidget {
  const _DishDialog({this.item, required this.categories, this.categoryId});
  final MenuItem? item; // null = add
  final List<Category> categories;
  final String? categoryId;
  @override
  State<_DishDialog> createState() => _DishDialogState();
}

class _DishDialogState extends State<_DishDialog> with _Saving {
  late final _name = TextEditingController(text: widget.item?.name ?? '');
  late final _nameHi = TextEditingController(text: widget.item?.nameHi ?? '');
  late final _price = TextEditingController(
      text: widget.item == null ? '' : (widget.item!.pricePaise / 100).toStringAsFixed(widget.item!.pricePaise % 100 == 0 ? 0 : 2));
  late String _cat = widget.item?.categoryId ?? widget.categoryId ?? widget.categories.firstWhere((c) => c.active).id;
  late bool _veg = widget.item?.isVeg ?? true;

  void _save() {
    final app = context.app;
    final price = parseRupees(_price.text.replaceAll(',', ''));
    if (price == null) {
      setState(() => error = context.s.t('price_invalid'));
      return;
    }
    save(() => app.pos.saveMenuItem(
          item: widget.item,
          name: _name.text,
          nameHi: _nameHi.text,
          categoryId: _cat,
          pricePaise: price,
          isVeg: _veg,
          by: app.user!,
        ));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    // switched-off categories are offered only if the dish is already in one
    final cats = widget.categories.where((c) => c.active || c.id == _cat).toList();
    return _FormDialog(
      title: s.t(widget.item == null ? 'add_dish' : 'edit_dish'),
      error: error,
      saving: saving,
      onSave: _save,
      children: [
        TextField(
          key: const Key('dish_name'),
          controller: _name,
          autofocus: widget.item == null,
          textCapitalization: TextCapitalization.words,
          maxLength: maxDishName,
          decoration: InputDecoration(labelText: s.t('dish_name')),
        ),
        TextField(
          key: const Key('dish_name_hi'),
          controller: _nameHi,
          maxLength: maxDishName,
          decoration: InputDecoration(labelText: s.t('dish_name_hi')),
        ),
        DropdownButtonFormField<String>(
          key: const Key('dish_category'),
          value: _cat,
          decoration: InputDecoration(labelText: s.t('category')),
          items: [
            for (final c in cats)
              DropdownMenuItem(value: c.id, child: Text(app.lang == 'hi' && c.nameHi.isNotEmpty ? c.nameHi : c.name)),
          ],
          onChanged: (v) => setState(() => _cat = v ?? _cat),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('dish_price'),
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: s.t('price'), prefixText: '₹ '),
              onSubmitted: (_) => _save(),
            ),
          ),
          const SizedBox(width: 16),
          Segmented<bool>(
            value: _veg,
            options: {true: s.t('veg'), false: s.t('non_veg')},
            onChanged: (v) => setState(() => _veg = v),
          ),
        ]),
        if (widget.item != null) ...[
          const SizedBox(height: 10),
          Text(s.t('price_note'), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
        ],
      ],
    );
  }
}

class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({this.category});
  final Category? category; // null = add
  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> with _Saving {
  late final _name = TextEditingController(text: widget.category?.name ?? '');
  late final _nameHi = TextEditingController(text: widget.category?.nameHi ?? '');
  late String? _color = widget.category?.color;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final colors = {...PosService.categoryColors, if (widget.category != null) widget.category!.color};
    return _FormDialog(
      title: s.t(widget.category == null ? 'add_category' : 'edit_category'),
      error: error,
      saving: saving,
      onSave: () => save(() => app.pos.saveCategory(
            category: widget.category,
            name: _name.text,
            nameHi: _nameHi.text,
            color: _color,
            by: app.user!,
          )),
      children: [
        TextField(
          key: const Key('category_name'),
          controller: _name,
          autofocus: widget.category == null,
          textCapitalization: TextCapitalization.words,
          maxLength: maxCategoryName,
          decoration: InputDecoration(labelText: s.t('category_name')),
        ),
        TextField(
          key: const Key('category_name_hi'),
          controller: _nameHi,
          maxLength: maxCategoryName,
          decoration: InputDecoration(labelText: s.t('category_name_hi')),
        ),
        const SizedBox(height: 6),
        Text(s.t('colour'), style: const TextStyle(color: Brand.muted)),
        const SizedBox(height: 8),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final c in colors)
            InkWell(
              customBorder: const CircleBorder(),
              onTap: () => setState(() => _color = c),
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Brand.hex(c),
                  shape: BoxShape.circle,
                  border: Border.all(color: _color == c ? Brand.ink : Colors.transparent, width: 3),
                ),
                child: _color == c ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
              ),
            ),
        ]),
      ],
    );
  }
}

/// Paste rows copied from Excel or Google Sheets (or a CSV file), check them,
/// then import.
class _ImportDialog extends StatefulWidget {
  const _ImportDialog();
  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _text = TextEditingController();
  MenuSheet? _sheet;
  MenuImportResult? _plan;
  bool _busy = false;
  String? _error;

  Future<void> _go({required bool dryRun}) async {
    final app = context.app;
    final s = context.s;
    final sheet = parseMenuSheet(_text.text);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await app.pos.importMenu(sheet.rows, app.user!, dryRun: dryRun);
      if (!mounted) return;
      if (!dryRun) {
        Navigator.pop(context);
        context.toast(s.f('import_done', {'n': r.dishesAdded + r.dishesUpdated}));
        return;
      }
      setState(() {
        _sheet = sheet;
        _plan = r;
      });
    } on PosException catch (e) {
      if (mounted) setState(() => _error = s.t(e.code));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final plan = _plan, sheet = _sheet;
    return AlertDialog(
      title: Text(s.t('import_menu')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.t('import_hint'), style: const TextStyle(color: Brand.muted)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Brand.sand, borderRadius: BorderRadius.circular(10)),
              child: const Text(
                'Category      Dish               Hindi name     Price   Veg\n'
                'Starters      Mirchi Vada        मिर्ची वड़ा       60      veg\n'
                'Mains         Laal Maas          लाल मांस        420     non-veg',
                style: TextStyle(fontFamily: 'RobotoMono', fontSize: 12.5),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('import_text'),
              controller: _text,
              minLines: 8,
              maxLines: 14,
              style: const TextStyle(fontFamily: 'RobotoMono', fontSize: 13),
              decoration: InputDecoration(hintText: s.t('import_paste_here'), border: const OutlineInputBorder()),
              onChanged: (_) {
                if (_plan != null) setState(() => _plan = _sheet = null);
              },
            ),
            if (plan != null && sheet != null) ...[
              const SizedBox(height: 14),
              _Summary(plan: plan, sheet: sheet),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(s.t('cancel'))),
        if (plan == null)
          FilledButton(
            key: const Key('import_check'),
            onPressed: _busy ? null : () => _go(dryRun: true),
            child: Text(s.t('import_check')),
          )
        else
          FilledButton(
            key: const Key('import_do'),
            onPressed: _busy || !plan.anyChange ? null : () => _go(dryRun: false),
            child: Text(s.t('import_do')),
          ),
      ],
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.plan, required this.sheet});
  final MenuImportResult plan;
  final MenuSheet sheet;

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    Widget line(IconData icon, Color color, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [Icon(icon, size: 18, color: color), const SizedBox(width: 8), Expanded(child: Text(text))]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (plan.dishesAdded > 0) line(Icons.add_circle_outline, Brand.success, s.f('import_new_dishes', {'n': plan.dishesAdded})),
      if (plan.dishesUpdated > 0)
        line(Icons.edit_outlined, const Color(0xFF2477BD),
            s.f('import_updated_dishes', {'n': plan.dishesUpdated, 'p': plan.pricesChanged})),
      if (plan.categoriesAdded > 0)
        line(Icons.create_new_folder_outlined, Brand.success, s.f('import_new_categories', {'n': plan.categoriesAdded})),
      if (plan.categoriesUpdated > 0)
        line(Icons.toggle_on_outlined, const Color(0xFF2477BD), s.f('import_categories_on', {'n': plan.categoriesUpdated})),
      if (plan.dishesUnchanged > 0) line(Icons.check, Brand.muted, s.f('import_unchanged', {'n': plan.dishesUnchanged})),
      if (!plan.anyChange) line(Icons.info_outline, Brand.muted, s.t('import_nothing')),
      for (final (n, code) in sheet.errors.take(8))
        line(Icons.warning_amber_rounded, Brand.danger, '${s.f('import_line', {'n': n})}: ${s.t(code)}'),
      if (sheet.errors.length > 8) Text('+ ${sheet.errors.length - 8}', style: const TextStyle(color: Brand.danger)),
      if (sheet.errors.isNotEmpty)
        Text(s.f('import_skipped', {'n': sheet.errors.length}), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
    ]);
  }
}
