import 'package:flutter/material.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../services/pos_service.dart';
import 'theme.dart';
import 'widgets/common.dart';

class MenuScreen extends StatelessWidget {
  const MenuScreen({super.key});

  Future<void> _editPrice(BuildContext context, MenuItem item) async {
    final app = context.app;
    final c = TextEditingController(text: (item.pricePaise / 100).toStringAsFixed(item.pricePaise % 100 == 0 ? 0 : 2));
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.name),
        content: SizedBox(
          width: 320,
          child: TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: ctx.s.t('price'), prefixText: '₹ '),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.s.t('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, parseRupees(c.text)), child: Text(ctx.s.t('save'))),
        ],
      ),
    );
    if (v == null || v == item.pricePaise) return;
    try {
      await app.pos.updateItem(item, app.user!, pricePaise: v);
      if (context.mounted) context.toast(context.s.t('price_changed'));
    } on PosException catch (e) {
      if (context.mounted) context.toast(context.s.t(e.code), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    return StreamBuilder<List<Category>>(
      stream: app.pos.watchCategories(),
      builder: (context, cSnap) => StreamBuilder<List<MenuItem>>(
        stream: app.pos.watchItems(activeOnly: false),
        builder: (context, snap) {
          final cats = cSnap.data ?? const <Category>[];
          final items = snap.data ?? const <MenuItem>[];
          return ListView(
            padding: const EdgeInsets.fromLTRB(28, 22, 28, 40),
            children: [
              Row(children: [
                const Icon(Icons.info_outline, size: 18, color: Brand.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Price changes apply to new orders only. Old bills keep the price they were billed at; every change is kept in price history and the audit log.',
                    style: TextStyle(color: Brand.muted.withValues(alpha: 0.95)),
                  ),
                ),
              ]),
              for (final c in cats) ...[
                const SizedBox(height: 22),
                Row(children: [
                  Container(width: 12, height: 12, decoration: BoxDecoration(color: Brand.hex(c.color), shape: BoxShape.circle)),
                  const SizedBox(width: 10),
                  Text(app.lang == 'hi' && c.nameHi.isNotEmpty ? c.nameHi : c.name, style: Theme.of(context).textTheme.titleMedium),
                ]),
                const SizedBox(height: 10),
                Card(
                  child: Column(children: [
                    for (final (i, it) in items.where((i) => i.categoryId == c.id).indexed) ...[
                      if (i > 0) const Divider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                        child: Row(children: [
                          VegMark(it.isVeg),
                          const SizedBox(width: 14),
                          Expanded(
                            flex: 4,
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(it.name, style: TextStyle(fontWeight: FontWeight.w700, color: it.active ? Brand.ink : Brand.muted)),
                              Text(it.nameHi, style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                            ]),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('${s.t('gst')} ${(it.taxRateBp / 100).toStringAsFixed(it.taxRateBp % 100 == 0 ? 0 : 2)}%',
                                style: const TextStyle(color: Brand.muted)),
                          ),
                          TextButton.icon(
                            onPressed: () => _editPrice(context, it),
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            label: Text(rupees(it.pricePaise), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                          ),
                          const SizedBox(width: 18),
                          Text(s.t('active'), style: const TextStyle(color: Brand.muted)),
                          Switch(
                            value: it.active,
                            activeTrackColor: Brand.maroon,
                            onChanged: (v) => app.pos.updateItem(it, app.user!, active: v),
                          ),
                        ]),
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
