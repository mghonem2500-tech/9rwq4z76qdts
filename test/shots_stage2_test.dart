import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/extras.dart';
import 'package:cafe_cashier/main.dart';
import 'package:cafe_cashier/pages2.dart';
import 'package:cafe_cashier/purchases_extra.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  String supId = '', invId = '';
  setUpAll(() async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    databaseFactoryFfi.setDatabasesPath(dir.path);
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    for (final t in ['purchase_orders', 'purchase_returns']) {
      try {
        await Db.d.execute('ALTER TABLE $t ADD COLUMN items_json TEXT');
      } catch (_) {}
    }
    await Db.d.execute('CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)');
    final u = await Db.d.rawQuery("SELECT * FROM users WHERE role='admin' LIMIT 1");
    Session.user = Map<String, Object?>.of(u.first);

    supId = newId('sup_');
    await Db.insert('suppliers', {'id': supId, 'name': 'مورد البن', 'phone': '01000000000', 'address': '', 'notes': '', 'created_at': ts(DateTime.now())});
    final items = await Db.q('SELECT id, name FROM inventory LIMIT 2');
    final lines = [
      {'inventory_id': '${items[0]['id']}', 'iname': '${items[0]['name']}', 'qty': 5, 'unit': 'كجم', 'unit_price': 120, 'total_price': 600},
      {'inventory_id': '', 'iname': 'شنط تغليف', 'qty': 100, 'unit': 'شنطة', 'unit_price': 1.5, 'total_price': 150},
    ];
    invId = newId('inv_');
    await Db.insert('supplier_invoices', {
      'id': invId,
      'supplier_id': supId,
      'invoice_date': ymd(DateTime.now()),
      'total_amount': 750,
      'paid_amount': 300,
      'items_json': jsonEncode(lines),
      'image_path': '',
      'notes': 'فاتورة البن',
      'created_at': ts(DateTime.now()),
    });
    await Db.insert('supplier_payments', {'id': newId('pay_'), 'invoice_id': invId, 'supplier_id': supId, 'amount': 300, 'paid_by': 'محمد', 'paid_at': ts(DateTime.now()), 'notes': ''});
    await Db.insert('purchase_returns', {
      'id': newId('ret_'),
      'invoice_id': invId,
      'supplier_id': supId,
      'return_date': ymd(DateTime.now()),
      'return_type': 'invoice',
      'total_amount': 150,
      'notes': 'شنط مقطوعة',
      'created_by': 'محمد',
      'created_at': ts(DateTime.now()),
      'items_json': jsonEncode([lines[1]]),
    });
    await Db.insert('purchase_orders', {
      'id': newId('po_'),
      'supplier_id': supId,
      'order_date': ymd(DateTime.now()),
      'status': 'draft',
      'notes': 'طلب الأسبوع',
      'business_date': bizDate(),
      'created_by': 'محمد',
      'converted_invoice_id': '',
      'converted_at': '',
      'created_at': ts(DateTime.now()),
      'items_json': jsonEncode(lines),
    });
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

  final key = GlobalKey();
  Future<void> shoot(WidgetTester t, String name) async {
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await b.toImage(pixelRatio: 1.0);
      final d = await im.toByteData(format: ui.ImageByteFormat.png);
      Directory('/tmp/shots2').createSync(recursive: true);
      File('/tmp/shots2/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
    });
  }

  Widget wrap(Widget w) => RepaintBoundary(
      key: key,
      child: MaterialApp(
          theme: luxTheme().copyWith(textTheme: luxTheme().textTheme.apply(fontFamily: 'Noto')),
          builder: (c, w2) => Directionality(textDirection: TextDirection.rtl, child: w2!),
          home: w));

  for (final e in {'purchases': const PurchasesPage(), 'orders': const PurchaseOrdersPage()}.entries) {
    testWidgets('shot ${e.key}', (t) async {
      await loadFont();
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.75;
      await t.pumpWidget(wrap(Scaffold(body: e.value)));
      for (var i = 0; i < 5; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(t.takeException(), isNull);
      await shoot(t, e.key);
    });
  }

  testWidgets('shot statement', (t) async {
    await loadFont();
    t.view.physicalSize = const Size(1080, 2200);
    t.view.devicePixelRatio = 2.75;
    await t.pumpWidget(wrap(Scaffold(body: Builder(builder: (c) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showSupplierStatement(c, supId));
      return const SizedBox();
    }))));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.takeException(), isNull);
    await shoot(t, 'statement');
  });
}
