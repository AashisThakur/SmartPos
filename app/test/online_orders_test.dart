import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/l10n/strings.dart';
import 'package:marwar_pos/services/bootstrap.dart';
import 'package:marwar_pos/services/pos_service.dart';
import 'package:marwar_pos/services/report_service.dart';
import 'package:marwar_pos/services/sync_service.dart';
import 'package:marwar_pos/ui/app_state.dart';
import 'package:marwar_pos/ui/online_screen.dart';
import 'package:marwar_pos/ui/theme.dart';

import 'sqlite_host.dart';

/// A fake server with one new Zomato order; accepting it works once.
class FakeServer {
  FakeServer(this.dish);
  final MenuItem dish;
  String status = 'new';
  String? orderId;
  final requests = <http.Request>[];

  Map<String, dynamic> get order => {
        'id': '7b4a3f9e-0000-4000-8000-000000000001',
        'outlet_id': 'x',
        'channel': 'zomato',
        'external_id': 'ZO-482113',
        'customer_name': 'Priya Bhati',
        'customer_phone': '+91 98xxx xx412',
        'address': '12, Shastri Nagar, Jodhpur',
        'fulfilment': 'delivery',
        'items': [
          {'item_id': dish.id, 'name': dish.name, 'qty': 2, 'unit_price_paise': dish.pricePaise, 'tax_rate_bp': dish.taxRateBp, 'note': 'less spicy'}
        ],
        'note': 'Send cutlery',
        'subtotal_paise': dish.pricePaise * 2,
        'total_paise': 54600,
        'paid_online': true,
        'status': status,
        'reject_reason': null,
        'order_id': orderId,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'timeline': [
          {'at': DateTime.now().toUtc().toIso8601String(), 'status': 'new', 'note': 'Received from Zomato'}
        ],
      };

  late final client = MockClient((req) async {
    requests.add(req);
    if (req.method == 'GET' && req.url.path.endsWith('/online-orders')) {
      return http.Response(jsonEncode({'orders': [order], 'demo': true}), 200);
    }
    if (req.url.path.endsWith('/accept')) {
      if (status != 'new') return http.Response('{"detail":"order is already accepted"}', 409);
      status = 'accepted';
      orderId = (jsonDecode(req.body) as Map)['order_id'] as String;
      return http.Response(jsonEncode(order), 200);
    }
    if (req.url.path.endsWith('/ready')) {
      status = 'ready';
      return http.Response(jsonEncode(order), 200);
    }
    return http.Response('{}', 404);
  });
}

void main() {
  useHostSqlite();
  late AppDatabase db;
  late AppState state;
  late FakeServer server;

  setUpAll(() async {
    await initializeDateFormatting('en');
  });

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final ctx = await bootstrap(db, seedJson: File('assets/seed.json').readAsStringSync());
    final pos = PosService(db, ctx);
    final dish = (await db.select(db.items).get()).firstWhere((i) => i.name == 'Dal Baati Churma');
    server = FakeServer(dish);
    state = AppState(db: db, pos: pos, reports: ReportService(db), sync: SyncService(db, pos, client: server.client));
    await state.load();
    state.sync
      ..standalone = false
      ..serverUrl = 'https://pos.test';
    final cashier = (await pos.activeUsers()).firstWhere((u) => u.role == 'cashier');
    await state.login(cashier);
  });

  tearDown(() async {
    state.sync.dispose();
    await db.close();
  });

  test('accepting an online order claims it, opens a takeaway order and sends the KOT', () async {
    await state.sync.refreshOnline();
    expect(state.sync.newOnlineCount, 1);
    final o = state.sync.onlineOrders.single;
    expect((o.label, o.paidOnline, o.items.single.qty), ('ZOMATO ZO-482113', true, 2));

    final r = await state.acceptOnline(o);
    // the server was told which takeaway order it became
    expect(server.orderId, r.order.id);
    expect(r.order.orderType, 'takeaway');
    final lines = await state.pos.activeLines(r.order.id);
    expect(lines.single.qty, 2);
    expect(lines.single.note, 'less spicy');
    expect(lines.single.kotId, isNotNull); // already in the kitchen
    final kot = r.kot.map((l) => l.text).toList();
    expect(kot, contains('ZOMATO ZO-482113'));
    expect(kot, contains('NOTE: Send cutlery'));
    expect(state.sync.onlineForOrder(r.order.id)?.status, 'accepted');

    // a second accept (another counter) is refused, and no order is opened for it
    final before = (await state.db.select(state.db.orders).get()).length;
    await expectLater(state.acceptOnline(o), throwsA(isA<OnlineTaken>()));
    expect((await state.db.select(state.db.orders).get()).length, before);
  });

  test('when the kitchen finishes an online order it is marked ready, which tells the customer', () async {
    await state.sync.refreshOnline();
    final r = await state.acceptOnline(state.sync.onlineOrders.single);
    final ticket = (await state.kitchen.load()).single;
    expect(ticket.order.id, r.order.id);
    final o = await state.kitchenDone(ticket, ticket.lines);
    expect(o?.status, 'ready');
    expect(server.status, 'ready');
    expect(server.requests.where((q) => q.url.path.endsWith('/ready')), hasLength(1));
  });

  testWidgets('the Online screen fits a phone and accepts with one tap', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.pumpWidget(AppScope(
      state: state,
      child: MaterialApp(
        theme: buildTheme(),
        localizationsDelegates: const [SDelegate()],
        home: const Scaffold(body: OnlineScreen()),
      ),
    ));
    await settle();
    expect(find.text('ZO-482113'), findsOneWidget);
    expect(find.text('2 × Dal Baati Churma  (less spicy)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('online_accept_ZO-482113')));
    await settle();
    expect(server.status, 'accepted');
    expect(find.byKey(const Key('online_ready_ZO-482113')), findsOneWidget);
    await tester.tap(find.byKey(const Key('online_ready_ZO-482113')));
    await settle();
    expect(server.status, 'ready');
    await tester.pumpWidget(const SizedBox());
    await settle();
  });
}
