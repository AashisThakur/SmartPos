import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/db.dart';
import '../printing/browser_print.dart';
import '../printing/receipt.dart';
import '../services/demo_data.dart';
import '../services/pos_service.dart';
import 'app_state.dart' show parsePrinterAddress;
import 'kitchen_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _url = TextEditingController(text: 'http://localhost:8000');
  final _code = TextEditingController();
  final _key = TextEditingController();
  bool _changeConnection = false;
  late final _printer = TextEditingController(text: context.app.printerHost);
  double? _demoProgress;
  bool _connecting = false;
  int? _gstBp;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final app = context.app;
      final o = await app.pos.outlet();
      final url = await app.db.getSetting('server_url');
      final code = await app.db.getSetting('client_code');
      if (!mounted) return;
      setState(() {
        _gstBp = o.gstRateBp;
        if (code != null) _code.text = code;
        if (url != null) {
          _url.text = url;
        } else if (kIsWeb && Uri.base.scheme == 'https') {
          _url.text = Uri.base.origin; // hosted web app: the server it was loaded from
        }
      });
    });
  }

  Future<void> _connect() async {
    final s = context.s;
    final app = context.app;
    // re-joining the same restaurant (new key or address) keeps everything
    final rejoin = !app.sync.standalone &&
        _code.text.trim().toUpperCase() == (await app.db.getSetting('client_code'))?.toUpperCase();
    if (!mounted) return;
    final ok = rejoin ||
        (await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('connect')),
        content: Text(s.t('connect_warning')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.t('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.t('connect'))),
        ],
      ),
    )) == true;
    if (!ok || !mounted) return;
    setState(() => _connecting = true);
    try {
      final switched = await app.sync.connect(url: _url.text, clientCode: _code.text, enrollKey: _key.text);
      final brand = await app.pos.brandName();
      if (mounted) {
        setState(() => _changeConnection = false);
        context.toast(s.f('connected_to', {'url': brand.isEmpty ? _url.text : brand}));
      }
      // the signed-in person belonged to the previous restaurant
      if (switched) app.logout();
    } catch (e) {
      if (mounted) context.toast('$e', error: true);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _demo() async {
    final app = context.app;
    setState(() => _demoProgress = 0);
    try {
      final n = await DemoDataGenerator(app.pos).generate(
        days: 14,
        onProgress: (p) {
          if (mounted) setState(() => _demoProgress = p);
        },
      );
      if (mounted) context.toast('${context.s.t('demo_loaded')} · $n ${context.s.t('bills_count').toLowerCase()}');
    } on PosException catch (e) {
      if (mounted) context.toast(e.code == 'bills_exist' ? 'Demo data can only be generated on an empty device' : e.code, error: true);
    } finally {
      if (mounted) setState(() => _demoProgress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final canAdmin = Perms.canEditMenu(app.user!.role);
    return ListView(
      padding: context.pagePadding,
      children: [
        Wrap(spacing: 18, runSpacing: context.compact ? 14 : 18, children: [
          _box(
            SectionCard(
              title: s.t('language'),
              child: Segmented<String>(value: app.lang, options: const {'en': 'English', 'hi': 'हिन्दी'}, onChanged: app.setLang),
            ),
          ),
          _box(
            SectionCard(
              title: s.t('gst_rate'),
              child: _gstBp == null
                  ? const SizedBox.shrink()
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Segmented<int>(
                        value: _gstBp!,
                        options: const {0: '0%', 500: '5%', 1200: '12%', 1800: '18%'},
                        onChanged: !canAdmin
                            ? (_) => context.toast(s.t('permission_denied'), error: true)
                            : (v) async {
                                await app.pos.updateGstRate(v, app.user!);
                                setState(() => _gstBp = v);
                                if (context.mounted) context.toast('${s.t('gst_rate')}: ${v / 100}%');
                              },
                      ),
                      const SizedBox(height: 10),
                      const Text('Restaurants without input-tax credit: 5%. New orders use the new rate; old bills never change.',
                          style: TextStyle(color: Brand.muted, fontSize: 12.5)),
                    ]),
            ),
          ),
          _box(
            SectionCard(
              title: s.t('printer'),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(
                  key: const Key('printer_host'),
                  controller: _printer,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                      labelText: s.t('printer_host'),
                      hintText: app.isBrowser ? '192.168.1.50' : '192.168.1.50  ·  192.168.1.50:9100',
                      isDense: true),
                ),
                const SizedBox(height: 6),
                Text(s.t(app.isBrowser ? 'epos_info' : 'lan_print_info'), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                if (app.isBrowser && app.printerHost.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => BrowserPrinter.open('https://${app.printerHost.split(':').first}/'),
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: Text(s.t('open_printer_page')),
                    ),
                  ),
                if (app.printsViaBrowser) ...[
                  const Divider(height: 24),
                  Text(s.t('browser_print_info'), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                  SwitchListTile(
                    key: const Key('browser_auto_print'),
                    contentPadding: EdgeInsets.zero,
                    value: app.browserAutoPrint,
                    activeTrackColor: Brand.maroon,
                    onChanged: app.setBrowserAutoPrint,
                    title: Text(s.t('browser_auto_print'), style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  Text(s.t('browser_kiosk_tip'), style: const TextStyle(color: Brand.muted, fontSize: 12)),
                ],
                const SizedBox(height: 12),
                Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(s.t('paper_width'), style: const TextStyle(color: Brand.muted)),
                  Segmented<int>(
                    value: app.paperWidth,
                    options: const {32: '58 mm', 48: '80 mm'},
                    onChanged: (w) => app.setPrinter(app.printerHost, w),
                  ),
                ]),
                const SizedBox(height: 12),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  OutlinedButton.icon(
                    key: const Key('test_print'),
                    onPressed: _testPrint,
                    icon: const Icon(Icons.print_outlined),
                    label: Text(s.t('test_print')),
                  ),
                  FilledButton(
                      onPressed: () async {
                        if (await _savePrinter() && context.mounted) context.toast('${s.t('save')} ✓');
                      },
                      child: Text(s.t('save')),
                    ),
                ]),
              ]),
            ),
          ),
          _box(
            ListenableBuilder(
              listenable: app.sync,
              builder: (context, _) {
                final sync = app.sync;
                return SectionCard(
                  title: s.t('sync'),
                  trailing: sync.standalone
                      ? Pill(s.t('standalone_mode'), color: Brand.muted)
                      : Pill(sync.online ? s.t('online') : s.t('offline'), color: sync.online ? Brand.success : Brand.saffron),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (!sync.standalone) ...[
                      Text(s.f('connected_to', {'url': sync.serverUrl ?? ''})),
                      const SizedBox(height: 4),
                      Text(
                        s.f('last_sync', {
                          'when': sync.lastSyncAt == null ? s.t('never') : DateFormat('dd MMM, hh:mm:ss a').format(sync.lastSyncAt!.toLocal())
                        }),
                        style: const TextStyle(color: Brand.muted),
                      ),
                      const SizedBox(height: 4),
                      Text(sync.pending == 0 ? s.t('all_synced') : s.f('pending_changes', {'n': sync.pending}),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (sync.lastError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(sync.lastError!, style: const TextStyle(color: Brand.danger, fontSize: 12.5)),
                        ),
                      const SizedBox(height: 12),
                      Wrap(spacing: 10, runSpacing: 6, children: [
                        FilledButton.icon(
                          onPressed: sync.busy ? null : sync.syncNow,
                          icon: const Icon(Icons.sync),
                          label: Text(s.t('sync_now')),
                        ),
                        if (canAdmin)
                          TextButton(
                            onPressed: () => setState(() => _changeConnection = !_changeConnection),
                            child: Text(s.t('change_connection')),
                          ),
                        if (canAdmin) TextButton(onPressed: sync.disconnect, child: Text(s.t('disconnect'))),
                      ]),
                    ],
                    if (canAdmin && (sync.standalone || _changeConnection)) ...[
                      if (sync.standalone)
                        Text(s.f('outbox_waiting', {'n': sync.pending}), style: const TextStyle(color: Brand.muted, fontSize: 12.5))
                      else
                        Text(s.t('change_connection_help'), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                      const SizedBox(height: 12),
                      TextField(controller: _url, decoration: InputDecoration(labelText: s.t('server_url'), isDense: true)),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                          child: TextField(
                            controller: _code,
                            textCapitalization: TextCapitalization.characters,
                            decoration: InputDecoration(labelText: s.t('client_code'), isDense: true),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: TextField(controller: _key, decoration: InputDecoration(labelText: s.t('enroll_key'), isDense: true))),
                      ]),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _connecting ? null : _connect,
                        icon: _connecting
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.cloud_upload_outlined),
                        label: Text(s.t('connect')),
                      ),
                    ],
                  ]),
                );
              },
            ),
          ),
          if (canAdmin)
            _box(
              SectionCard(
                title: s.t('kds_title'),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.t('kds_settings_info'), style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('settings_kitchen_mode'),
                    onPressed: () => askKitchenMode(context),
                    icon: const Icon(Icons.soup_kitchen_outlined),
                    label: Text(s.t('kds_mode_on')),
                  ),
                ]),
              ),
            ),
          if (canAdmin && app.sync.standalone)
            _box(
              SectionCard(
                title: s.t('demo_data'),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text(
                    'Creates two weeks of realistic bills through the real billing code (KOTs, GST, discounts with approval, a few voids) so the dashboard and day-end report have data for a demo.',
                    style: TextStyle(color: Brand.muted, fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  if (_demoProgress != null) ...[
                    LinearProgressIndicator(value: _demoProgress, color: Brand.saffron),
                    const SizedBox(height: 12),
                  ],
                  OutlinedButton.icon(
                    onPressed: _demoProgress != null ? null : _demo,
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: Text(s.t('load_demo')),
                  ),
                ]),
              ),
            ),
          _box(
            StreamBuilder<Outlet>(
              stream: (app.db.select(app.db.outlets)..where((o) => o.id.equals(app.pos.ctx.outletId))).watchSingle(),
              builder: (context, snap) {
                final o = snap.data;
                return SectionCard(
                  title: s.t('restaurant_details'),
                  trailing: o != null && app.user!.role == 'owner'
                      ? TextButton.icon(
                          key: const Key('edit_outlet'),
                          onPressed: () => showDialog<void>(context: context, builder: (_) => _OutletDialog(outlet: o)),
                          icon: const Icon(Icons.edit_outlined, size: 16),
                          label: Text(s.t('edit')),
                        )
                      : null,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    FutureBuilder(
                      future: app.pos.brandName(),
                      builder: (context, b) => _kv(s.t('restaurant'), b.data ?? ''),
                    ),
                    _kv(s.t('outlet'), o?.name ?? ''),
                    _kv(s.t('address'), o?.address ?? ''),
                    _kv(s.t('phone'), o?.phone ?? ''),
                    _kv('GSTIN', o?.gstin ?? ''),
                    _kv('FSSAI', o?.fssai ?? ''),
                    _kv(s.t('bill_prefix'), o?.billPrefix ?? ''),
                    const Divider(height: 20),
                    _kv(s.t('device'), app.pos.ctx.deviceId.substring(0, 8)),
                    _kv('Version', '1.0.0 · Phase 1'),
                  ]),
                );
              },
            ),
          ),
        ]),
      ],
    );
  }

  Widget _box(Widget child) => SizedBox(width: 520, child: child);

  /// Saves the printer address; false (with a message) when it is not valid.
  Future<bool> _savePrinter() async {
    final app = context.app;
    final text = _printer.text.trim();
    if (text.isNotEmpty && parsePrinterAddress(text) == null) {
      context.toast(context.s.t('printer_address_invalid'), error: true);
      return false;
    }
    await app.setPrinter(text, app.paperWidth);
    return true;
  }

  Future<void> _testPrint() async {
    final app = context.app;
    if (!await _savePrinter()) return;
    if (!mounted) return;
    final o = await app.pos.outlet();
    if (!mounted) return;
    final lines = testReceipt(
        outletName: o.name, printer: app.printsViaBrowser ? 'Print window' : app.printerHost, width: app.paperWidth);
    await printAndTell(context, lines, title: 'Test print');
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 110, child: Text(k, style: const TextStyle(color: Brand.muted))),
          Expanded(child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      );
}

