import 'package:cafe_cashier/assistant_ai.dart';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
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

  Future<void> loadFont() async {
    final lat = FontLoader('Roboto');
    lat.addFont(Future.value(ByteData.view(File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytesSync().buffer)));
    await lat.load();
    final l = FontLoader('Noto');
    for (final f in ['NotoKufiArabic-Regular', 'NotoKufiArabic-Bold']) {
      l.addFont(Future.value(ByteData.view(File('/usr/share/fonts/truetype/noto/$f.ttf').readAsBytesSync().buffer)));
    }
    await l.load();
  }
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
    'ai': const AssistantSettings(),
    'tablesadmin': const TablesAdminPage(),
    'more': const MorePage(),
    'dash': const DashboardPage(),
    'logs': const ActivityLogsPage(),
  };
  final key = GlobalKey();
  for (final e in {...pages, 'detail': const TableDetail(tableId: 'table1', name: 'ترابيزة 1', isRental: false)}.entries) {
    testWidgets('shot ${e.key}', (t) async {
      await loadFont();
      if (e.key == 'detail') await t.runAsync(() async {
        await Db.d.insert('orders', {'id': 'oo1', 'table_id': 'table1', 'item_name': 'قهوة', 'price': 20.0, 'quantity': 2, 'order_time': '2026-12-04 05:00:00', 'status': 'pending'}, conflictAlgorithm: ConflictAlgorithm.replace);
        await Db.d.insert('orders', {'id': 'oo2', 'table_id': 'table1', 'item_name': 'شاي', 'price': 10.0, 'quantity': 1, 'order_time': '2026-12-04 05:01:00', 'status': 'pending'}, conflictAlgorithm: ConflictAlgorithm.replace);
      });
      t.view.physicalSize = e.key == 'detail' ? const Size(1080, 2200) : const Size(1080, 2200);
      t.view.devicePixelRatio = 2.75;
      await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
          theme: luxTheme().copyWith(textTheme: luxTheme().textTheme.apply(fontFamily: 'Noto')),
          builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
          home: e.key == 'detail' ? e.value : Scaffold(body: e.value))));
      for (var i = 0; i < 4; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.runAsync(() async {
        final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final im = await b.toImage(pixelRatio: 1.0);
        final d = await im.toByteData(format: ui.ImageByteFormat.png);
        Directory('/tmp/shots').createSync(recursive: true);
        File('/tmp/shots/${e.key}.png').writeAsBytesSync(d!.buffer.asUint8List());
      });
    });
  }
}
