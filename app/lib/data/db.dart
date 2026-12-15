import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'db.g.dart';

// ---------------------------------------------------------------- Setup

class Clients extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get code => text()();
  @override
  Set<Column> get primaryKey => {id};
}

class Outlets extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get name => text()();
  TextColumn get address => text().withDefault(const Constant(''))();
  TextColumn get gstin => text().withDefault(const Constant(''))();
  TextColumn get fssai => text().withDefault(const Constant(''))(); // added in schema 2
  TextColumn get phone => text().withDefault(const Constant(''))();
  TextColumn get billPrefix => text().withDefault(const Constant('INV'))();
  IntColumn get gstRateBp => integer().withDefault(const Constant(500))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class Users extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text().nullable()();
  TextColumn get name => text()();
  TextColumn get role => text()(); // owner | manager | cashier | captain
  TextColumn get pinHash => text()();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class Devices extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get name => text()();
  TextColumn get platform => text()();
  DateTimeColumn get lastSeenAt => dateTime().nullable()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('DiningTable')
class RestaurantTables extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get name => text()();
  TextColumn get area => text().withDefault(const Constant(''))();
  IntColumn get seats => integer().withDefault(const Constant(4))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

// ---------------------------------------------------------------- Menu

class Categories extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get name => text()();
  TextColumn get nameHi => text().withDefault(const Constant(''))();
  TextColumn get color => text().withDefault(const Constant('#7A1F2B'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MenuItem')
class Items extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get categoryId => text().references(Categories, #id)();
  TextColumn get name => text()();
  TextColumn get nameHi => text().withDefault(const Constant(''))();
  // ignore: recursive_getters
  IntColumn get pricePaise => integer().check(pricePaise.isBiggerOrEqualValue(0))();
  IntColumn get taxRateBp => integer().withDefault(const Constant(500))();
  BoolColumn get isVeg => boolean().withDefault(const Constant(true))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('PriceChange')
class ItemPriceHistory extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get itemId => text().references(Items, #id)();
  IntColumn get oldPricePaise => integer()();
  IntColumn get newPricePaise => integer()();
  TextColumn get changedBy => text()();
  DateTimeColumn get changedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

// ---------------------------------------------------------------- Selling

@DataClassName('PosOrder')
class Orders extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get deviceId => text()();
  TextColumn get tableId => text().nullable()();
  TextColumn get orderType => text()(); // dine_in | takeaway
  IntColumn get covers => integer().withDefault(const Constant(1))();
  TextColumn get status => text()(); // open | billed | cancelled
  TextColumn get openedBy => text()();
  DateTimeColumn get openedAt => dateTime()();
  DateTimeColumn get closedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class OrderLines extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get orderId => text().references(Orders, #id)();
  TextColumn get itemId => text()();
  TextColumn get itemName => text()();
  IntColumn get unitPricePaise => integer()();
  IntColumn get taxRateBp => integer()();
  IntColumn get qty => integer()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get kotId => text().nullable()();
  TextColumn get status => text()(); // active | cancelled
  TextColumn get createdBy => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class Kots extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get orderId => text().references(Orders, #id)();
  TextColumn get deviceId => text()();
  IntColumn get kotNo => integer()();
  TextColumn get createdBy => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// Kitchen display progress of one order line, written once the kitchen
/// touches it (no row = still cooking). Newest `updated_at` wins.
@DataClassName('KitchenMark')
class KotLineStatus extends Table {
  TextColumn get id => text()(); // the order line
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get kotId => text()();
  TextColumn get orderId => text()();
  TextColumn get state => text()(); // cooking | done | served
  DateTimeColumn get doneAt => dateTime().nullable()();
  DateTimeColumn get servedAt => dateTime().nullable()();
  TextColumn get deviceId => text()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class Bills extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get deviceId => text()();
  TextColumn get orderId => text()();
  TextColumn get fy => text()();
  IntColumn get billNo => integer()();
  TextColumn get billNumber => text()();
  TextColumn get tableLabel => text().named('table_name').withDefault(const Constant(''))();
  TextColumn get orderType => text()();
  IntColumn get subtotalPaise => integer()();
  TextColumn get discountKind => text()();
  IntColumn get discountValue => integer()();
  IntColumn get discountPaise => integer()();
  TextColumn get discountReason => text().withDefault(const Constant(''))();
  TextColumn get discountApprovedBy => text().nullable()();
  IntColumn get taxablePaise => integer()();
  IntColumn get cgstPaise => integer()();
  IntColumn get sgstPaise => integer()();
  IntColumn get roundOffPaise => integer()();
  IntColumn get totalPaise => integer()();
  TextColumn get createdBy => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
  @override
  List<Set<Column>> get uniqueKeys => [
        {outletId, fy, billNo}
      ];
}

class BillLines extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get billId => text().references(Bills, #id)();
  TextColumn get itemId => text()();
  TextColumn get itemName => text()();
  IntColumn get qty => integer()();
  IntColumn get unitPricePaise => integer()();
  IntColumn get taxRateBp => integer()();
  IntColumn get grossPaise => integer()();
  IntColumn get discountPaise => integer()();
  IntColumn get taxablePaise => integer()();
  IntColumn get taxPaise => integer()();
  @override
  Set<Column> get primaryKey => {id};
}

class Payments extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get billId => text().references(Bills, #id)();
  TextColumn get method => text()(); // cash | upi | card
  IntColumn get amountPaise => integer()();
  TextColumn get reference => text().withDefault(const Constant(''))();
  TextColumn get createdBy => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

// ---------------------------------------------------------------- Integrity

@DataClassName('BillVoid')
class Voids extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get billId => text().references(Bills, #id).unique()();
  TextColumn get reason => text()();
  TextColumn get voidedBy => text()();
  TextColumn get approvedBy => text()();
  TextColumn get deviceId => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AuditEntry')
class AuditLog extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get deviceId => text()();
  TextColumn get userId => text()();
  TextColumn get action => text()();
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  TextColumn get beforeJson => text().nullable()();
  TextColumn get afterJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get prevHash => text()();
  TextColumn get hash => text()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('BillBlock')
class BillNumberBlocks extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get deviceId => text()();
  TextColumn get fy => text()();
  IntColumn get startNo => integer()();
  IntColumn get endNo => integer()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

// ---------------------------------------------------------------- Device only

// ---------------------------------------------------------------- Stock

/// A counted dish (bakery, bottled drinks: [itemId] is the dish) or a raw
/// material. Quantities are whole base units of [unit]: pcs, g or ml.
@DataClassName('StockItem')
class StockItems extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get itemId => text().nullable()();
  TextColumn get name => text()();
  TextColumn get nameHi => text().withDefault(const Constant(''))();
  TextColumn get unit => text()(); // pcs | g | ml
  IntColumn get lowLevel => integer().withDefault(const Constant(0))();
  BoolColumn get stopAtZero => boolean().withDefault(const Constant(false))();
  /// Last purchase: [costPaise] paid for [costQty] base units.
  IntColumn get costPaise => integer().withDefault(const Constant(0))();
  IntColumn get costQty => integer().withDefault(const Constant(0))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// One ingredient of a dish: [qty] base units of [stockItemId] per dish.
@DataClassName('RecipeLine')
class RecipeLines extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get itemId => text()();
  TextColumn get stockItemId => text()();
  IntColumn get qty => integer()();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// Insert-only change of stock: + in, - out.
/// kind: sale | void | purchase | wastage | count | production | used
@DataClassName('StockMove')
class StockMoves extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text()();
  TextColumn get outletId => text()();
  TextColumn get deviceId => text()();
  TextColumn get stockItemId => text()();
  TextColumn get kind => text()();
  IntColumn get qty => integer()();
  IntColumn get costPaise => integer().nullable()();
  TextColumn get refId => text().nullable()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get createdBy => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// The server's running total per outlet, as of the last pull. This
/// device's moves sent after that pull are added on top.
@DataClassName('StockLevel')
class StockLevels extends Table {
  TextColumn get outletId => text()();
  TextColumn get stockItemId => text()();
  IntColumn get qty => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {outletId, stockItemId};
}

@DataClassName('OutboxEntry')
class SyncOutbox extends Table {
  TextColumn get id => text()(); // change_id sent to the server
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  TextColumn get op => text()(); // insert | upsert
  TextColumn get payloadJson => text()();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get sentAt => dateTime().nullable()();
  TextColumn get lastError => text().nullable()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Setting')
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  @override
  Set<Column> get primaryKey => {key};
}

/// Tables whose rows may never be updated or deleted once written.
const insertOnlyTables = [
  'bills',
  'bill_lines',
  'payments',
  'voids',
  'audit_log',
  'kots',
  'item_price_history',
  'stock_moves',
];

@DriftDatabase(tables: [
  Clients,
  Outlets,
  Users,
  Devices,
  RestaurantTables,
  Categories,
  Items,
  ItemPriceHistory,
  Orders,
  OrderLines,
  Kots,
  KotLineStatus,
  Bills,
  BillLines,
  Payments,
  Voids,
  AuditLog,
  BillNumberBlocks,
  StockItems,
  RecipeLines,
  StockMoves,
  StockLevels,
  SyncOutbox,
  Settings,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  factory AppDatabase.open() => AppDatabase(driftDatabase(
        name: 'marwar_pos',
        web: DriftWebOptions(
          sqlite3Wasm: Uri.parse('sqlite3.wasm'),
          driftWorker: Uri.parse('drift_worker.js'),
        ),
      ));

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          // Enforce insert-only at the database level, not just in code.
          for (final t in insertOnlyTables) {
            await customStatement('''
              CREATE TRIGGER ${t}_no_update BEFORE UPDATE ON $t
              BEGIN SELECT RAISE(ABORT, '$t is insert-only'); END''');
            await customStatement('''
              CREATE TRIGGER ${t}_no_delete BEFORE DELETE ON $t
              WHEN (SELECT value FROM settings WHERE key = 'allow_reset') IS NOT '1'
              BEGIN SELECT RAISE(ABORT, '$t is insert-only'); END''');
          }
          await customStatement(
              'CREATE INDEX idx_bills_created ON bills (created_at)');
          await customStatement(
              'CREATE INDEX idx_order_lines_order ON order_lines (order_id)');
          await customStatement(
              'CREATE INDEX idx_outbox_pending ON sync_outbox (sent_at, created_at)');
          await customStatement(
              'CREATE INDEX idx_orders_status ON orders (status, table_id)');
          await _kitchenIndexes();
          await _stockIndexes();
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) await m.addColumn(outlets, outlets.fssai);
          if (from < 3) {
            await m.createTable(kotLineStatus);
            await _kitchenIndexes();
          }
          if (from < 4) {
            for (final TableInfo t in [stockItems, recipeLines, stockMoves, stockLevels]) {
              await m.createTable(t);
            }
            await customStatement('DROP TRIGGER IF EXISTS stock_moves_no_update');
            await customStatement('DROP TRIGGER IF EXISTS stock_moves_no_delete');
            await _insertOnly('stock_moves');
            await _stockIndexes();
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  Future<void> _insertOnly(String t) async {
    await customStatement('''
      CREATE TRIGGER ${t}_no_update BEFORE UPDATE ON $t
      BEGIN SELECT RAISE(ABORT, '$t is insert-only'); END''');
    await customStatement('''
      CREATE TRIGGER ${t}_no_delete BEFORE DELETE ON $t
      WHEN (SELECT value FROM settings WHERE key = 'allow_reset') IS NOT '1'
      BEGIN SELECT RAISE(ABORT, '$t is insert-only'); END''');
  }

  Future<void> _stockIndexes() async {
    await customStatement('CREATE INDEX IF NOT EXISTS idx_stock_moves_item ON stock_moves (stock_item_id, created_at)');
    await customStatement('CREATE INDEX IF NOT EXISTS idx_recipe_lines_item ON recipe_lines (item_id)');
  }

  Future<void> _kitchenIndexes() async {
    await customStatement('CREATE INDEX IF NOT EXISTS idx_kots_created ON kots (created_at)');
    await customStatement('CREATE INDEX IF NOT EXISTS idx_order_lines_kot ON order_lines (kot_id)');
    await customStatement('CREATE INDEX IF NOT EXISTS idx_kot_line_status_kot ON kot_line_status (kot_id)');
  }

  // ---- settings helpers
  Future<String?> getSetting(String key) async =>
      (await (select(settings)..where((s) => s.key.equals(key))).getSingleOrNull())?.value;

  Future<void> setSetting(String key, String value) =>
      into(settings).insertOnConflictUpdate(Setting(key: key, value: value));

  Stream<String?> watchSetting(String key) =>
      (select(settings)..where((s) => s.key.equals(key))).watchSingleOrNull().map((s) => s?.value);
}
