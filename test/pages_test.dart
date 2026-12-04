import 'package:cafe_cashier/assistant_ai.dart';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/extras.dart';
import 'package:cafe_cashier/main.dart';
import 'package:cafe_cashier/home.dart';
import 'package:cafe_cashier/assistant.dart';
import 'package:cafe_cashier/tables.dart';
import 'package:cafe_cashier/pages.dart';
import 'package:cafe_cashier/pages2.dart';
import 'package:cafe_cashier/pages3.dart';
import 'package:cafe_cashier/purchases_extra.dart';

void main() {
  Voice.disabled = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    databaseFactoryFfi.setDatabasesPath(dir.path);
    final data = File('assets/cafe.db').readAsBytesSync();
    File('${dir.path}/cafe.db').writeAsBytesSync(data);
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)');
    final u = await Db.d.rawQuery("SELECT * FROM users WHERE role='admin' LIMIT 1");
    Session.user = Map<String, Object?>.of(u.first);
  });

  final pages = <String, Widget>{
    'home': const HomePage(),
    'pos': const PosPage(),
    'assistant': const AssistantSheet(),
    'tables': const TablesPage(),
    'kitchen': const KitchenPage(),
    'shifts': const ShiftsPage(),
    'reports': const ReportsPage(),
    'sales': const SalesSummaryPage(),
    'items': const ItemsPage(),
    'inventory': const InventoryPage(),
    'suppliers': const SuppliersPage(),
    'purchases': const PurchasesPage(),
    'orders': const PurchaseOrdersPage(),
    'expenses': const ExpensesPage(),
    'salaries': const SalariesPage(),
    'treasury': const TreasuryPage(),
    'emp': const EmpConsumptionPage(),
    'returns': const SalesReturnsPage(),
    'customers': const CustomersPage(),
    'settings': const SettingsHub(),
    'tablesadmin': const TablesAdminPage(),
    'more': const MorePage(),
    'dash': const DashboardPage(),
    'logs': const ActivityLogsPage(),
  };
  for (final e in pages.entries) {
    testWidgets('page ${e.key}', (t) async {
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.75;
      await t.pumpWidget(MaterialApp(
          theme: luxTheme(),
          builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
          home: Scaffold(body: e.value)));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
        await t.pump(const Duration(milliseconds: 100));
      }
      final ex = t.takeException();
      expect(ex, isNull, reason: '${e.key}: $ex');
    });
  }

  testWidgets('table detail regular + rental render', (t) async {
    t.view.physicalSize = const Size(1080, 2200);
    t.view.devicePixelRatio = 2.75;
    for (final p in [('table1', 'ترابيزة 1', false), ('بلايستيشن 1', 'بلايستيشن 1', true)]) {
      await t.pumpWidget(MaterialApp(theme: luxTheme(), builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!), home: TableDetail(tableId: p.$1, name: p.$2, isRental: p.$3)));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(t.takeException(), isNull, reason: p.$2);
    }
  });

  test('assistant parser', () async {
    final items = await Db.q('SELECT name, price FROM items LIMIT 3');
    final n0 = '${items[0]['name']}', n1 = '${items[1]['name']}';
    var c = await parseCommand('اتنين $n0 و 3 $n1 على ترابيزة 3');
    print('parsed: ${c.kind} table=${c.table?['name']} lines=${c.lines.map((l) => '${l.qty} ${l.item['name']}').toList()}');
    expect(c.kind, 'order');
    expect(c.table, isNotNull);
    expect(c.lines.firstWhere((l) => l.item['name'] == n0).qty, 2);
    expect(c.lines.firstWhere((l) => l.item['name'] == n1).qty, 3);
    c = await parseCommand('مبيعات النهارده');
    expect(c.query, 'sales');
    c = await parseCommand('هات $n0');
    expect(c.lines.first.qty, 1);

    // one natural sentence: items + a NEW table + a customer name
    c = await parseCommand('واحد $n0 واتنين $n1 على ترابيزة جديدة وخلي اسمها السنطة');
    print('new-table parse: kind=${c.kind} newTable=${c.newTable} customer=${c.customer} lines=${c.lines.map((l) => '${l.qty} ${l.item['name']}').toList()}');
    expect(c.kind, 'order');
    // his later rule: the cafe has a fixed set of tables, so "جديدة" never creates one
    expect(c.newTable, isFalse);
    expect(c.customer, 'السنطة');
    expect(c.lines.firstWhere((l) => l.item['name'] == n0).qty, 1);
    expect(c.lines.firstWhere((l) => l.item['name'] == n1).qty, 2);

    // customer on an existing table
    c = await parseCommand('خلي اسمها السنطة على ترابيزة 3');
    expect(c.customer, 'السنطة');
    expect(c.table, isNotNull);

    // his reported bug: customer inside an existing table, must NOT create a table
    c = await parseCommand('خلي التربيزه عميل جواها السنطة');
    print('cust-in-table: kind=${c.kind} customer=${c.customer} newTable=${c.newTable} table=${c.table?['name']}');
    expect(c.kind, 'customer');
    expect(c.customer, 'السنطة');
    expect(c.newTable, isFalse);
    expect(c.table, isNull);

    c = await parseCommand('خلي التربيزه فيها السنطة');
    expect(c.customer, 'السنطة');
    expect(c.newTable, isFalse);

    // real-phone bug: items + a table NAME (not a customer) in one sentence.
    // His fixed set of tables means "جديدة" never creates one any more: it asks which table.
    c = await parseCommand('افتح تربيزه جديده وحط فيها 2 $n0 واسم التربيزه المعلم');
    print('table-name parse: kind=${c.kind} newTable=${c.newTable} askWhich=${c.askWhich} tableName=${c.tableName} customer=${c.customer}');
    expect(c.newTable, isFalse);
    expect(c.addTable, isFalse);
    expect(c.tableName, 'المعلم');
    expect(c.customer, '');
    expect(c.lines.firstWhere((l) => l.item['name'] == n0).qty, 2);

    c = await parseCommand('$n0 على ترابيزة جديدة باسم المعلم');
    expect(c.newTable, isFalse);
    expect(c.tableName, 'المعلم');
    expect(c.customer, '');
    expect(c.lines, isNotEmpty);

    // a sentence must never be stored as a name
    c = await parseCommand('ترابيزة جديدة باسم $n0 وشاي كتير');
    expect(c.tableName, '');

    // his rule: a fixed set of tables. "افتح ترابيزة جديدة" must not create a 34th.
    final before = (await Db.q('SELECT id FROM tables_config')).length;
    c = await parseCommand('افتح ترابيزة جديدة');
    expect(c.newTable, isFalse);
    expect(c.addTable, isFalse);
    expect(c.askWhich, isTrue);
    expect((await Db.q('SELECT id FROM tables_config')).length, before);

    // naming an existing number opens that exact table
    c = await parseCommand('افتح ترابيزة 5');
    expect(c.table, isNotNull);
    expect(norm('${c.table!['name']}'), contains('5'));
    expect(c.newTable, isFalse);

    // his tables are named with Arabic-Indic digits: "ترابيزة ١" ... "ترابيزة ٢٠"
    c = await parseCommand('افتح ترابيزة ٥');
    expect(c.table, isNotNull, reason: 'Arabic-Indic ٥ must open table 5');
    expect(norm('${c.table!['name']}'), contains('5'));
    c = await parseCommand('افتح ترابيزة ٢٠');
    expect(c.table, isNotNull, reason: 'Arabic-Indic ٢٠ must open table 20');
    expect(norm('${c.table!['name']}'), contains('20'));

    // an explicit add is the only thing that creates
    c = await parseCommand('ضيف ترابيزة');
    expect(c.newTable, isTrue);
    expect(c.addTable, isTrue);
    c = await parseCommand('زود ترابيزة زيادة');
    expect(c.addTable, isTrue);

    // removing a line
    c = await parseCommand('شيل $n0 من ترابيزة 3');
    expect(c.removeMode, isTrue);
    expect(c.lines, isNotEmpty);
  });

  test('learned phrases are reused without the AI', () async {
    final phrase = 'واحد قهوه واتنين شاي علي ترابيزه جديده وخلي اسمها السنطه';
    await rememberPhrase(phrase, {
      'intent': 'order',
      'table': null,
      'customer': 'السنطة',
      'new_table': true,
      'lines': [
        {'item': 'قهوة', 'qty': 1},
        {'item': 'شاي', 'qty': 2}
      ],
    });
    final exact = await recallPhrase(phrase);
    expect(exact, isNotNull);
    expect(exact!['customer'], 'السنطة');
    expect(exact['new_table'], isTrue);
    expect((exact['lines'] as List).length, 2);
    // a reworded sentence with the same words is still recalled
    final near = await recallPhrase('واحد قهوه واتنين شاي علي ترابيزه جديده وخلي اسمها السنطه يا معلم');
    expect(near, isNotNull);
    expect(await learnedCount(), greaterThan(0));
  });

  test('shift + order + close flow', () async {
    final now = DateTime.now();
    final bd = bizDate(now);
    // open shift
    await Db.insert('shifts', {'shift_id': 'SH_T', 'cashier_name': 'test', 'start_time': ts(now), 'status': 'open', 'start_cash': 100.0, 'shift_type': 'cashier', 'business_date': bd, 'cashier_id': 1}, idCol: 'shift_id');
    await Session.loadShift();
    expect(Session.shift, isNotNull);
    final item = (await Db.q("SELECT name, price FROM items WHERE raw_materials LIKE '%material%' LIMIT 1")).first;
    await Db.insert('orders', {'id': 'o_t', 'table_id': 'table1', 'item_name': item['name'], 'price': item['price'], 'quantity': 2, 'order_time': ts(now), 'shift_id': 'SH_T', 'business_date': bd, 'status': 'pending', 'payment_status': 'pending', 'month': now.month, 'year': now.year});
    final ords = await Db.q("SELECT * FROM orders WHERE table_id='table1'");
    final err = await closeTable('table1', 'ترابيزة 1', 'cash', ords, null);
    print('closeTable err=$err');
    final sale = await Db.q("SELECT * FROM sales WHERE shift_id='SH_T'");
    expect(sale.length, 1);
    expect(num0(sale.first['price']) * num0(sale.first['quantity']), num0(item['price']) * 2);
    final left = await Db.q("SELECT * FROM orders WHERE table_id='table1'");
    expect(left, isEmpty);
    final st = await Biz.stats(bd);
    print('stats=$st');
    expect(st['expected'], 100 + num0(item['price']) * 2 - st['expenses']! - st['salaries']!);
    final q = await Db.q("SELECT COUNT(*) n FROM sync_queue WHERE done=0");
    print('queue=${q.first}');
  });
}
