import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../printing/transport.dart';
import '../services/demo_data.dart';
import '../services/pos_service.dart';
import 'theme.dart';
import 'widgets/common.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _url = TextEditingController(text: 'http://localhost:8000');
  final _code = TextEditingController(text: 'MARWAR');
  final _key = TextEditingController(text: 'demo-1234');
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
      if (!mounted) return;
      setState(() {
        _gstBp = o.gstRateBp;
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
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('connect')),
        content: Text(s.t('connect_warning')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.t('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.t('connect'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _connecting = true);
    try {
      await context.app.sync.connect(url: _url.text, clientCode: _code.text, enrollKey: _key.text);
      if (mounted) context.toast(s.f('connected_to', {'url': _url.text}));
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
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 40),
      children: [
        Wrap(spacing: 18, runSpacing: 18, children: [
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
                  controller: _printer,
                  decoration: InputDecoration(labelText: s.t('printer_host'), hintText: '192.168.1.50', isDense: true),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Text(s.t('paper_width'), style: const TextStyle(color: Brand.muted)),
                  const SizedBox(width: 12),
                  Segmented<int>(
                    value: app.paperWidth,
                    options: const {32: '58 mm', 48: '80 mm'},
                    onChanged: (w) => app.setPrinter(_printer.text, w),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () async {
                      await app.setPrinter(_printer.text, app.paperWidth);
                      if (context.mounted) context.toast(s.t('save'));
                    },
                    child: Text(s.t('save')),
                  ),
                ]),
                if (!PrinterTransport.lanSupported)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Browser demo: printing shows a preview. LAN/Bluetooth/USB print on Android & Windows.',
                        style: TextStyle(color: Brand.muted, fontSize: 12.5)),
                  ),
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
                      Row(children: [
                        FilledButton.icon(
                          onPressed: sync.busy ? null : sync.syncNow,
                          icon: const Icon(Icons.sync),
                          label: Text(s.t('sync_now')),
                        ),
                        const SizedBox(width: 10),
                        if (canAdmin) TextButton(onPressed: sync.disconnect, child: const Text('Disconnect')),
                      ]),
                    ] else if (canAdmin) ...[
                      Text('${sync.pending} local changes are queued in the outbox and will sync once a server is connected.',
                          style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                      const SizedBox(height: 12),
                      TextField(controller: _url, decoration: InputDecoration(labelText: s.t('server_url'), isDense: true)),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(child: TextField(controller: _code, decoration: InputDecoration(labelText: s.t('client_code'), isDense: true))),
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
            SectionCard(
              title: s.t('device'),
              child: FutureBuilder(
                future: app.pos.outlet(),
                builder: (context, snap) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _kv(s.t('outlet'), snap.data?.name ?? ''),
                  _kv('GSTIN', snap.data?.gstin ?? ''),
                  _kv(s.t('device'), app.pos.ctx.deviceId.substring(0, 8)),
                  _kv('Client', app.pos.ctx.clientId.substring(0, 8)),
                  _kv('Version', '1.0.0 · Phase 1'),
                ]),
              ),
            ),
          ),
        ]),
      ],
    );
  }

  Widget _box(Widget child) => SizedBox(width: 520, child: child);

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 110, child: Text(k, style: const TextStyle(color: Brand.muted))),
          Expanded(child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      );
}
