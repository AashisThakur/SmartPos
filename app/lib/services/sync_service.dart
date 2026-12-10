import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

import '../core/format.dart';
import '../data/db.dart';
import 'bootstrap.dart';
import 'pos_service.dart';

/// Takes up to [size] entries but never splits a bill from its lines: the
/// server re-checks bill maths and needs the bill and all its lines together.
List<OutboxEntry> pushBatchOf(List<OutboxEntry> pending, int size) {
  if (pending.length <= size) return pending;
  var end = size;
  while (end < pending.length && pending[end].entity == 'bill_lines') {
    end++;
  }
  // a bill as the last entry would arrive without its lines
  if (end < pending.length && pending[end - 1].entity == 'bills') end--;
  return pending.sublist(0, end);
}

class SyncException implements Exception {
  SyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Background worker: pushes the outbox, pulls master data, keeps a supply of
/// bill numbers. The counter never waits for it.
class SyncService extends ChangeNotifier {
  SyncService(this.db, this.pos, {http.Client? client}) : _http = client ?? http.Client();

  final AppDatabase db;
  final PosService pos;
  final http.Client _http;

  static const pushBatch = 200;
  static const blockSize = 200;
  static const lowWaterMark = 50;
  static const warnAfterDays = 4;
  /// Also how long another counter takes to see a table change.
  static const interval = Duration(seconds: 10);

  /// Bump when the pull starts returning new entities: devices then re-pull
  /// from scratch once. 2 = running orders are shared between devices.
  static const pullVersion = '2';

  bool standalone = true;
  String? serverUrl;
  String? _token;
  DateTime? lastSyncAt;
  int pending = 0;
  bool busy = false;
  bool online = false;
  String? lastError;
  Timer? _timer;
  StreamSubscription<int>? _sub;

  Future<void> init() async {
    standalone = (await db.getSetting('standalone')) != '0';
    serverUrl = await db.getSetting('server_url');
    _token = await db.getSetting('device_token');
    final last = await db.getSetting('last_sync_at');
    lastSyncAt = last == null ? null : DateTime.parse(last);
    if (await db.getSetting('pull_version') != pullVersion) {
      await db.setSetting('pull_cursor', '');
      await db.setSetting('pull_version', pullVersion);
    }
    final countExp = db.syncOutbox.id.count();
    _sub = (db.selectOnly(db.syncOutbox)
          ..addColumns([countExp])
          ..where(db.syncOutbox.sentAt.isNull()))
        .map((r) => r.read(countExp) ?? 0)
        .watchSingle()
        .listen((n) {
      pending = n;
      notifyListeners();
    });
    if (!standalone) _startTimer();
    notifyListeners();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => syncNow());
    scheduleMicrotask(syncNow);
  }

  int? get daysSinceSync =>
      lastSyncAt == null ? null : DateTime.now().toUtc().difference(lastSyncAt!).inDays;

  bool get showOfflineWarning => !standalone && (daysSinceSync ?? 0) >= warnAfterDays;

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('${serverUrl!.replaceAll(RegExp(r'/+$'), '')}/api/v1$path').replace(queryParameters: q);

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<Map<String, dynamic>> _json(Future<http.Response> req) async {
    final r = await req.timeout(const Duration(seconds: 20));
    if (r.statusCode == 401) {
      await _reauth();
      throw SyncException('Session expired, re-authenticated');
    }
    if (r.statusCode >= 300) {
      throw SyncException('HTTP ${r.statusCode}: ${utf8.decode(r.bodyBytes)}');
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  Future<void> _reauth() async {
    final code = await db.getSetting('client_code');
    final key = await db.getSetting('enroll_key');
    if (code == null || key == null) return;
    await _authenticate(code, key);
  }

  Future<String> _authenticate(String clientCode, String enrollKey) async {
    final r = await _http
        .post(_u('/auth/device'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'client_code': clientCode,
              'enroll_key': enrollKey,
              'device_id': pos.ctx.deviceId,
              'device_name': 'Counter',
              'outlet_id': pos.ctx.outletId,
              'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
            }))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode >= 300) throw SyncException('Enrolment failed: ${r.statusCode} ${r.body}');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    if (j['client_id'] != pos.ctx.clientId) {
      throw SyncException('This device belongs to a different client');
    }
    _token = j['token'] as String;
    await db.setSetting('device_token', _token!);
    return _token!;
  }

