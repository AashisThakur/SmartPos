import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

import '../core/format.dart';
import '../data/db.dart';
import 'bootstrap.dart';
import 'online_orders.dart';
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

/// Another counter already accepted (or rejected) this online order.
class OnlineTaken implements Exception {}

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
  /// 3 = kitchen display progress (marks pulled before the update were skipped).
  static const pullVersion = '3';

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

  /// Zomato, Swiggy and WhatsApp orders for this outlet (active ones and
  /// those finished in the last 12 hours). Empty when not connected.
  List<OnlineOrder> onlineOrders = const [];
  /// The server lets this restaurant send itself test online orders.
  bool onlineDemo = false;
  int get newOnlineCount => onlineOrders.where((o) => o.isNew).length;

  OnlineOrder? onlineForOrder(String orderId) => onlineOrders.where((o) => o.orderId == orderId).firstOrNull;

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
      if (n > pending) _kick();
      pending = n;
      notifyListeners();
    });
    if (!standalone) _startTimer();
    notifyListeners();
  }

  /// A new change (a KOT, a dish marked ready) goes out within about a
  /// second instead of waiting for the next 10-second cycle, so the kitchen
  /// display and other counters see it quickly. Null switches this off.
  Duration? kickDelay = const Duration(seconds: 1);
  Timer? _kickTimer;

  void _kick() {
    final d = kickDelay;
    if (standalone || serverUrl == null || d == null) return;
    _kickTimer?.cancel();
    _kickTimer = Timer(d, syncNow);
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
    final j = await _enrol(code, key, deviceId: pos.ctx.deviceId, outletId: pos.ctx.outletId);
    if (j['client_id'] != pos.ctx.clientId) {
      throw SyncException('This device belongs to a different client');
    }
    await _saveToken(j['token'] as String);
  }

  Future<void> _saveToken(String token) async {
    _token = token;
    await db.setSetting('device_token', token);
  }

  /// POST /auth/device. The server answers with the restaurant (client) and
  /// outlet this device belongs to.
  Future<Map<String, dynamic>> _enrol(String clientCode, String enrollKey,
      {required String deviceId, String? outletId}) async {
    final r = await _http
        .post(_u('/auth/device'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'client_code': clientCode,
              'enroll_key': enrollKey,
              'device_id': deviceId,
              'device_name': 'Counter',
              'outlet_id': ?outletId,
              'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
            }))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 401) throw SyncException('Wrong restaurant code or counter key');
    if (r.statusCode >= 300) throw SyncException('Enrolment failed: ${r.statusCode} ${r.body}');
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  /// Connects this device to a restaurant on a server. Returns true when the
  /// device now belongs to a different restaurant than before (whoever is
  /// signed in should sign in again).
  ///
  /// - Already connected to the same restaurant (new key or server address):
  ///   the device keeps its id and its unsent bills.
  /// - Otherwise this is a new device on the server: fresh id, fresh audit
  ///   chain, server-reserved bill numbers; local demo bills are removed. When
  ///   the restaurant is a different one, its staff, menu and tables replace
  ///   the demo ones, downloaded first so a failed download changes nothing.
  Future<bool> connect({required String url, required String clientCode, required String enrollKey}) async {
    final code = clientCode.trim().toUpperCase(), key = enrollKey.trim();
    final oldUrl = serverUrl, oldToken = _token;
    var saved = false; // after this the new connection is stored: no rollback
    serverUrl = url.trim();
    try {
      if (!standalone && code == (await db.getSetting('client_code'))?.toUpperCase()) {
        final j = await _enrol(code, key, deviceId: pos.ctx.deviceId, outletId: pos.ctx.outletId);
        if (j['client_id'] != pos.ctx.clientId) throw SyncException('This device belongs to a different client');
        await _saveToken(j['token'] as String);
        await _saveConnection(code, key);
        saved = true;
        await syncNow(throwErrors: true);
        return false;
      }

      final deviceId = newId();
      final j = await _enrol(code, key, deviceId: deviceId, outletId: pos.ctx.outletId);
      final clientId = j['client_id'] as String;
      final outletId = (j['outlet_id'] as String?) ?? pos.ctx.outletId;
      final switching = clientId != pos.ctx.clientId;
      _token = j['token'] as String;
      Map<String, dynamic>? first;
      if (switching) {
        first = await _json(_http.get(_u('/sync/pull', {'since': ''}), headers: _headers));
        final users = ((first['changes'] as Map?)?['users'] as List?) ?? const [];
        if (!users.any((u) => (u as Map)['active'] == true)) {
          throw SyncException('This restaurant has no staff yet');
        }
      }
      final ctx = DeviceContext(clientId: clientId, outletId: outletId, deviceId: deviceId);
      await db.transaction(() async {
        await resetTransactions(db);
        if (switching) {
          await _replaceRestaurant(ctx, (j['client'] as Map?)?.cast<String, dynamic>() ?? {'name': code, 'code': code});
        }
        await db.setSetting('client_id', clientId);
        await db.setSetting('outlet_id', outletId);
        await db.setSetting('device_id', deviceId);
        await db.setSetting('device_token', _token!);
        await db.setSetting('pull_cursor', '');
        await _saveConnection(code, key);
        if (first != null) await _applyPull(first);
      });
      saved = true;
      pos.ctx = ctx;
      standalone = false;
      await syncNow(throwErrors: true);
      _startTimer();
      return switching;
    } catch (_) {
      if (!saved) {
        serverUrl = oldUrl;
        _token = oldToken;
      }
      rethrow;
    }
  }

  Future<void> _saveConnection(String code, String key) async {
    await db.setSetting('server_url', serverUrl!);
    await db.setSetting('client_code', code);
    await db.setSetting('enroll_key', key);
    await db.setSetting('standalone', '0');
  }

  /// Removes the previous restaurant's staff, menu and tables (transactions are
  /// already gone) and records the new restaurant and this device.
  Future<void> _replaceRestaurant(DeviceContext ctx, Map<String, dynamic> client) async {
    final tables = <TableInfo>[db.recipeLines, db.stockItems, db.items, db.categories, db.restaurantTables, db.users, db.devices, db.outlets, db.clients];
    for (final TableInfo t in tables) {
      await db.customStatement('DELETE FROM ${t.actualTableName}');
    }
    await db.into(db.clients).insert(Client(
        id: ctx.clientId, name: '${client['name'] ?? client['code']}', code: '${client['code'] ?? ''}'));
    await db.into(db.devices).insert(Device(
        id: ctx.deviceId,
        clientId: ctx.clientId,
        outletId: ctx.outletId,
        name: 'Counter',
        platform: kIsWeb ? 'web' : defaultTargetPlatform.name));
    db.notifyUpdates({for (final TableInfo t in tables) TableUpdate.onTable(t)});
  }

  Future<void> disconnect() async {
    _timer?.cancel();
    await db.setSetting('standalone', '1');
    standalone = true;
    onlineOrders = const [];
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
      await refreshOnline();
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

  /// Fetches the online orders. Never throws: an older server without online
  /// orders, or no internet, just leaves the list as it was.
  Future<void> refreshOnline() async {
    if (standalone || serverUrl == null) return;
    try {
      final r = await _json(_http.get(_u('/online-orders'), headers: _headers));
      onlineOrders = [for (final o in r['orders'] as List) OnlineOrder.fromJson(o as Map<String, dynamic>)];
      onlineDemo = r['demo'] == true;
      notifyListeners();
    } catch (_) {}
  }

  /// accept (with the [orderId] of the takeaway order this counter creates),
  /// reject (with a [reason]), ready, picked_up. Throws [OnlineTaken] when
  /// another counter got there first.
  Future<OnlineOrder> onlineAction(String id, String action, {String? orderId, String? reason}) async {
    if (standalone || serverUrl == null) throw SyncException('Not connected to the server');
    final r = await _http
        .post(_u('/online-orders/$id/$action'),
            headers: _headers,
            body: jsonEncode({if (orderId != null) 'order_id': orderId, if (reason != null) 'reason': reason}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 409) {
      await refreshOnline();
      throw OnlineTaken();
    }
    if (r.statusCode == 401) await _reauth();
    if (r.statusCode >= 300) throw SyncException('HTTP ${r.statusCode}: ${utf8.decode(r.bodyBytes)}');
    final o = OnlineOrder.fromJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
    onlineOrders = [for (final x in onlineOrders) x.id == o.id ? o : x];
    notifyListeners();
    return o;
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
    // stock levels in this response include every move pushed before now
    final started = DateTime.now().toUtc();
    final res = await _json(_http.get(_u('/sync/pull', {'since': since}), headers: _headers));
    await db.transaction(() async {
      await _applyPull(res);
      await db.setSetting('stock_pulled_at', isoUtc(started));
    });
  }

  /// Writes a pull response; the caller runs it inside a transaction.
  Future<void> _applyPull(Map<String, dynamic> res) async {
    final ch = (res['changes'] as Map<String, dynamic>?) ?? const {};
    // optional text columns may be NULL on the server; the device stores ''
    const blanks = {
      'outlets': ['address', 'gstin', 'fssai', 'phone'],
      'restaurant_tables': ['area'],
      'categories': ['name_hi'],
      'items': ['name_hi'],
      'stock_items': ['name_hi'],
      'stock_moves': ['note'],
    };
    List<Map<String, dynamic>> rows(String k) => [
          for (final r in ((ch[k] as List?) ?? const []).cast<Map<String, dynamic>>())
            {...r, for (final c in blanks[k] ?? const <String>[]) if (r[c] == null) c: ''}
        ];
    const s = syncSerializer;
    {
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
      await _applyKitchenMarks(rows('kot_line_status'));
      await _applyStock(rows('stock_items'), rows('recipe_lines'), rows('stock_moves'), rows('stock_levels'));
      await db.setSetting('pull_cursor', res['server_time'] as String);
    }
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

  /// Kitchen display progress from the other devices: newest `updated_at`
  /// wins; marks for tickets this device does not have are skipped.
  Future<void> _applyKitchenMarks(List<Map<String, dynamic>> marks) async {
    for (final r in marks) {
      final kot = await (db.select(db.kots)..where((x) => x.id.equals(r['kot_id'] as String))).getSingleOrNull();
      if (kot == null) continue;
      final m = KitchenMark.fromJson(r, serializer: syncSerializer);
      final mine = await (db.select(db.kotLineStatus)..where((x) => x.id.equals(m.id))).getSingleOrNull();
      if (mine == null || m.updatedAt.isAfter(mine.updatedAt)) {
        await db.into(db.kotLineStatus).insertOnConflictUpdate(m.toCompanion(false));
      }
    }
  }

  /// Stock items and recipes (newest wins, like the menu), stock history
  /// (insert-only) and the server's running totals.
  Future<void> _applyStock(List<Map<String, dynamic>> items, List<Map<String, dynamic>> recipes,
      List<Map<String, dynamic>> moves, List<Map<String, dynamic>> levels) async {
    const s = syncSerializer;
    for (final r in items) {
      await db.into(db.stockItems).insertOnConflictUpdate(StockItem.fromJson(r, serializer: s).toCompanion(false));
    }
    for (final r in recipes) {
      await db.into(db.recipeLines).insertOnConflictUpdate(RecipeLine.fromJson(r, serializer: s));
    }
    for (final r in moves) {
      await db.into(db.stockMoves).insert(StockMove.fromJson(r, serializer: s), mode: InsertMode.insertOrIgnore);
    }
    for (final r in levels) {
      await db.into(db.stockLevels).insertOnConflictUpdate(StockLevel.fromJson(r, serializer: s));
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
    _kickTimer?.cancel();
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}