class _OutletDialog extends StatefulWidget {
  const _OutletDialog({required this.outlet});
  final Outlet outlet;
  @override
  State<_OutletDialog> createState() => _OutletDialogState();
}

class _OutletDialogState extends State<_OutletDialog> {
  late final _name = TextEditingController(text: widget.outlet.name);
  late final _address = TextEditingController(text: widget.outlet.address);
  late final _phone = TextEditingController(text: widget.outlet.phone);
  late final _gstin = TextEditingController(text: widget.outlet.gstin);
  late final _fssai = TextEditingController(text: widget.outlet.fssai);
  late final _prefix = TextEditingController(text: widget.outlet.billPrefix);
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    final app = context.app;
    final s = context.s;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await app.pos.updateOutlet(app.user!,
          name: _name.text,
          address: _address.text,
          phone: _phone.text,
          gstin: _gstin.text,
          fssai: _fssai.text,
          billPrefix: _prefix.text);
      if (!mounted) return;
      Navigator.pop(context);
      context.toast(s.t('details_saved'));
    } on PosException catch (e) {
      if (mounted) setState(() => _error = s.t(e.code));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    InputDecoration d(String label, [String? help]) => InputDecoration(labelText: label, helperText: help, helperMaxLines: 2);
    return AlertDialog(
      title: Text(s.t('restaurant_details')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(key: const Key('outlet_name'), controller: _name, maxLength: 60, decoration: d(s.t('outlet_name_label'))),
            TextField(controller: _address, maxLength: 200, maxLines: 2, minLines: 1, decoration: d(s.t('address'))),
            TextField(controller: _phone, maxLength: 30, keyboardType: TextInputType.phone, decoration: d(s.t('phone'))),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: TextField(
                  key: const Key('outlet_gstin'),
                  controller: _gstin,
                  maxLength: 15,
                  textCapitalization: TextCapitalization.characters,
                  decoration: d('GSTIN'),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: TextField(
                  controller: _fssai,
                  maxLength: 14,
                  keyboardType: TextInputType.number,
                  decoration: d(s.t('fssai_label')),
                ),
              ),
            ]),
            TextField(
              controller: _prefix,
              maxLength: 8,
              textCapitalization: TextCapitalization.characters,
              decoration: d(s.t('bill_prefix'), s.t('bill_prefix_help')),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(s.t('cancel'))),
        FilledButton(key: const Key('outlet_save'), onPressed: _saving ? null : _save, child: Text(s.t('save'))),
      ],
    );
  }
}