  /// Enrols this device with a server. Removes local demo transactions so
  /// bill numbers come from server-reserved blocks from now on.
  Future<void> connect({required String url, required String clientCode, required String enrollKey}) async {
    serverUrl = url.trim();
    // An enrolled tablet is a new device on the server: fresh id, fresh
    // audit chain, server-reserved bill numbers.
    final oldCtx = pos.ctx;
    pos.ctx = DeviceContext(clientId: oldCtx.clientId, outletId: oldCtx.outletId, deviceId: newId());
    try {
      await _authenticate(clientCode.trim(), enrollKey.trim());
    } catch (_) {
      pos.ctx = oldCtx;
      rethrow;
    }
    await resetTransactions(db);
    await db.setSetting('device_id', pos.ctx.deviceId);
    await db.setSetting('server_url', serverUrl!);
    await db.setSetting('client_code', clientCode.trim());
    await db.setSetting('enroll_key', enrollKey.trim());
    await db.setSetting('standalone', '0');
    await db.setSetting('pull_cursor', '');
    standalone = false;
    await syncNow(throwErrors: true);
    _startTimer();
  }

  Future<void> disconnect() async {
    _timer?.cancel();
    await db.setSetting('standalone', '1');
    standalone = true;
    notifyListeners();
  }

  Future<bool>? _running;

  /// Runs one sync cycle. If a cycle is already running, waits for it and
  /// then runs again so changes made meanwhile are included.
  Future<bool> syncNow({bool throwErrors = false}) async {
    if (standalone || serverUrl == null) return false;
    while (_running != null) {
      try {
        await _running;
      } catch (_) {}
    }
    final f = _cycle(throwErrors);
    _running = f;
    try {
      return await f;
    } finally {
      _running = null;
    }
  }

