import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/purchases_extra.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    for (final ddl in [
      'CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)',
      'CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)',
    ]) {
      await Db.d.execute(ddl);
    }
    final u = await Db.d.rawQuery("SELECT * FROM users WHERE role='admin' LIMIT 1");
    Session.user = Map<String, Object?>.of(u.first);
  });

  Future<Map<String, Object?>> mkInv(String name) async {
    final id = newId('invitem_');
    await Db.insert('inventory', {'id': id, 'name': name, 'stock': 10, 'unit': 'كجم', 'min_stock': 2, 'avg_cost': 5.0, 'supplier_id': ''});
    return {'id': id, 'name': name, 'unit': 'كجم', 'avg_cost': 5.0};
  }

  Future<Map<String, Object?>> mkSup(String name) async {
    final id = newId('sup_');
    await Db.insert('suppliers', {'id': id, 'name': name, 'phone': '', 'address': '', 'notes': '', 'created_at': ts(DateTime.now())});
    return {'id': id, 'name': name};
  }

  Future<double> stockOf(String id) async => num0((await Db.one('SELECT stock FROM inventory WHERE id=?', [id]))?['stock']);

  test('lines round trip and total', () {
    final lines = [
      {'inventory_id': 'a', 'iname': 'سكر', 'qty': 2, 'unit': 'كجم', 'unit_price': 30, 'total_price': 60},
      {'inventory_id': 'b', 'iname': 'لبن', 'qty': 3, 'unit_price': 10.5, 'total_price': 31.5},
    ];
    final back = decodeLines(jsonEncode(lines));
    expect(back.length, 2);
    expect(back.first['iname'], 'سكر');
    expect(linesTotal(back), closeTo(91.5, 0.001));
    expect(decodeLines('[]'), isEmpty);
    expect(decodeLines(null), isEmpty);
    expect(decodeLines('not json'), isEmpty);
    expect(linesTotal([{'qty': 2, 'unit_price': 7.5}]), closeTo(15, 0.001));
  });

  test('applyStock moves inventory and logs the movement', () async {
    final it = await mkInv('جبنة');
    final before = await stockOf('${it['id']}');
    final lines = [
      {'inventory_id': it['id'], 'iname': 'جبنة', 'qty': 5, 'unit_price': 40, 'total_price': 200},
    ];
    await applyStock(lines, 1, invoiceId: 'inv_test', supplierId: 'sup_x', supplierName: 'مورد', note: 'اختبار');
    expect(await stockOf('${it['id']}'), closeTo(before + 5, 0.001));
    final log = await Db.one("SELECT * FROM raw_material_transactions WHERE invoice_id='inv_test' ORDER BY rowid DESC LIMIT 1");
    expect(log, isNotNull);
    expect(num0(log!['quantity']), 5);
    expect(log['transaction_type'], 'purchase');
    expect(log['supplier_id'], 'sup_x');

    await applyStock(lines, -1, invoiceId: 'inv_test', supplierId: 'sup_x', supplierName: 'مورد', note: 'مرتجع');
    expect(await stockOf('${it['id']}'), closeTo(before, 0.001));
    final log2 = await Db.one("SELECT * FROM raw_material_transactions WHERE transaction_type='purchase_return' AND invoice_id='inv_test'");
    expect(log2, isNotNull);
    expect(num0(log2!['quantity']), -5);
  });

  test('a purchase order converts to an invoice with stock, payment and status', () async {
    final it = await mkInv('دقيق');
    final sup = await mkSup('مورد الدقيق');
    final lines = [
      {'inventory_id': it['id'], 'iname': 'دقيق', 'qty': 4, 'unit': 'كجم', 'unit_price': 25, 'total_price': 100},
      {'inventory_id': '', 'iname': 'شنطة', 'qty': 2, 'unit_price': 10, 'total_price': 20},
    ];
    final poId = newId('po_');
    await Db.insert('purchase_orders', {
      'id': poId,
      'supplier_id': sup['id'],
      'order_date': ymd(DateTime.now()),
      'status': 'draft',
      'notes': '',
      'business_date': bizDate(),
      'created_by': 'test',
      'converted_invoice_id': '',
      'converted_at': '',
      'created_at': ts(DateTime.now()),
      'items_json': jsonEncode(lines),
    });
    final before = await stockOf('${it['id']}');
    final order = await Db.one('SELECT * FROM purchase_orders WHERE id=?', [poId]);
    final total = await applyOrderToInvoice(order!, 50);
    expect(total, closeTo(120, 0.001));

    final inv = await Db.one('SELECT * FROM supplier_invoices WHERE supplier_id=? ORDER BY created_at DESC LIMIT 1', [sup['id']]);
    expect(inv, isNotNull);
    expect(num0(inv!['total_amount']), closeTo(120, 0.001));
    expect(num0(inv['paid_amount']), closeTo(50, 0.001));
    expect(decodeLines(inv['items_json']).length, 2);
    expect(await stockOf('${it['id']}'), closeTo(before + 4, 0.001));

    final pay = await Db.one('SELECT * FROM supplier_payments WHERE invoice_id=?', [inv['id']]);
    expect(pay, isNotNull);
    expect(num0(pay!['amount']), closeTo(50, 0.001));

    final po2 = await Db.one('SELECT * FROM purchase_orders WHERE id=?', [poId]);
    expect(po2!['status'], 'converted');
    expect('${po2['converted_invoice_id']}', '${inv['id']}');
  });

  test('a return lowers stock and the supplier due', () async {
    final it = await mkInv('شاي');
    final sup = await mkSup('مورد الشاي');
    final now = DateTime.now();
    final invId = newId('inv_');
    final lines = [
      {'inventory_id': it['id'], 'iname': 'شاي', 'qty': 6, 'unit_price': 50, 'total_price': 300},
    ];
    await Db.insert('supplier_invoices', {
      'id': invId,
      'supplier_id': sup['id'],
      'invoice_date': ymd(now),
      'total_amount': 300,
      'paid_amount': 100,
      'items_json': jsonEncode(lines),
      'image_path': '',
      'notes': '',
      'created_at': ts(now),
    });
    await applyStock(lines, 1, invoiceId: invId, supplierId: '${sup['id']}', supplierName: '${sup['name']}');
    final before = await stockOf('${it['id']}');

    final retLines = [
      {'inventory_id': it['id'], 'iname': 'شاي', 'qty': 2, 'unit_price': 50, 'total_price': 100},
    ];
    await Db.insert('purchase_returns', {
      'id': newId('ret_'),
      'invoice_id': invId,
      'supplier_id': sup['id'],
      'return_date': ymd(now),
      'return_type': 'invoice',
      'total_amount': 100,
      'notes': '',
      'created_by': 'test',
      'created_at': ts(now),
      'items_json': jsonEncode(retLines),
    });
    await applyStock(retLines, -1, invoiceId: invId, supplierId: '${sup['id']}', supplierName: '${sup['name']}');
    expect(await stockOf('${it['id']}'), closeTo(before - 2, 0.001));

    final due = await Db.one(
        'SELECT COALESCE((SELECT SUM(total_amount-paid_amount) FROM supplier_invoices i WHERE i.supplier_id=s.id),0) - COALESCE((SELECT SUM(total_amount) FROM purchase_returns r WHERE r.supplier_id=s.id),0) due FROM suppliers s WHERE s.id=?',
        [sup['id']]);
    expect(num0(due!['due']), closeTo(100, 0.001));
  });
}
