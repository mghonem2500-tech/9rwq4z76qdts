import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/agent_tools.dart';
import 'package:cafe_cashier/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// The tool layer is the agent's hands: every tool must check the same permission the
// screen checks, must never invent a table/item/employee, and must say why it refused.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  Future<void> fixture({required String role}) async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('cafe-tools');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    for (var i = 1; i <= 20; i++) {
      await Db.insert('tables_config', {
        'id': 'table$i',
        'name': 'ترابيزة $i',
        'type': 'regular',
        'status': 'active',
        'customer_name': '',
        'sort_order': '$i',
        'section': 'main',
        'capacity': 4,
        'is_active': 1,
      });
    }
    for (final it in [('قهوة', 25.0), ('شاي', 15.0)]) {
      await Db.insert('items', {'id': 'it_${it.$1}', 'name': it.$1, 'price': it.$2});
    }
    await Db.insert('salary_employees', {'id': 'e1', 'employee_name': 'أحمد', 'daily_salary': 200.0});
    await Db.insert('shifts', {
      'shift_id': 'SH_T',
      'cashier_name': 'test',
      'start_time': ts(DateTime.now()),
      'status': 'open',
      'start_cash': 100.0,
      'shift_type': 'cashier',
      'business_date': bizDate(),
      'cashier_id': 'u1',
    }, idCol: 'shift_id');
    await Session.loadShift();
    Session.user = {
      'id': 'u1',
      'username': 'u1',
      'display_name': 'مستخدم',
      'role': role,
      'permissions': role == 'admin' ? '{"all":true}' : '{"view_pos":true,"view_inventory":true}',
    };
    await Db.d.rawDelete('DELETE FROM sync_queue');
  }

  tearDown(() async {
    try {
      await Db.d.close();
    } catch (_) {}
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a cashier cannot pay a salary through the agent', () async {
    await fixture(role: 'cashier');
    final step = await AgentTools.call('pay_salary', {'employee': 'أحمد'});
    expect(step.allowed, isFalse);
    expect(step.result.ok, isFalse);
    expect(step.result.say, contains('صلاحية'));
    expect((await Db.q('SELECT * FROM salaries')), isEmpty,
        reason: 'a refused tool must not touch the data');
  });

  test('an admin pays a salary and the row is written', () async {
    await fixture(role: 'admin');
    final step = await AgentTools.call('pay_salary', {'employee': 'أحمد'});
    expect(step.allowed, isTrue);
    expect(step.result.ok, isTrue);
    final rows = await Db.q('SELECT * FROM salaries');
    expect(rows.length, 1);
    expect(num0(rows.first['paid_amount']), 200);
    expect(step.permission, 'add_salaries');
  });

  test('tools never invent a table, item or employee', () async {
    await fixture(role: 'admin');
    final t = await AgentTools.call('open_table', {'table': '99'});
    expect(t.result.ok, isFalse);
    expect(t.result.say, contains('مفيش طاولة'));

    final i = await AgentTools.call('add_items', {
      'table': '3',
      'lines': [
        {'item': 'برجر', 'qty': 1}
      ]
    });
    expect(i.result.ok, isFalse, reason: 'nothing in the order exists in the menu');
    expect((await Db.q("SELECT * FROM orders WHERE table_id='table3'")), isEmpty);

    final e = await AgentTools.call('pay_salary', {'employee': 'محمود'});
    expect(e.result.ok, isFalse);
    expect(e.result.say, contains('مفيش موظف'));
  });

  test('adding items resolves the real menu and the table by number', () async {
    await fixture(role: 'admin');
    final step = await AgentTools.call('add_items', {
      'table': '3',
      'lines': [
        {'item': 'قهوة', 'qty': 2},
        {'item': 'شاي', 'qty': 1}
      ]
    });
    expect(step.result.ok, isTrue);
    final rows = await Db.q("SELECT item_name, quantity FROM orders WHERE table_id='table3'");
    expect(rows.length, 2);
    expect(rows.firstWhere((r) => r['item_name'] == 'قهوة')['quantity'], 2);
  });

  test('closing an empty table is refused with a reason', () async {
    await fixture(role: 'admin');
    final step = await AgentTools.call('close_table', {'table': '5', 'method': 'cash'});
    expect(step.result.ok, isFalse);
    expect(step.result.say, contains('مفيهاش حاجة'));
  });

  test('the reports answer with the day numbers', () async {
    await fixture(role: 'admin');
    final s = await AgentTools.call('sales_today', {});
    expect(s.result.ok, isTrue);
    expect(s.result.say, contains('مبيعات النهاردة'));
    final low = await AgentTools.call('low_stock', {});
    expect(low.result.ok, isTrue);
  });

  test('every tool declares a permission the app already uses', () async {
    await fixture(role: 'admin');
    const known = {
      'view_pos', 'view_sales', 'view_reports', 'view_shift_reports', 'view_products',
      'view_inventory', 'view_suppliers', 'view_expenses', 'add_expenses', 'view_salaries',
      'add_salaries', 'manage_users', 'edit_purchases', 'view_treasury'
    };
    for (final t in AgentTools.all) {
      expect(t.permissions, isNotEmpty, reason: '${t.name} has no permission');
      for (final p in t.permissions) {
        expect(known, contains(p), reason: '${t.name} uses an unknown permission $p');
      }
    }
  });

  test('the supplier, treasury, stock and people tools read real rows', () async {
    await fixture(role: 'admin');
    await Db.insert('suppliers', {'id': 'sup1', 'name': 'الخير', 'phone': '0100', 'created_at': ts(DateTime.now())});
    await Db.insert('supplier_invoices', {
      'id': 'inv1',
      'supplier_id': 'sup1',
      'invoice_date': bizDate(),
      'total_amount': 1000.0,
      'paid_amount': 400.0,
      'created_at': ts(DateTime.now()),
    });
    await Db.insert('customers', {'id': 'cus1', 'customer_name': 'الكابتن', 'phone': '', 'created_at': ts(DateTime.now())});
    await Db.insert('inventory', {'id': 'raw1', 'name': 'بن', 'stock': 4.0, 'unit': 'كجم', 'min_stock': 2.0});
    await Db.insert('users', {
      'id': 'u9',
      'username': 'mohamed',
      'display_name': 'محمد',
      'password': 'x',
      'role': 'admin',
      'permissions': '{"all":true}',
      'created_at': ts(DateTime.now()),
    });

    final bal = await AgentTools.call('supplier_balance', {'supplier': 'الخير'});
    expect(bal.result.ok, isTrue, reason: bal.result.say);
    expect(bal.result.say, contains('600'));

    final unpaid = await AgentTools.call('unpaid_invoices', {});
    expect(unpaid.result.ok, isTrue, reason: unpaid.result.say);

    final cust = await AgentTools.call('list_customers', {});
    expect(cust.result.ok, isTrue, reason: cust.result.say);
    expect(cust.result.say, contains('الكابتن'));

    final sup = await AgentTools.call('list_suppliers', {});
    expect(sup.result.ok, isTrue, reason: sup.result.say);

    final stock = await AgentTools.call('stock_of', {'item': 'بن'});
    expect(stock.result.ok, isTrue, reason: stock.result.say);
    expect(stock.result.say, contains('4'));

    final products = await AgentTools.call('list_products', {});
    expect(products.result.ok, isTrue, reason: products.result.say);

    final users = await AgentTools.call('list_users', {});
    expect(users.result.ok, isTrue, reason: users.result.say);

    final rentals = await AgentTools.call('open_rentals', {});
    expect(rentals.result.ok, isTrue, reason: rentals.result.say);

    final exp = await AgentTools.call('expenses_list', {});
    expect(exp.result.ok, isTrue, reason: exp.result.say);

    final tr = await AgentTools.call('treasury_today', {});
    expect(tr.result.ok, isTrue, reason: tr.result.say);
  });

  test('a price change is the manager\'s call and lands in the menu', () async {
    await fixture(role: 'cashier');
    final no = await AgentTools.call('edit_price', {'item': 'قهوة', 'price': 30});
    expect(no.result.ok, isFalse);
    expect(no.result.say, contains('المدير'));

    await fixture(role: 'admin');
    final yes = await AgentTools.call('edit_price', {'item': 'قهوة', 'price': 30});
    expect(yes.result.ok, isTrue, reason: yes.result.say);
    final row = await Db.one("SELECT price FROM items WHERE name='قهوة'");
    expect(num0(row?['price']), 30);
  });

  test('treasury and customer writes go through the real tables', () async {
    await fixture(role: 'admin');
    final tr = await AgentTools.call('treasury_add', {'description': 'كهربا', 'amount': 250});
    expect(tr.result.ok, isTrue, reason: tr.result.say);
    final admin = await Db.q('SELECT * FROM admin_expenses');
    expect(admin.length, 1);
    expect(num0(admin.first['amount']), 250);

    final c = await AgentTools.call('add_customer', {'name': 'الكابتن'});
    expect(c.result.ok, isTrue, reason: c.result.say);
    final again = await AgentTools.call('add_customer', {'name': 'الكابتن'});
    expect(again.result.ok, isFalse, reason: 'the same customer must not be added twice');
    expect((await Db.q('SELECT * FROM customers')).length, 1);
  });

  test('paying a supplier settles the oldest invoice and hits the treasury', () async {
    await fixture(role: 'admin');
    await Db.insert('suppliers', {'id': 'sup1', 'name': 'الخير', 'phone': '', 'created_at': ts(DateTime.now())});
    await Db.insert('supplier_invoices', {
      'id': 'inv1',
      'supplier_id': 'sup1',
      'invoice_date': '2026-01-01',
      'total_amount': 500.0,
      'paid_amount': 100.0,
      'created_at': ts(DateTime.now()),
    });
    final step = await AgentTools.call('pay_supplier', {'supplier': 'الخير', 'amount': 200});
    expect(step.result.ok, isTrue, reason: step.result.say);
    final inv = await Db.one("SELECT * FROM supplier_invoices WHERE id='inv1'");
    expect(num0(inv?['paid_amount']), 300);
    final pays = await Db.q('SELECT * FROM supplier_payments');
    expect(pays.length, 1);
    expect(num0(pays.first['amount']), 200);
    final admin = await Db.q("SELECT * FROM admin_expenses WHERE source_type='supplier_payment'");
    expect(admin.length, 1);
    expect(num0(admin.first['amount']), 200);
  });

  test('a new invoice, a new product and the audit row', () async {
    await fixture(role: 'admin');
    await Db.insert('suppliers', {'id': 'sup1', 'name': 'الخير', 'phone': '', 'created_at': ts(DateTime.now())});
    final inv = await AgentTools.call('new_purchase_invoice', {'supplier': 'الخير', 'total': 800, 'paid': 300});
    expect(inv.result.ok, isTrue, reason: inv.result.say);
    final row = await Db.one('SELECT * FROM supplier_invoices');
    expect(num0(row?['total_amount']), 800);
    expect(num0(row?['paid_amount']), 300);

    final prod = await AgentTools.call('add_product', {'name': 'شيشة فواكه', 'price': 90});
    expect(prod.result.ok, isTrue, reason: prod.result.say);
    final again = await AgentTools.call('add_product', {'name': 'شيشة فواكه', 'price': 95});
    expect(again.result.ok, isFalse, reason: 'the same product must not be added twice');

    final acts = await Db.q('SELECT * FROM assistant_actions ORDER BY id');
    expect(acts.length >= 3, isTrue, reason: 'every tool call leaves an audit row');
    expect('${acts.first['tool']}', isNotEmpty);
  });

  test('a rental starts once and refuses a second one', () async {
    await fixture(role: 'admin');
    final one = await AgentTools.call('start_rental', {'table': '4', 'type': 'ساعة'});
    expect(one.result.ok, isTrue, reason: one.result.say);
    final rows = await Db.q("SELECT * FROM rental_tables WHERE status='active'");
    expect(rows.length, 1);
    expect(num0(rows.first['price']), 30);
    final two = await AgentTools.call('start_rental', {'table': '4', 'type': 'ساعة'});
    expect(two.result.ok, isFalse, reason: 'the same table cannot hold two open rentals');
    expect((await Db.q("SELECT * FROM rental_tables WHERE status='active'")).length, 1);
  });

  test('adjusting stock moves the number and writes the log', () async {
    await fixture(role: 'admin');
    await Db.insert('inventory', {'id': 'raw1', 'name': 'بن', 'stock': 10.0, 'unit': 'كجم', 'min_stock': 2.0});
    final up = await AgentTools.call('adjust_stock', {'item': 'بن', 'delta': 5});
    expect(up.result.ok, isTrue, reason: up.result.say);
    expect(num0((await Db.one("SELECT stock FROM inventory WHERE name='بن'"))?['stock']), 15);
    final down = await AgentTools.call('adjust_stock', {'item': 'بن', 'delta': -20});
    expect(down.result.ok, isFalse, reason: 'stock may not go negative');
    expect(num0((await Db.one("SELECT stock FROM inventory WHERE name='بن'"))?['stock']), 15);
    expect((await Db.q('SELECT * FROM inventory_logs')).length, 1);
  });

  test('the safe settings are written and nothing else is touched', () async {
    await fixture(role: 'admin');
    final n = await AgentTools.call('set_shop_name', {'name': 'كافيه فلوتر'});
    expect(n.result.ok, isTrue, reason: n.result.say);
    final tax = await AgentTools.call('set_tax', {'rate': 14});
    expect(tax.result.ok, isTrue, reason: tax.result.say);
    final foot = await AgentTools.call('set_receipt_footer', {'text': 'شكراً لزيارتكم'});
    expect(foot.result.ok, isTrue, reason: foot.result.say);
    expect(await Db.one("SELECT value FROM settings WHERE `key`='cafe_name'"), isNotNull);
    expect('${(await Db.one("SELECT value FROM settings WHERE `key`='tax_rate'"))?['value']}', '14');
    expect('${(await Db.one("SELECT value FROM settings WHERE `key`='tax_enabled'"))?['value']}', '1');
    expect('${(await Db.one("SELECT value FROM settings WHERE `key`='footer_text'"))?['value']}', 'شكراً لزيارتكم');
    // the three the agent must never reach
    expect(await Db.one("SELECT value FROM settings WHERE `key`='ai_enabled'"), isNull);
    final keys = [for (final r in await Db.q('SELECT `key` FROM settings')) '${r['key']}'];
    expect(keys.contains('offline'), isFalse);
  });

  test('the day reads answer without inventing rows', () async {
    await fixture(role: 'admin');
    final acts = await AgentTools.call('activity_today', {});
    expect(acts.result.ok, isTrue, reason: acts.result.say);
    final split = await AgentTools.call('payment_split', {});
    expect(split.result.ok || split.result.say.contains('مفيش'), isTrue, reason: split.result.say);
    final days = await AgentTools.call('sales_by_day', {});
    expect(days.result.ok || days.result.say.contains('مفيش'), isTrue, reason: days.result.say);
    final shift = await AgentTools.call('shift_summary', {});
    expect(shift.result.ok, isTrue, reason: shift.result.say);
    final po = await AgentTools.call('purchase_orders_open', {});
    expect(po.result.ok, isTrue, reason: po.result.say);
  });

  test('a staff consumption is recorded and the daily limit holds', () async {
    await fixture(role: 'admin');
    await Db.insert('employee_consumption_limits', {
      'item_name': 'قهوة',
      'limit_value': 2,
      'updated_at': ts(DateTime.now()),
      'updated_by': 'test',
    });
    final one = await AgentTools.call('staff_consumption', {'employee': 'أحمد', 'item': 'قهوة', 'qty': 2});
    expect(one.result.ok, isTrue, reason: one.result.say);
    final over = await AgentTools.call('staff_consumption', {'employee': 'أحمد', 'item': 'قهوة', 'qty': 1});
    expect(over.result.ok, isFalse, reason: 'the daily limit must refuse the third cup');
    expect((await Db.q('SELECT * FROM employee_consumption')).length, 1);
    final ghost = await AgentTools.call('staff_consumption', {'employee': 'محمود', 'item': 'قهوة', 'qty': 1});
    expect(ghost.result.ok, isFalse, reason: 'an unknown employee must be refused');
  });

  test('a sales return takes the row back and refuses an ambiguous item', () async {
    await fixture(role: 'admin');
    await Db.insert('sales', {
      'id': 's1', 'table_id': 'table3', 'item_name': 'قهوة', 'price': 25.0, 'quantity': 3,
      'order_time': ts(DateTime.now()), 'close_time': ts(DateTime.now()), 'shift_id': 'SH_T',
      'cashier_name': 'test', 'customer_name': '', 'business_date': bizDate(), 'payment_method': 'cash',
    });
    final ok = await AgentTools.call('sales_return', {'item': 'قهوة', 'qty': 1, 'table': '3'});
    expect(ok.result.ok, isTrue, reason: ok.result.say);
    expect(int0((await Db.one("SELECT quantity FROM sales WHERE id='s1'"))?['quantity']), 2);
    expect((await Db.q('SELECT * FROM sales_returns')).length, 1);
    final tooMany = await AgentTools.call('sales_return', {'item': 'قهوة', 'qty': 5, 'table': '3'});
    expect(tooMany.result.ok, isFalse);
  });
}