  Future<bool> _cycle(bool throwErrors) async {
    busy = true;
    notifyListeners();
    try {
      await _push();
      await _pull();
      await _ensureBillNumbers();
      await _push(); // blocks reserved just now
      lastSyncAt = DateTime.now().toUtc();
      await db.setSetting('last_sync_at', isoUtc(lastSyncAt!));
      online = true;
      lastError = null;
      return true;
    } catch (e) {
      online = false;
      lastError = e.toString();
      if (throwErrors) rethrow;
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _push() async {
    while (true) {
      final candidates = await (db.select(db.syncOutbox)
            ..where((o) => o.sentAt.isNull())
            ..orderBy([(o) => OrderingTerm.asc(o.rowId)])
            ..limit(pushBatch + 200))
          .get();
      if (candidates.isEmpty) return;
      final batch = pushBatchOf(candidates, pushBatch);
      final res = await _json(_http.post(_u('/sync/push'),
          headers: _headers,
          body: jsonEncode({
            'device_id': pos.ctx.deviceId,
            'changes': [
              for (final o in batch)
                {
                  'change_id': o.id,
                  'entity': o.entity,
                  'op': o.op,
                  'payload': jsonDecode(o.payloadJson),
                  'created_at': isoUtc(o.createdAt),
                }
            ],
          })));
      final accepted = (res['accepted'] as List).cast<String>().toSet();
      final rejected = {
        for (final r in (res['rejected'] as List? ?? const []).cast<Map<String, dynamic>>())
          r['change_id'] as String: '${r['error']}'
      };
      final t = DateTime.now().toUtc();
      await db.transaction(() async {
        for (final o in batch) {
          if (accepted.contains(o.id)) {
            await (db.update(db.syncOutbox)..where((x) => x.id.equals(o.id)))
                .write(SyncOutboxCompanion(sentAt: Value(t), attempts: Value(o.attempts + 1)));
          } else {
            await (db.update(db.syncOutbox)..where((x) => x.id.equals(o.id))).write(SyncOutboxCompanion(
                attempts: Value(o.attempts + 1), lastError: Value(rejected[o.id] ?? 'not acknowledged')));
          }
        }
      });
      if (rejected.isNotEmpty) {
        throw SyncException('${rejected.length} changes rejected: ${rejected.values.first}');
      }
      if (batch.length == candidates.length) return;
    }
  }

  Future<void> _pull() async {
    final since = await db.getSetting('pull_cursor') ?? '';
    final res = await _json(_http.get(_u('/sync/pull', {'since': since}), headers: _headers));
    final ch = (res['changes'] as Map<String, dynamic>?) ?? const {};
    List<Map<String, dynamic>> rows(String k) => ((ch[k] as List?) ?? const []).cast<Map<String, dynamic>>();
    const s = syncSerializer;
    await db.transaction(() async {
      for (final r in rows('outlets')) {
        await db.into(db.outlets).insertOnConflictUpdate(Outlet.fromJson(r, serializer: s));
      }
      for (final r in rows('users')) {
        await db.into(db.users).insertOnConflictUpdate(User.fromJson(r, serializer: s));
      }
      for (final r in rows('restaurant_tables')) {
        await db.into(db.restaurantTables).insertOnConflictUpdate(DiningTable.fromJson(r, serializer: s));
      }
      for (final r in rows('categories')) {
        await db.into(db.categories).insertOnConflictUpdate(Category.fromJson(r, serializer: s));
      }
      for (final r in rows('items')) {
        await db.into(db.items).insertOnConflictUpdate(MenuItem.fromJson(r, serializer: s));
      }
      await _applyRunningOrders(rows('orders'), rows('kots'), rows('order_lines'));
      await db.setSetting('pull_cursor', res['server_time'] as String);
    });
  }

  /// Applies running orders from the other devices of this client, so every
  /// counter sees the same busy tables. `orders` / `order_lines`: the newer
  /// `updated_at` wins (this device's unsent edits are kept and pushed later);
  /// `kots` are insert-only. Rows of an order this device does not have are
  /// skipped. Runs inside the pull transaction.
  Future<void> _applyRunningOrders(List<Map<String, dynamic>> orders, List<Map<String, dynamic>> kots,
      List<Map<String, dynamic>> lines) async {
    const s = syncSerializer;
    Future<PosOrder?> localOrder(String id) =>
        (db.select(db.orders)..where((x) => x.id.equals(id))).getSingleOrNull();

    for (final r in orders) {
      final o = PosOrder.fromJson({...r, 'opened_by': r['opened_by'] ?? '', 'covers': r['covers'] ?? 1},
          serializer: s);
      final mine = await localOrder(o.id);
      if (mine == null || o.updatedAt.isAfter(mine.updatedAt)) {
        await db.into(db.orders).insertOnConflictUpdate(o);
      }
    }
    for (final r in kots) {
      if (await localOrder(r['order_id'] as String) == null) continue;
      await db.into(db.kots).insert(Kot.fromJson({...r, 'created_by': r['created_by'] ?? ''}, serializer: s),
          mode: InsertMode.insertOrIgnore);
    }
    for (final r in lines) {
      if (await localOrder(r['order_id'] as String) == null) continue;
      final l = OrderLine.fromJson(
          {...r, 'note': r['note'] ?? '', 'created_by': r['created_by'] ?? '', 'status': r['status'] ?? 'active'},
          serializer: s);
      final mine = await (db.select(db.orderLines)..where((x) => x.id.equals(l.id))).getSingleOrNull();
      if (mine == null || l.updatedAt.isAfter(mine.updatedAt)) {
        await db.into(db.orderLines).insertOnConflictUpdate(l);
      }
    }
  }

  Future<void> _ensureBillNumbers() async {
    if (await pos.remainingBillNumbers() >= lowWaterMark) return;
    final fy = financialYear(DateTime.now());
    final r = await _json(_http.post(_u('/bill-blocks/reserve'),
        headers: _headers,
        body: jsonEncode({
          'outlet_id': pos.ctx.outletId,
          'device_id': pos.ctx.deviceId,
          'fy': fy,
          'size': blockSize,
        })));
    await db.into(db.billNumberBlocks).insertOnConflictUpdate(BillBlock(
          id: r['id'] as String,
          clientId: pos.ctx.clientId,
          outletId: pos.ctx.outletId,
          deviceId: pos.ctx.deviceId,
          fy: r['fy'] as String,
          startNo: r['start_no'] as int,
          endNo: r['end_no'] as int,
          createdAt: DateTime.now().toUtc(),
        ));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}
