import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/assistant.dart';
import 'package:cafe_cashier/assistant_ai.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/home.dart';
import 'package:cafe_cashier/tables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// His rule: the cafe has a fixed set of tables named "ترابيزة ١" .. "ترابيزة ٢٠".
// A table number he says always wins over creating one, a name he says is the
// customer name, and القهوجي never invents a 21st table.
void main() {
  Voice.disabled = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('cafe-assistant');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    addTearDown(() async {
      await Db.d.close();
      dir.deleteSync(recursive: true);
    });
    for (var i = 1; i <= 20; i++) {
      await Db.insert('tables_config', {
        'id': 'table$i',
        'name': 'ترابيزة ${_arabic(i)}',
        'type': 'regular',
        'status': 'active',
        'customer_name': '',
        'sort_order': '$i',
        'section': 'main',
        'capacity': 4,
        'is_active': 1,
      });
    }
    for (final it in [('قهوة', 25.0), ('شاي', 15.0), ('شيشة فواكه', 60.0), ('شواية', 120.0)]) {
      await Db.insert('items', {'id': 'it_${it.$1}', 'name': it.$1, 'price': it.$2});
    }
    Session.user = {
      'id': 'u_admin',
      'username': 'admin',
      'display_name': 'أدمن',
      'role': 'admin',
      'permissions': '{"all":true}',
    };
  });

  Future<int> tableCount() async => int0((await Db.one('SELECT COUNT(*) n FROM tables_config'))?['n']);

  test('an existing table number wins over creating a table', () async {
    final before = await tableCount();
    final c = await parseCommand('ضيف ترابيزة ٣ شاي');
    expect(c.newTable, isFalse, reason: 'table 3 exists, so this must not create one');
    expect(c.addTable, isFalse);
    expect(c.table, isNotNull);
    expect(tableNo('${c.table!['name']}'), 3);
    expect(c.kind, 'order');
    expect(c.lines.length, 1);
    expect(c.lines.first.item['name'], 'شاي');
    expect(c.lines.first.qty, 1, reason: 'the ٣ named the table, it is not a quantity');
    expect(await tableCount(), before);
  });

  test('a table number written in Arabic-Indic digits resolves', () async {
    final c = await parseCommand('اتنين قهوة على ترابيزة ٧');
    expect(c.table, isNotNull);
    expect(tableNo('${c.table!['name']}'), 7);
    expect(c.lines.firstWhere((l) => l.item['name'] == 'قهوة').qty, 2);
  });

  test('20 does not match 2', () async {
    final c = await parseCommand('افتح ترابيزة ٢٠');
    expect(c.table, isNotNull);
    expect(tableNo('${c.table!['name']}'), 20);
  });

  test('"ترابيزة جديدة" asks which table and never creates one', () async {
    final before = await tableCount();
    final c = await parseCommand('افتح ترابيزة جديدة');
    expect(c.newTable, isFalse);
    expect(c.addTable, isFalse);
    expect(c.askWhich, isTrue);
    expect(await tableCount(), before);
  });

  test('creating happens only on an explicit add', () async {
    final before = await tableCount();
    final c = await parseCommand('ضيف ترابيزة');
    expect(c.newTable, isTrue);
    expect(c.addTable, isTrue);
    final t = await createTable();
    expect(tableNo('${t['name']}'), 21, reason: 'next free number after 20, never 1');
    expect(await tableCount(), before + 1);
  });

  test('a name he gives is the customer name, not a table name', () async {
    final c = await parseCommand('خلي التربيزه فيها السنطة');
    expect(c.customer, 'السنطة');
    expect(c.newTable, isFalse);

    final c2 = await parseCommand('افتح تربيزه جديده وحط فيها ٢ قهوة واسم التربيزه المعلم');
    expect(c2.customer, 'المعلم');
    expect(c2.newTable, isFalse);
    expect(c2.lines.firstWhere((l) => l.item['name'] == 'قهوة').qty, 2);
  });

  test('the AI payload cannot create a table either', () async {
    final before = await tableCount();
    final c = await commandFromPayload({
      'intent': 'order',
      'table': null,
      'customer': 'الكابتن',
      'new_table': true,
      'lines': [
        {'item': 'شاي', 'qty': 1}
      ],
    });
    expect(c, isNotNull);
    expect(c!.newTable, isFalse);
    expect(c.askWhich, isTrue);
    expect(c.customer, 'الكابتن');
    expect(await tableCount(), before);
  });

  test('the picker lists every table with its free/busy mark', () async {
    final rows = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1");
    expect(rows.length, greaterThanOrEqualTo(21));
    final occ = {for (final r in await Db.q('SELECT table_id, COUNT(*) c FROM orders GROUP BY table_id')) '${r['table_id']}': int0(r['c'])};
    expect(occ.isEmpty, isTrue, reason: 'nothing is occupied in this fixture');
  });

  test('closing a table clears the customer name', () async {
    await Db.insert('shifts', {
      'shift_id': 'SH_T2',
      'cashier_name': 'test',
      'start_time': ts(DateTime.now()),
      'status': 'open',
      'start_cash': 0.0,
      'shift_type': 'cashier',
      'business_date': bizDate(),
      'cashier_id': 1
    }, idCol: 'shift_id');
    await Session.loadShift();
    expect(Session.shift, isNotNull);
    final item = (await Db.one("SELECT * FROM items WHERE name='قهوة'"))!;
    await Db.update('tables_config', {'customer_name': 'الكابتن'}, 'id=?', ['table4'], rowId: 'table4');
    expect(await addOrderLine('table4', item, 2), isNull);
    final err = await closeTable('table4', 'ترابيزة ٤', 'cash', await Db.q("SELECT * FROM orders WHERE table_id='table4'"), null);
    expect(err, isNull);
    final t = await Db.one('SELECT customer_name FROM tables_config WHERE id=?', ['table4']);
    expect('${t?['customer_name']}', '', reason: 'a closed table comes back free, with no customer left on it');
  });

  test('removing the last line clears the customer name too', () async {
    final item = (await Db.one("SELECT * FROM items WHERE name='شاي'"))!;
    await Db.update('tables_config', {'customer_name': 'أحمد'}, 'id=?', ['table5'], rowId: 'table5');
    expect(await addOrderLine('table5', item, 1), isNull);
    final row = await Db.one("SELECT * FROM orders WHERE table_id='table5'");
    await Db.delete('orders', 'id=?', [row!['id']], rowId: '${row['id']}');
    await clearCustomerIfEmpty('table5');
    final t = await Db.one('SELECT customer_name FROM tables_config WHERE id=?', ['table5']);
    expect('${t?['customer_name']}', '', reason: 'an empty table must not keep a customer name');
  });
}

String _arabic(int n) => '$n'.split('').map((d) => '٠١٢٣٤٥٦٧٨٩'[int.parse(d)]).join();
