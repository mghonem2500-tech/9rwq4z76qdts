import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/agent_llm.dart';
import 'package:cafe_cashier/agent_tools.dart';
import 'package:cafe_cashier/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// The model-facing layer: every tool the app can run must be declared to the model with
// the same name and the same parameters, streaming arguments must merge, and a turn must
// never run a tool that changes data without the user's yes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUpAll(() async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('cafe-llm');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
  });

  test('every tool is declared to the model, with its parameters', () {
    final decls = toolDeclarations();
    expect(decls.length, AgentTools.all.length);
    for (final t in AgentTools.all) {
      final d = decls.firstWhere((x) => x['name'] == t.name, orElse: () => <String, dynamic>{});
      expect(d['name'], t.name, reason: 'tool ${t.name} is missing from the declarations');
      expect('${d['description']}'.trim().isNotEmpty, true);
      if (t.params.isEmpty) {
        // a tool that takes nothing sends no schema at all
        expect(d.containsKey('parameters'), isFalse, reason: 'tool ${t.name} should have no parameters');
        continue;
      }
      final params = d['parameters'] as Map<String, dynamic>;
      final props = params['properties'] as Map<String, dynamic>;
      expect(props.keys.toSet(), t.params.keys.toSet(), reason: 'tool ${t.name} params drift');
      expect((params['required'] as List).toSet(), t.params.keys.toSet());
    }
  });

  test('the declaration types match the app types', () {
    final decls = {for (final d in toolDeclarations()) d['name']: d};
    Map<String, dynamic> props(String name) =>
        (decls[name]!['parameters'] as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
    expect((props('add_items')['lines'] as Map)['type'], 'ARRAY');
    expect(((props('add_items')['lines'] as Map)['items'] as Map)['type'], 'OBJECT');
    expect((props('add_expense')['amount'] as Map)['type'], 'NUMBER');
    expect((props('open_table')['table'] as Map)['type'], 'STRING');
  });

  test('streaming function arguments merge instead of overwriting', () {
    final first = <String, dynamic>{'table': 'table3'};
    final second = <String, dynamic>{'lines': [{'item': 'قهوة', 'qty': 2}]};
    final merged = mergeArgs(first, second);
    expect(merged['table'], 'table3');
    expect((merged['lines'] as List).length, 1);

    // a later chunk that only fills a field must not wipe the earlier ones
    final a = <String, dynamic>{'customer': 'أحمد', 'table': 'table1'};
    final b = <String, dynamic>{'customer': ''};
    expect(mergeArgs(a, b)['customer'], 'أحمد');

    // a longer list wins, a shorter one is a partial echo and is ignored
    final l1 = <String, dynamic>{'lines': [{'item': 'شاي', 'qty': 1}, {'item': 'قهوة', 'qty': 1}]};
    final l2 = <String, dynamic>{'lines': [{'item': 'شاي', 'qty': 1}]};
    expect((mergeArgs(l1, l2)['lines'] as List).length, 2);
  });

  test('a tool that changes data is never run without the user', () async {
    final chat = AgentChat();
    expect(chat.pending, null);
    expect(chat.steps, isEmpty);
    // the model's own sentence is not a permission slip: without a proposal there is
    // nothing to confirm and the turn does nothing.
    final none = await chat.confirm();
    expect(none, null);
    // every tool that moves money or closes something waits for the user; the rest
    // (reading, opening a table, naming its customer) run straight away.
    const mustAsk = {
      'add_items',
      'remove_item',
      'close_table',
      'open_shift',
      'close_shift',
      'add_expense',
      'pay_salary',
      'edit_price',
      'add_customer',
      'treasury_add',
      'pay_supplier',
      'new_purchase_invoice',
      'add_product',
      'mark_prepared',
      'set_stock',
      'set_permission',
      'set_shop_name',
      'set_tax',
      'set_receipt_footer',
      'start_rental',
      'adjust_stock',
      'staff_consumption',
      'sales_return',
    };
    for (final t in AgentTools.all) {
      expect(t.needsConfirm, mustAsk.contains(t.name), reason: 'needsConfirm wrong for ${t.name}');
    }
    for (final n in mustAsk) {
      expect(AgentTools.byName(n), isNotNull, reason: '$n is gone');
    }
  });

  test('the prompt keeps the assistant inside the cashier', () {
    final p = agentSystemPrompt('محمد', const ['view_pos']);
    expect(p.contains('كافيه فلوتر'), true);
    expect(p.contains('محمد'), true);
    expect(p.contains('ممنوع تخترع'), true);
    expect(p.contains('view_pos'), true);
  });
}
