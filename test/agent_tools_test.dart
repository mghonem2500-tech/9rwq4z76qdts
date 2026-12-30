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
}
