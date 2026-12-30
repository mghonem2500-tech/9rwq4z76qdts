import 'dart:convert';

import 'package:flutter/material.dart';

import 'assistant.dart' show norm, tableNo;
import 'core.dart';
import 'home.dart' show Prefs, lowStock, addOrderLine;
import 'main.dart' show can, permLabels, permsOf, Sync;
import 'pages.dart' show ShiftsPage, adminExpenseForPayment;
import 'pages3.dart' show putSetting;
import 'tables.dart' show clearCustomerIfEmpty, closeTable, rentalLabel;
import 'updater.dart' show Updater;

/// One thing القهوجي can do. Every tool runs the same code the screen runs, checks the
/// same permission the screen checks, and never invents a row: when the table, item,
/// employee or customer is not there it returns a sentence the assistant can relay.
class AgentTool {
  final String name;
  final String label; // what the inspector shows
  final List<String> permissions; // any one of these is enough (same keys as can())
  final bool needsConfirm;
  final String description; // for the model
  final Map<String, String> params; // name -> "table" | "text" | "number" | "items"
  final Future<AgentResult> Function(Map<String, dynamic> args) run;

  const AgentTool({
    required this.name,
    required this.label,
    required this.permissions,
    required this.description,
    required this.run,
    this.needsConfirm = false,
    this.params = const {},
  });
}

class AgentResult {
  final bool ok;
  final String say;
  final Map<String, Object?> data;
  const AgentResult(this.ok, this.say, [this.data = const {}]);
  static AgentResult fail(String s) => AgentResult(false, s);
}

/// One executed step of a turn, for the inspector screen.
class AgentStep {
  final String tool;
  final String label;
  final Map<String, dynamic> args;
  final AgentResult result;
  final int ms;
  final String permission;
  final bool allowed;
  const AgentStep(this.tool, this.label, this.args, this.result, this.ms, this.permission, this.allowed);
}

/// A whole turn: what he said, what was understood, and every step that ran.
class AgentTurn {
  final String said;
  final String understood;
  final List<AgentStep> steps = [];
  AgentTurn(this.said, this.understood);
}

class AgentTools {
  static Future<Map<String, Object?>?> _table(Object? arg) async {
    final s = '${arg ?? ''}'.trim();
    if (s.isEmpty) return null;
    final all = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1");
    for (final t in all) {
      if ('${t['id']}' == s) return t;
    }
    final n = int.tryParse(s);
    if (n != null) {
      for (final t in all) {
        if (tableNo('${t['name']}') == n) return t;
      }
    }
    for (final t in all) {
      if (norm('${t['name']}') == norm(s)) return t;
    }
    return null;
  }

  static Future<Map<String, Object?>?> _item(Object? arg) async {
    final s = norm('${arg ?? ''}');
    if (s.isEmpty) return null;
    final all = await Db.q('SELECT * FROM items');
    for (final i in all) {
      if (norm('${i['name']}') == s) return i;
    }
    for (final i in all) {
      if (norm('${i['name']}').contains(s)) return i;
    }
    return null;
  }

  static Future<Map<String, Object?>?> _supplier(Object? arg) async {
    final s = norm('${arg ?? ''}');
    if (s.isEmpty) return null;
    final all = await Db.q('SELECT * FROM suppliers');
    for (final x in all) {
      if (norm('${x['name']}') == s) return x;
    }
    for (final x in all) {
      if (norm('${x['name']}').contains(s) || s.contains(norm('${x['name']}'))) return x;
    }
    return null;
  }

  static Future<Map<String, Object?>?> _raw(Object? arg) async {
    final s = norm('${arg ?? ''}');
    if (s.isEmpty) return null;
    final all = await Db.q('SELECT * FROM inventory');
    for (final x in all) {
      if (norm('${x['name']}') == s) return x;
    }
    for (final x in all) {
      if (norm('${x['name']}').contains(s)) return x;
    }
    return null;
  }

  static Future<List<Map<String, Object?>>> _ordersOf(String tableId) =>
      Db.q('SELECT * FROM orders WHERE table_id=? ORDER BY id', [tableId]);

  static Future<String?> _needShift() async {
    if (Session.shift != null) return null;
    await Session.loadShift();
    return Session.shift == null ? 'افتح وردية الأول يا معلمي.' : null;
  }

  // ---------------------------------------------------------------- the tools
  static final List<AgentTool> all = [
    AgentTool(
      name: 'list_tables',
      label: 'عرض الطاولات',
      permissions: const ['view_pos'],
      description: 'كل الطاولات وحالتها: فاضية أو مشغولة، والعميل والإجمالي لو مشغولة.',
      run: (_) async {
        final tables = await Db.q(
            "SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1 ORDER BY CAST(sort_order AS INTEGER), name");
        final o = await Db.q('SELECT table_id, SUM(price*quantity) t, COUNT(*) c FROM orders GROUP BY table_id');
        final rent = {for (final r in await Db.q("SELECT table_id FROM rental_tables WHERE status='active'")) '${r['table_id']}'};
        final tot = {for (final r in o) '${r['table_id']}': num0(r['t'])};
        final cnt = {for (final r in o) '${r['table_id']}': int0(r['c'])};
        final busy = <Map<String, Object?>>[];
        final free = <String>[];
        for (final t in tables) {
          final id = '${t['id']}';
          final isBusy = (cnt[id] ?? 0) > 0 || rent.contains(id);
          if (isBusy) {
            busy.add({'name': '${t['name']}', 'customer': '${t['customer_name'] ?? ''}', 'total': tot[id] ?? 0});
          } else {
            free.add('${t['name']}');
          }
        }
        final lines = [
          if (busy.isNotEmpty)
            'مشغولة: ${busy.map((b) => '${b['name']}${'${b['customer']}'.isEmpty ? '' : ' (${b['customer']})'} ${money(num0(b['total']))}').join('، ')}',
          if (free.isNotEmpty) 'فاضية: ${free.join('، ')}',
        ];
        return AgentResult(true, lines.isEmpty ? 'مفيش طاولات معرّفة.' : lines.join('\n'),
            {'busy': busy.length, 'free': free.length});
      },
    ),
    AgentTool(
      name: 'open_table',
      label: 'فتح طاولة',
      permissions: const ['view_pos'],
      description: 'يفتح شاشة الطاولة اللي المستخدم عايزها. محتاج رقم أو اسم الطاولة.',
      params: const {'table': 'table'},
      run: (a) async {
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم أو الاسم ده يا معلمي.');
        return AgentResult(true, 'فتحت ${t['name']}.', {'table': '${t['name']}', 'id': '${t['id']}'});
      },
    ),
    AgentTool(
      name: 'set_customer',
      label: 'اسم العميل على الطاولة',
      permissions: const ['view_pos'],
      description: 'يحط اسم العميل على طاولة موجودة.',
      params: const {'table': 'table', 'name': 'text'},
      run: (a) async {
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم ده يا معلمي.');
        final name = '${a['name'] ?? ''}'.trim();
        if (name.isEmpty) return AgentResult.fail('محتاج اسم العميل.');
        await Db.update('tables_config', {'customer_name': name}, 'id=?', [t['id']], rowId: '${t['id']}');
        await Db.update('orders', {'customer_name': name}, 'table_id=?', [t['id']]);
        return AgentResult(true, 'تمام، ${t['name']} بقت باسم $name.', {'table': '${t['name']}', 'customer': name});
      },
    ),
    AgentTool(
      name: 'add_items',
      label: 'إضافة أصناف',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يضيف أصناف بكميات على طاولة. lines = [{item, qty}].',
      params: const {'table': 'table', 'lines': 'items'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم ده يا معلمي.');
        final raw = (a['lines'] as List? ?? const []);
        if (raw.isEmpty) return AgentResult.fail('محتاج الأصناف والكميات.');
        final added = <String>[];
        final missing = <String>[];
        for (final l in raw) {
          final m = l is Map ? l : <String, dynamic>{};
          final it = await _item(m['item']);
          if (it == null) {
            missing.add('${m['item']}');
            continue;
          }
          final qty = int.tryParse('${m['qty'] ?? 1}') ?? 1;
          final err = await addOrderLine('${t['id']}', it, qty);
          if (err != null) return AgentResult.fail(err);
          added.add('$qty ${it['name']}');
        }
        if (added.isEmpty) return AgentResult.fail('مفيش أي صنف منهم في المنيو: ${missing.join('، ')}.');
        final extra = missing.isEmpty ? '' : ' (مش لاقي: ${missing.join('، ')})';
        return AgentResult(true, 'اتضاف على ${t['name']}: ${added.join('، ')}$extra.',
            {'table': '${t['name']}', 'added': added, 'missing': missing});
      },
    ),
    AgentTool(
      name: 'remove_item',
      label: 'شيل صنف',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يشيل صنف أو يقلل كميته من طاولة.',
      params: const {'table': 'table', 'item': 'text', 'qty': 'number'},
      run: (a) async {
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم ده يا معلمي.');
        final it = await _item(a['item']);
        if (it == null) return AgentResult.fail('الصنف ده مش في المنيو يا معلمي.');
        final row = await Db.one('SELECT * FROM orders WHERE table_id=? AND item_name=?', [t['id'], it['name']]);
        if (row == null) return AgentResult.fail('${it['name']} مش على ${t['name']} أصلاً.');
        final qty = int.tryParse('${a['qty'] ?? 1}') ?? 1;
        final left = int0(row['quantity']) - qty;
        if (left <= 0) {
          await Db.delete('orders', 'id=?', [row['id']], rowId: '${row['id']}');
        } else {
          await Db.update('orders', {'quantity': left}, 'id=?', [row['id']], rowId: '${row['id']}');
        }
        await clearCustomerIfEmpty('${t['id']}');
        return AgentResult(true, 'شلت $qty ${it['name']} من ${t['name']}.', {'table': '${t['name']}'});
      },
    ),
    AgentTool(
      name: 'close_table',
      label: 'قفل الطاولة وحسابها',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يقفل الطاولة ويحصّل حسابها. method: cash | card | transfer.',
      params: const {'table': 'table', 'method': 'text'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم ده يا معلمي.');
        final orders = await _ordersOf('${t['id']}');
        final rental = await Db.one("SELECT * FROM rental_tables WHERE table_id=? AND status='active' ORDER BY start_time DESC LIMIT 1", [t['id']]);
        if (orders.isEmpty && rental == null) return AgentResult.fail('${t['name']} مفيهاش حاجة تتقفل.');
        final method = ['cash', 'card', 'transfer'].contains('${a['method']}') ? '${a['method']}' : 'cash';
        final err = await closeTable('${t['id']}', '${t['name']}', method, orders, rental);
        if (err != null) return AgentResult.fail(err);
        final total = orders.fold<double>(0, (s, o) => s + num0(o['price']) * int0(o['quantity']));
        return AgentResult(true, 'اتقفلت ${t['name']} وحسابها ${money(total)} ${{'cash': 'كاش', 'card': 'فيزا', 'transfer': 'تحويل'}[method]}.',
            {'table': '${t['name']}', 'total': total, 'method': method});
      },
    ),
    AgentTool(
      name: 'open_shift',
      label: 'فتح وردية',
      permissions: const ['view_shift_reports'],
      needsConfirm: true,
      description: 'يفتح وردية برصيد بداية الدرج.',
      params: const {'start_cash': 'number'},
      run: (a) async {
        final amt = num0(a['start_cash']);
        if (amt <= 0) return AgentResult.fail('محتاج مبلغ بداية الدرج.');
        if (await Session.loadShift() != null) return AgentResult.fail('فيه وردية مفتوحة بالفعل باسم ${Session.shift!['cashier_name']}.');
        final now = DateTime.now();
        final fields = <String, Object?>{
          'shift_id': 'SH_${newId()}',
          'cashier_name': Session.name,
          'start_time': ts(now),
          'status': 'open',
          'start_cash': amt,
          'shift_type': 'cashier',
          'business_date': bizDate(now),
          'cashier_id': Session.user['id'],
        };
        final err = Prefs.offline.value
            ? await ShiftsPage.openShiftLocal(fields)
            : await Sync.changeShift(fields, opening: true);
        if (err != null) return AgentResult.fail(err);
        return AgentResult(true, 'اتفتحت الوردية ببداية درج ${money(amt)}.', {'start_cash': amt});
      },
    ),
    AgentTool(
      name: 'close_shift',
      label: 'قفل الوردية',
      permissions: const ['view_shift_reports'],
      needsConfirm: true,
      description: 'يقفل الوردية الحالية. end_cash اختياري.',
      params: const {'end_cash': 'number'},
      run: (a) async {
        await Session.loadShift();
        final s = Session.shift;
        if (s == null) return AgentResult.fail('مفيش وردية مفتوحة.');
        final openOrders = await Db.one('SELECT COUNT(*) n FROM orders');
        if (int0(openOrders?['n']) > 0) return AgentResult.fail('فيه طاولات مفتوحة. اقفلها الأول.');
        final expected = await ShiftsPage.expectedCash('${s['shift_id']}', '${s['business_date']}');
        final fields = <String, Object?>{
          'shift_id': s['shift_id'],
          'status': 'closed',
          'end_time': ts(DateTime.now()),
          'end_cash_expected': num0(a['end_cash']) > 0 ? num0(a['end_cash']) : expected,
        };
        final err = Prefs.offline.value
            ? await ShiftsPage.closeShiftLocal(fields)
            : await Sync.changeShift(fields, opening: false);
        if (err != null) return AgentResult.fail(err);
        return AgentResult(true, 'اتقفلت الوردية. الكاش المتوقع ${money(num0(fields['end_cash_expected']))}.',
            {'expected': fields['end_cash_expected']});
      },
    ),
    AgentTool(
      name: 'add_expense',
      label: 'تسجيل مصروف',
      permissions: const ['add_expenses'],
      needsConfirm: true,
      description: 'يسجل مصروف باسمه ومبلغه.',
      params: const {'description': 'text', 'amount': 'number'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final desc = '${a['description'] ?? ''}'.trim();
        final amount = num0(a['amount']);
        if (desc.isEmpty || amount <= 0) return AgentResult.fail('محتاج وصف المصروف والمبلغ.');
        final now = DateTime.now();
        await Db.insert('expenses', {
          'id': newId('exp_'),
          'shift_id': Session.shiftId,
          'description': desc,
          'amount': amount,
          'time': ts(now),
          'business_date': bizDate(now),
          'cashier': Session.name,
          'month': two(now.month),
          'year': '${now.year}',
        });
        return AgentResult(true, 'اتسجل مصروف ${money(amount)} على $desc.', {'amount': amount});
      },
    ),
    AgentTool(
      name: 'pay_salary',
      label: 'صرف راتب',
      permissions: const ['add_salaries'],
      needsConfirm: true,
      description: 'يصرف راتب موظف بالاسم.',
      params: const {'employee': 'text'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final n = norm('${a['employee'] ?? ''}');
        if (n.isEmpty) return AgentResult.fail('محتاج اسم الموظف.');
        final emps = await Db.q('SELECT * FROM salary_employees');
        final hits = emps
            .where((e) => norm('${e['employee_name']}').contains(n) || n.contains(norm('${e['employee_name']}')))
            .toList();
        if (hits.isEmpty) {
          return AgentResult.fail('مفيش موظف بالاسم ده. الموظفين: ${emps.map((e) => '${e['employee_name']}').join('، ')}');
        }
        if (hits.length > 1) {
          return AgentResult.fail('في أكتر من موظف بالاسم ده: ${hits.map((e) => '${e['employee_name']}').join('، ')}. حدد مين.');
        }
        final e = hits.first;
        final amt = num0(e['daily_salary']);
        final bd = bizDate();
        final dup = await Db.one('SELECT id FROM salaries WHERE business_date=? AND employee_id=?', [bd, e['id']]);
        final now = DateTime.now();
        await Db.insert('salaries', {
          'id': newId('sal_'),
          'employee_id': e['id'],
          'employee_name': e['employee_name'],
          'amount': amt,
          'paid_amount': amt,
          'date': ymd(now),
          'paid_by': Session.name,
          'notes': '',
          'status': 'paid',
          'shift_id': Session.shiftId,
          'month': two(now.month),
          'year': '${now.year}',
          'business_date': bd,
          'time': ts(now),
        });
        return AgentResult(true,
            'اتصرف ${money(amt)} لـ ${e['employee_name']}${dup == null ? '' : ' (كان اتصرفله النهارده قبل كده)'}.',
            {'employee': '${e['employee_name']}', 'amount': amt});
      },
    ),
    AgentTool(
      name: 'sales_today',
      label: 'مبيعات النهاردة',
      permissions: const ['view_sales', 'view_reports'],
      description: 'إجمالي مبيعات النهاردة والمصروفات وعدد العمليات.',
      run: (_) async {
        final st = await Biz.stats(bizDate());
        return AgentResult(
            true,
            'مبيعات النهاردة ${money(st['total_sales']!)} في ${st['count']!.round()} عملية، والمصروفات ${money(st['expenses']!)}.',
            st);
      },
    ),
    AgentTool(
      name: 'summary',
      label: 'ملخص يوم',
      permissions: const ['view_sales', 'view_reports'],
      description: 'ملخص يوم: النهاردة أو امبارح. day: today | yesterday.',
      params: const {'day': 'text'},
      run: (a) async {
        final y = '${a['day']}' == 'yesterday';
        final d = y ? bizDate(DateTime.now().subtract(const Duration(days: 1))) : bizDate();
        final st = await Biz.stats(d);
        return AgentResult(
            true,
            'ملخص $d: مبيعات ${money(st['total_sales']!)}، مصروفات ${money(st['expenses']!)}, صافي ${money(st['total_sales']! - st['expenses']!)}، ${st['count']!.round()} عملية.',
            st);
      },
    ),
    AgentTool(
      name: 'top_items',
      label: 'الأكثر مبيعاً',
      permissions: const ['view_sales', 'view_reports'],
      description: 'أكتر الأصناف مبيعاً النهاردة.',
      run: (_) async {
        final r = await Db.q(
            'SELECT item_name, SUM(quantity) q FROM sales WHERE business_date=? GROUP BY item_name ORDER BY q DESC LIMIT 5',
            [bizDate()]);
        if (r.isEmpty) return AgentResult(true, 'مفيش مبيعات النهاردة لسه.');
        return AgentResult(true, 'الأكتر مبيعاً: ${r.map((e) => '${e['item_name']} (${int0(e['q'])})').join('، ')}.',
            {'items': r.length});
      },
    ),
    AgentTool(
      name: 'drawer_cash',
      label: 'كاش الدرج',
      permissions: const ['view_shift_reports', 'view_pos'],
      description: 'الكاش المتوقع في الدرج دلوقتي.',
      run: (_) async {
        if (Session.shift == null) {
          await Session.loadShift();
          if (Session.shift == null) return AgentResult.fail('مفيش وردية مفتوحة.');
        }
        final st = await Biz.stats(bizDate());
        return AgentResult(true, 'كاش الدرج المتوقع ${money(st['expected']!)}.', {'expected': st['expected']});
      },
    ),
    AgentTool(
      name: 'expenses_today',
      label: 'مصاريف النهاردة',
      permissions: const ['view_expenses', 'view_reports'],
      description: 'إجمالي مصاريف النهاردة.',
      run: (_) async {
        final st = await Biz.stats(bizDate());
        return AgentResult(true, 'مصاريف النهاردة ${money(st['expenses']!)}.', {'expenses': st['expenses']});
      },
    ),
    AgentTool(
      name: 'low_stock',
      label: 'النواقص',
      permissions: const ['view_inventory'],
      description: 'الخامات اللي وصلت للحد الأدنى أو خلصت.',
      run: (_) async {
        final low = await lowStock();
        if (low.isEmpty) return AgentResult(true, 'مفيش نواقص في المخزون.');
        return AgentResult(true, 'النواقص: ${low.take(8).map((e) => '${e['name']} (${num0(e['stock'])})').join('، ')}.',
            {'count': low.length});
      },
    ),
    AgentTool(
      name: 'open_tables',
      label: 'الطاولات المفتوحة',
      permissions: const ['view_pos'],
      description: 'الطاولات اللي عليها طلبات وإجمالي كل واحدة.',
      run: (_) async {
        final r = await Db.q(
            'SELECT (SELECT name FROM tables_config x WHERE x.id=o.table_id) name, SUM(price*quantity) t FROM orders o GROUP BY table_id');
        if (r.isEmpty) return AgentResult(true, 'مفيش طاولات مفتوحة.');
        return AgentResult(true, 'المفتوحة: ${r.map((e) => '${e['name']} ${money(num0(e['t']))}').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'salaries_today',
      label: 'رواتب النهاردة',
      permissions: const ['view_salaries'],
      description: 'الرواتب اللي اتصرفت النهاردة.',
      run: (_) async {
        final r = await Db.q('SELECT employee_name, paid_amount FROM salaries WHERE business_date=?', [bizDate()]);
        if (r.isEmpty) return AgentResult(true, 'مفيش رواتب اتصرفت النهاردة.');
        final tot = r.fold<double>(0, (x, e) => x + num0(e['paid_amount']));
        return AgentResult(true, 'رواتب النهاردة ${money(tot)} لـ ${r.map((e) => '${e['employee_name']}').join('، ')}.',
            {'total': tot});
      },
    ),
    AgentTool(
      name: 'list_products',
      label: 'المنيو والأسعار',
      permissions: const ['view_products'],
      description: 'أصناف المنيو وأسعارها.',
      run: (_) async {
        final r = await Db.q('SELECT name, price FROM items ORDER BY sort_order, name');
        if (r.isEmpty) return AgentResult.fail('مفيش أصناف في المنيو لسه.');
        final head = r.take(12).map((e) => '${e['name']} ${money(num0(e['price']))}').join('، ');
        return AgentResult(true, 'المنيو ${r.length} صنف: $head${r.length > 12 ? ' وكمان ${r.length - 12}' : ''}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'edit_price',
      label: 'تغيير سعر صنف',
      permissions: const ['view_products'],
      needsConfirm: true,
      description: 'يغيّر سعر صنف في المنيو. للمدير بس.',
      params: const {'item': 'text', 'price': 'number'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('تغيير الأسعار للمدير بس.');
        final it = await _item(a['item']);
        if (it == null) return AgentResult.fail('مفيش صنف بالاسم ده في المنيو.');
        final p = num0(a['price']);
        if (p <= 0) return AgentResult.fail('السعر لازم يكون أكبر من صفر.');
        await Db.update('items', {'price': p}, 'id=?', ['${it['id']}'], rowId: '${it['id']}');
        return AgentResult(true, 'سعر ${it['name']} بقى ${money(p)}.', {'item': '${it['name']}', 'price': p});
      },
    ),
    AgentTool(
      name: 'list_customers',
      label: 'العملاء',
      permissions: const ['view_pos'],
      description: 'آخر عملاء الكافيه وأرقامهم.',
      run: (_) async {
        final r = await Db.q('SELECT customer_name, phone FROM customers ORDER BY created_at DESC LIMIT 12');
        if (r.isEmpty) return AgentResult.fail('مفيش عملاء مسجلين لسه.');
        final parts = r.map((e) {
          final ph = '${e['phone'] ?? ''}'.trim();
          return ph.isEmpty ? '${e['customer_name']}' : '${e['customer_name']} ($ph)';
        }).join('، ');
        return AgentResult(true, 'العملاء: $parts.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'add_customer',
      label: 'إضافة عميل',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يضيف عميل جديد بالاسم.',
      params: const {'name': 'text'},
      run: (a) async {
        final name = '${a['name'] ?? ''}'.trim();
        if (name.isEmpty) return AgentResult.fail('محتاج اسم العميل.');
        final there = await Db.one('SELECT * FROM customers WHERE customer_name=?', [name]);
        if (there != null) return AgentResult.fail('العميل $name موجود بالفعل.');
        await Db.insert('customers', {'id': newId('cus_'), 'customer_name': name, 'phone': '', 'created_at': ts(DateTime.now())});
        return AgentResult(true, 'ضفت العميل $name.', {'name': name});
      },
    ),
    AgentTool(
      name: 'list_suppliers',
      label: 'الموردين',
      permissions: const ['view_suppliers'],
      description: 'الموردين اللي عندك.',
      run: (_) async {
        final r = await Db.q('SELECT name, phone FROM suppliers ORDER BY name');
        if (r.isEmpty) return AgentResult.fail('مفيش موردين مسجلين.');
        return AgentResult(true, 'الموردين: ${r.take(15).map((e) => '${e['name']}').join('، ')}.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'supplier_balance',
      label: 'رصيد مورد',
      permissions: const ['view_suppliers'],
      description: 'المتبقي لمورد معين: إجمالي فواتيره ناقص المدفوع.',
      params: const {'supplier': 'text'},
      run: (a) async {
        final sp = await _supplier(a['supplier']);
        if (sp == null) return AgentResult.fail('مفيش مورد بالاسم ده.');
        final r = await Db.one(
            'SELECT COALESCE(SUM(total_amount),0) t, COALESCE(SUM(paid_amount),0) p, COUNT(*) c FROM supplier_invoices WHERE supplier_id=?',
            ['${sp['id']}']);
        final total = num0(r?['t']), paid = num0(r?['p']);
        final due = total - paid;
        return AgentResult(true, '${sp['name']}: فواتير ${money(total)}، مدفوع ${money(paid)}، الباقي ${money(due)} في ${int0(r?['c'])} فاتورة.',
            {'total': total, 'paid': paid, 'due': due});
      },
    ),
    AgentTool(
      name: 'unpaid_invoices',
      label: 'فواتير عليها باقي',
      permissions: const ['view_suppliers'],
      description: 'فواتير الموردين اللي لسه عليها باقي.',
      run: (_) async {
        final r = await Db.q(
            'SELECT (SELECT name FROM suppliers s WHERE s.id=i.supplier_id) n, i.total_amount-i.paid_amount d FROM supplier_invoices i WHERE i.total_amount > i.paid_amount ORDER BY d DESC LIMIT 10');
        if (r.isEmpty) return AgentResult(true, 'مفيش فواتير عليها باقي.');
        return AgentResult(true, 'عليها باقي: ${r.map((e) => '${e['n']} ${money(num0(e['d']))}').join('، ')}.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'treasury_today',
      label: 'الخزنة النهاردة',
      permissions: const ['view_treasury'],
      description: 'مصروفات الخزنة الرئيسية النهاردة.',
      run: (_) async {
        final r = await Db.one('SELECT COALESCE(SUM(amount),0) t, COUNT(*) c FROM admin_expenses WHERE business_date=?', [bizDate()]);
        return AgentResult(true, 'الخزنة النهاردة: ${money(num0(r?['t']))} في ${int0(r?['c'])} حركة.', {'total': num0(r?['t'])});
      },
    ),
    AgentTool(
      name: 'treasury_add',
      label: 'مصروف من الخزنة',
      permissions: const ['view_treasury'],
      needsConfirm: true,
      description: 'يسجل مصروف إداري من الخزنة الرئيسية.',
      params: const {'description': 'text', 'amount': 'number'},
      run: (a) async {
        final desc = '${a['description'] ?? ''}'.trim();
        final amt = num0(a['amount']);
        if (desc.isEmpty || amt <= 0) return AgentResult.fail('محتاج وصف المصروف والمبلغ.');
        final now = DateTime.now();
        await Db.insert('admin_expenses', {
          'id': newId('adm_'),
          'amount': amt,
          'description': desc,
          'date': ts(now),
          'shift_id': Session.shiftId,
          'month': two(now.month),
          'year': '${now.year}',
          'business_date': bizDate(now),
        });
        return AgentResult(true, 'سجلت مصروف $desc بمبلغ ${money(amt)} من الخزنة.', {'amount': amt});
      },
    ),
    AgentTool(
      name: 'stock_of',
      label: 'رصيد خامة',
      permissions: const ['view_inventory'],
      description: 'رصيد خامة في المخزون بالاسم.',
      params: const {'item': 'text'},
      run: (a) async {
        final m = await _raw(a['item']);
        if (m == null) return AgentResult.fail('مفيش خامة بالاسم ده في المخزون.');
        return AgentResult(true, '${m['name']}: ${num0(m['stock'])} ${m['unit'] ?? ''} (الحد الأدنى ${num0(m['min_stock'])}).',
            {'stock': num0(m['stock'])});
      },
    ),
    AgentTool(
      name: 'expenses_list',
      label: 'مصاريف النهاردة',
      permissions: const ['view_expenses', 'view_reports'],
      description: 'مصاريف النهاردة بالتفصيل.',
      run: (_) async {
        final r = await Db.q('SELECT description, amount FROM expenses WHERE business_date=? ORDER BY id DESC LIMIT 12', [bizDate()]);
        if (r.isEmpty) return AgentResult(true, 'مفيش مصاريف النهاردة.');
        return AgentResult(true, 'مصاريف النهاردة: ${r.map((e) => '${e['description']} ${money(num0(e['amount']))}').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'open_rentals',
      label: 'الإيجارات المفتوحة',
      permissions: const ['view_pos'],
      description: 'الطاولات المؤجرة الشغالة دلوقتي.',
      run: (_) async {
        final r = await Db.q(
            "SELECT (SELECT name FROM tables_config t WHERE t.id=r.table_id) n, r.start_time, r.price FROM rental_tables r WHERE r.status='active'");
        if (r.isEmpty) return AgentResult(true, 'مفيش إيجارات مفتوحة.');
        return AgentResult(true, 'الإيجارات: ${r.map((e) => '${e['n']} ${money(num0(e['price']))}').join('، ')}.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'list_users',
      label: 'المستخدمين',
      permissions: const ['manage_users'],
      description: 'مستخدمين التطبيق وأدوارهم.',
      run: (_) async {
        final r = await Db.q('SELECT display_name, username, role FROM users ORDER BY role, display_name');
        if (r.isEmpty) return AgentResult.fail('مفيش مستخدمين.');
        return AgentResult(true, 'المستخدمين: ${r.map((e) => '${e['display_name'] ?? e['username']} (${e['role']})').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'pay_supplier',
      label: 'سداد لمورد',
      permissions: const ['view_suppliers', 'view_treasury'],
      needsConfirm: true,
      description: 'يسدد مبلغ لمورد على أقدم فواتيره، ويسجله في الخزنة.',
      params: const {'supplier': 'text', 'amount': 'number'},
      run: (a) async {
        final sp = await _supplier(a['supplier']);
        if (sp == null) return AgentResult.fail('مفيش مورد بالاسم ده.');
        final amt = num0(a['amount']);
        if (amt <= 0) return AgentResult.fail('محتاج مبلغ أكبر من صفر.');
        final invs = await Db.q(
            'SELECT * FROM supplier_invoices WHERE supplier_id=? AND total_amount > paid_amount ORDER BY invoice_date ASC',
            ['${sp['id']}']);
        if (invs.isEmpty) return AgentResult.fail('مفيش فواتير عليها باقي للمورد ${sp['name']}.');
        var left = amt;
        final now = DateTime.now();
        var paid = 0.0;
        for (final i in invs) {
          if (left <= 0.01) break;
          final rest = num0(i['total_amount']) - num0(i['paid_amount']);
          final take = rest < left ? rest : left;
          await Db.update('supplier_invoices', {'paid_amount': num0(i['paid_amount']) + take}, 'id=?', [i['id']], rowId: '${i['id']}');
          await Db.insert('supplier_payments', {
            'id': newId('pay_'),
            'invoice_id': i['id'],
            'supplier_id': sp['id'],
            'amount': take,
            'paid_by': Session.name,
            'paid_at': ts(now),
            'notes': 'سداد من القهوجي',
          });
          left -= take;
          paid += take;
        }
        await adminExpenseForPayment('${sp['name']}', paid, ymd(now), 'p_${sp['id']}_${now.microsecondsSinceEpoch}');
        final rest = amt - paid;
        return AgentResult(
            true,
            'سددت ${money(paid)} لـ ${sp['name']}${rest > 0.01 ? '، وفضل من المبلغ ${money(rest)} مفيش فواتير تستحمله' : ''}.',
            {'paid': paid});
      },
    ),
    AgentTool(
      name: 'new_purchase_invoice',
      label: 'فاتورة مورد',
      permissions: const ['view_suppliers', 'edit_purchases'],
      needsConfirm: true,
      description: 'يسجل فاتورة مورد بالمبلغ والمدفوع منها. الأصناف والمخزون لسه بتتسجل من شاشة المشتريات.',
      params: const {'supplier': 'text', 'total': 'number', 'paid': 'number'},
      run: (a) async {
        final sp = await _supplier(a['supplier']);
        if (sp == null) return AgentResult.fail('مفيش مورد بالاسم ده.');
        final total = num0(a['total']);
        final paid = num0(a['paid']).clamp(0, total).toDouble();
        if (total <= 0) return AgentResult.fail('محتاج إجمالي الفاتورة.');
        final now = DateTime.now();
        final iid = newId('inv_');
        await Db.insert('supplier_invoices', {
          'id': iid,
          'supplier_id': sp['id'],
          'invoice_date': ymd(now),
          'total_amount': total,
          'paid_amount': paid,
          'items_json': '[]',
          'image_path': '',
          'notes': 'فاتورة من القهوجي',
          'created_at': ts(now),
        });
        if (paid > 0) {
          await Db.insert('supplier_payments', {
            'id': newId('pay_'),
            'invoice_id': iid,
            'supplier_id': sp['id'],
            'amount': paid,
            'paid_by': Session.name,
            'paid_at': ts(now),
            'notes': 'دفعة مع الفاتورة',
          });
          await adminExpenseForPayment('${sp['name']}', paid, ymd(now), 'p_$iid');
        }
        return AgentResult(true, 'سجلت فاتورة ${money(total)} لـ ${sp['name']}، مدفوع منها ${money(paid)}.',
            {'total': total, 'paid': paid});
      },
    ),
    AgentTool(
      name: 'add_product',
      label: 'إضافة صنف للمنيو',
      permissions: const ['view_products'],
      needsConfirm: true,
      description: 'يضيف صنف جديد للمنيو بسعر. للمدير بس.',
      params: const {'name': 'text', 'price': 'number'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('إضافة الأصناف للمدير بس.');
        final name = '${a['name'] ?? ''}'.trim();
        final price = num0(a['price']);
        if (name.isEmpty || price <= 0) return AgentResult.fail('محتاج اسم الصنف وسعره.');
        if (await _item(name) != null) return AgentResult.fail('فيه صنف بالاسم ده في المنيو.');
        await Db.insert('items', {'id': newId('it_'), 'name': name, 'price': price, 'raw_materials': '[]', 'is_fast': 0});
        return AgentResult(true, 'ضفت $name للمنيو بـ ${money(price)}.', {'name': name});
      },
    ),
    AgentTool(
      name: 'list_user_permissions',
      label: 'صلاحيات مستخدم',
      permissions: const ['manage_users'],
      description: 'صلاحيات مستخدم معين.',
      params: const {'username': 'text'},
      run: (a) async {
        final u = await Db.one('SELECT * FROM users WHERE username=? OR display_name=?', ['${a['username']}', '${a['username']}']);
        if (u == null) return AgentResult.fail('مفيش مستخدم بالاسم ده.');
        final p = permsOf(u);
        final on = [for (final e in p.entries) if (e.value == true) permLabels['${e.key}'] ?? '${e.key}'];
        return AgentResult(true, '${u['display_name'] ?? u['username']}: ${on.isEmpty ? 'مفيش صلاحيات' : on.join('، ')}.',
            {'count': on.length});
      },
    ),
    AgentTool(
      name: 'set_permission',
      label: 'تشغيل صلاحية',
      permissions: const ['manage_users'],
      needsConfirm: true,
      description: 'يشغّل أو يقفل صلاحية لمستخدم. للمدير، وميقدرش يدّي صلاحية هو نفسه مش واخدها.',
      params: const {'username': 'text', 'permission': 'text', 'on': 'text'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('تعديل الصلاحيات للمدير بس.');
        final key = '${a['permission'] ?? ''}'.trim();
        if (!permLabels.containsKey(key)) {
          return AgentResult.fail('مفيش صلاحية بالاسم ده. الصلاحيات: ${permLabels.keys.join('، ')}.');
        }
        final u = await Db.one('SELECT * FROM users WHERE username=? OR display_name=?', ['${a['username']}', '${a['username']}']);
        if (u == null) return AgentResult.fail('مفيش مستخدم بالاسم ده.');
        if ('${u['id']}' == '${Session.user['id']}') return AgentResult.fail('مش هعدل صلاحياتي بنفسي من هنا.');
        final on = RegExp(r'^(1|true|on|نعم|شغل|شغلها|افتح|yes)$', caseSensitive: false).hasMatch('${a['on'] ?? ''}'.trim());
        if (on && !can(key)) return AgentResult.fail('الصلاحية دي مش معاك انت نفسك، فمش هديها لحد.');
        final perms = permsOf(u);
        perms[key] = on;
        await Db.update('users', {'permissions': jsonEncode(perms)}, 'id=?', ['${u['id']}'], rowId: '${u['id']}');
        return AgentResult(true, '${on ? 'شغلت' : 'قفلت'} صلاحية «${permLabels[key]}» لـ ${u['display_name'] ?? u['username']}.',
            {'permission': key, 'on': on});
      },
    ),
    AgentTool(
      name: 'kitchen_pending',
      label: 'المطبخ',
      permissions: const ['view_pos'],
      description: 'الأصناف اللي في المطبخ ولسه ما خلصتش.',
      run: (_) async {
        final r = await Db.q(
            "SELECT o.item_name, o.quantity, (SELECT name FROM tables_config t WHERE t.id=o.table_id) tn FROM orders o LEFT JOIN kitchen_order_states k ON k.order_id=o.id WHERE COALESCE(k.prepared,0)=0 AND COALESCE(k.cancelled,0)=0 ORDER BY o.order_time LIMIT 30");
        if (r.isEmpty) return AgentResult(true, 'مفيش حاجة مستنية في المطبخ.');
        return AgentResult(
            true, 'في المطبخ: ${r.map((e) => '${e['quantity']} ${e['item_name']} (${e['tn'] ?? ''})').join('، ')}.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'mark_prepared',
      label: 'خلص من المطبخ',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يعلّم صنف على طاولة إنه خلص من المطبخ.',
      params: const {'table': 'table', 'item': 'text'},
      run: (a) async {
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم أو الاسم ده.');
        final want = norm('${a['item'] ?? ''}');
        if (want.isEmpty) return AgentResult.fail('محتاج اسم الصنف.');
        final rows = await Db.q(
            'SELECT o.* FROM orders o LEFT JOIN kitchen_order_states k ON k.order_id=o.id WHERE o.table_id=? AND COALESCE(k.prepared,0)=0',
            ['${t['id']}']);
        Map<String, Object?> hit = {};
        for (final r in rows) {
          if (norm('${r['item_name']}').contains(want)) {
            hit = r;
            break;
          }
        }
        if (hit.isEmpty) return AgentResult.fail('مفيش ${a['item']} مستني على ${t['name']}.');
        final now = ts(DateTime.now());
        final ex = await Db.one('SELECT order_id FROM kitchen_order_states WHERE order_id=?', [hit['id']]);
        if (ex == null) {
          await Db.d.insert('kitchen_order_states', {
            'order_id': hit['id'],
            'table_id': hit['table_id'],
            'batch_uuid': newId('b_'),
            'pending': 0,
            'sent': 1,
            'prepared': 1,
            'prepared_at': now,
            'item_name': hit['item_name'],
            'quantity': hit['quantity'],
            'order_time': hit['order_time'],
          });
        } else {
          await Db.d.update('kitchen_order_states', {'prepared': 1, 'pending': 0, 'prepared_at': now, 'updated_at': now},
              where: 'order_id=?', whereArgs: [hit['id']]);
        }
        DbChanges.bumpAll();
        return AgentResult(true, '${hit['item_name']} على ${t['name']} خلص من المطبخ.', {'item': '${hit['item_name']}'});
      },
    ),
    AgentTool(
      name: 'set_stock',
      label: 'جرد خامة',
      permissions: const ['view_inventory'],
      needsConfirm: true,
      description: 'يسجل رصيد خامة بعد الجرد، ويسجل الفرق في سجل المخزون.',
      params: const {'item': 'text', 'quantity': 'number'},
      run: (a) async {
        final m = await _raw(a['item']);
        if (m == null) return AgentResult.fail('مفيش خامة بالاسم ده في المخزون.');
        final v = num0(a['quantity']);
        if (v < 0) return AgentResult.fail('الرصيد ميكونش بالسالب.');
        final old = num0(m['stock']);
        if (v == old) return AgentResult(true, '${m['name']} زي ما هو ${num0(old)} ${m['unit'] ?? ''}.', {'stock': old});
        final mx = await Db.one('SELECT COALESCE(MAX(id),0) n FROM inventory_logs');
        await Db.insert('inventory_logs', {
          'id': int0(mx?['n']) + 1,
          'item_name': '${m['name']}',
          'old_stock': old,
          'new_stock': v,
          'difference': v - old,
          'action': 'quick_count',
          'user_id': Session.name,
          'created_at': ts(DateTime.now()),
        });
        await Db.update('inventory', {'stock': v}, 'id=?', ['${m['id']}'], rowId: '${m['id']}');
        return AgentResult(true, 'جردت ${m['name']}: من ${num0(old)} لـ ${num0(v)} ${m['unit'] ?? ''}.', {'from': old, 'to': v});
      },
    ),
    AgentTool(
      name: 'set_shop_name',
      label: 'اسم الكافيه',
      permissions: const ['manage_users'],
      needsConfirm: true,
      description: 'يغيّر اسم الكافيه اللي بيظهر في الإعدادات والفواتير. للمدير بس.',
      params: const {'name': 'text'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('تغيير الإعدادات للمدير بس.');
        final n = '${a['name'] ?? ''}'.trim();
        if (n.isEmpty) return AgentResult.fail('محتاج الاسم.');
        await putSetting('cafe_name', n);
        return AgentResult(true, 'اسم الكافيه بقى $n.', {'name': n});
      },
    ),
    AgentTool(
      name: 'set_tax',
      label: 'نسبة الضريبة',
      permissions: const ['manage_users'],
      needsConfirm: true,
      description: 'يظبط نسبة الضريبة، وصفر معناها إن الضريبة تتقفل. للمدير بس.',
      params: const {'rate': 'number'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('تغيير الضريبة للمدير بس.');
        final r = num0(a['rate']);
        if (r < 0 || r > 100) return AgentResult.fail('النسبة لازم تكون بين 0 و100.');
        await putSetting('tax_rate', r == 0 ? '0' : '${r % 1 == 0 ? r.toInt() : r}');
        await putSetting('tax_enabled', r > 0 ? '1' : '0');
        return AgentResult(true, r > 0 ? 'الضريبة بقت $r% وشغالة.' : 'قفلت الضريبة.', {'rate': r});
      },
    ),
    AgentTool(
      name: 'set_receipt_footer',
      label: 'تذييل الفاتورة',
      permissions: const ['manage_users'],
      needsConfirm: true,
      description: 'يغيّر السطر اللي بيتكتب آخر الفاتورة. للمدير بس.',
      params: const {'text': 'text'},
      run: (a) async {
        if (!Session.isManager) return AgentResult.fail('تغيير الإعدادات للمدير بس.');
        final t = '${a['text'] ?? ''}'.trim();
        await putSetting('footer_text', t);
        return AgentResult(true, t.isEmpty ? 'مسحت تذييل الفاتورة.' : 'تذييل الفاتورة بقى: $t', {'text': t});
      },
    ),
    AgentTool(
      name: 'activity_today',
      label: 'سجل الحركة',
      permissions: const ['view_reports'],
      description: 'آخر الحركات المسجلة النهاردة: مين عمل إيه.',
      run: (_) async {
        if (!Session.isManager) return AgentResult.fail('السجلات للمدير بس.');
        final r = await Db.q('SELECT title, username FROM activity_logs WHERE business_date=? ORDER BY id DESC LIMIT 12', [bizDate()]);
        if (r.isEmpty) return AgentResult(true, 'مفيش حركات مسجلة النهاردة.');
        return AgentResult(true, 'آخر الحركات: ${r.map((e) => '${e['title']}${'${e['username'] ?? ''}'.isEmpty ? '' : ' (${e['username']})'}').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'sales_by_day',
      label: 'مبيعات آخر أيام',
      permissions: const ['view_sales', 'view_reports'],
      description: 'مبيعات آخر ٧ أيام يوم بيوم.',
      run: (_) async {
        final r = await Db.q(
            'SELECT business_date d, SUM(price*quantity) t FROM sales WHERE business_date>=? GROUP BY business_date ORDER BY business_date DESC',
            [bizDate(DateTime.now().subtract(const Duration(days: 6)))]);
        if (r.isEmpty) return AgentResult.fail('مفيش مبيعات في الأيام اللي فاتت.');
        return AgentResult(true, 'آخر أيام: ${r.map((e) => '${e['d']} ${money(num0(e['t']))}').join('، ')}.', {'days': r.length});
      },
    ),
    AgentTool(
      name: 'payment_split',
      label: 'كاش وفيزا',
      permissions: const ['view_sales', 'view_reports'],
      description: 'مبيعات النهاردة كاش وكارت.',
      run: (_) async {
        final r = await Db.q(
            "SELECT COALESCE(payment_method,'cash') m, SUM(price*quantity) t FROM sales WHERE business_date=? GROUP BY m", [bizDate()]);
        if (r.isEmpty) return AgentResult.fail('مفيش مبيعات النهاردة.');
        return AgentResult(true, 'النهاردة: ${r.map((e) => '${'${e['m']}' == 'cash' ? 'كاش' : e['m']} ${money(num0(e['t']))}').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'check_update',
      label: 'فحص التحديث',
      permissions: const ['view_pos'],
      description: 'يفحص لو فيه إصدار أحدث من التطبيق. مش بينزّل ولا بيسطّب حاجة.',
      run: (_) async {
        if (Prefs.offline.value) return AgentResult.fail('الأوفلاين شغال، فحص التحديث محتاج نت.');
        final r = await Updater.check();
        if (r.error != null && r.update == null) return AgentResult.fail('${r.error}');
        final u = r.update;
        if (u == null) return AgentResult(true, 'التطبيق على آخر إصدار.');
        return AgentResult(true, 'فيه تحديث ${u.tag}. التنزيل والتسطيب من إشعار التحديث أو زرار «تحديث الآن».',
            {'tag': u.tag, 'build': u.build});
      },
    ),
    AgentTool(
      name: 'start_rental',
      label: 'تشغيل إيجار',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يبدأ إيجار على طاولة. type: نصف ساعة أو ساعة أو مباريات أو غير محدود.',
      params: const {'table': 'table', 'type': 'text'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final t = await _table(a['table']);
        if (t == null) return AgentResult.fail('مفيش طاولة بالرقم أو الاسم ده.');
        final open = await Db.one("SELECT id FROM rental_tables WHERE table_id=? AND status='active'", ['${t['id']}']);
        if (open != null) return AgentResult.fail('${t['name']} عليها إيجار شغال بالفعل.');
        final want = norm('${a['type'] ?? ''}');
        var rt = '30min';
        var price = 15.0;
        var dur = 1800;
        if (want.contains('ساعه') || want.contains('60')) {
          rt = '60min';
          price = 30;
          dur = 3600;
        } else if (want.contains('محدود')) {
          rt = 'unlimited';
          price = 0;
          dur = 0;
        } else if (want.contains('ماتش') || want.contains('مبار') || want.contains('match')) {
          rt = 'matches';
          price = 10;
          dur = 900;
        }
        final now = DateTime.now();
        await Db.insert('rental_tables', {
          'id': newId('rent_'),
          'table_id': t['id'],
          'rental_type': rt,
          'start_time': ts(now),
          'status': 'active',
          'price': price,
          'shift_id': Session.shiftId,
          'end_time': '$dur',
          'month': '${now.month}',
          'year': '${now.year}',
        });
        return AgentResult(true, 'شغلت إيجار ${rentalLabel(rt)} على ${t['name']} بـ ${money(price)}.',
            {'table': '${t['name']}', 'type': rt, 'price': price});
      },
    ),
    AgentTool(
      name: 'adjust_stock',
      label: 'تعديل مخزون',
      permissions: const ['view_inventory'],
      needsConfirm: true,
      description: 'يزود أو ينقص رصيد خامة بمقدار. delta سالب يعني نقص.',
      params: const {'item': 'text', 'delta': 'number'},
      run: (a) async {
        final m = await _raw(a['item']);
        if (m == null) return AgentResult.fail('مفيش خامة بالاسم ده في المخزون.');
        final d = num0(a['delta']);
        if (d == 0) return AgentResult.fail('محتاج كمية زيادة أو نقص.');
        final o = num0(m['stock']);
        final n = o + d;
        if (n < 0) return AgentResult.fail('الرصيد مينفعش يبقى بالسالب. المتاح ${num0(o)} ${m['unit'] ?? ''}.');
        final mx = await Db.one('SELECT COALESCE(MAX(id),0) n FROM inventory_logs');
        await Db.insert('inventory_logs', {
          'id': int0(mx?['n']) + 1,
          'item_name': '${m['name']}',
          'old_stock': o,
          'new_stock': n,
          'difference': d,
          'action': 'adjust',
          'user_id': Session.name,
          'created_at': ts(DateTime.now()),
        });
        await Db.update('inventory', {'stock': n}, 'id=?', ['${m['id']}'], rowId: '${m['id']}');
        return AgentResult(true, '${m['name']}: من ${num0(o)} لـ ${num0(n)} ${m['unit'] ?? ''}.', {'from': o, 'to': n});
      },
    ),
    AgentTool(
      name: 'supplier_statement',
      label: 'كشف مورد',
      permissions: const ['view_suppliers'],
      description: 'آخر فواتير مورد والمتبقي عليه.',
      params: const {'supplier': 'text'},
      run: (a) async {
        final sp = await _supplier(a['supplier']);
        if (sp == null) return AgentResult.fail('مفيش مورد بالاسم ده.');
        final r = await Db.q(
            'SELECT invoice_date, total_amount, paid_amount FROM supplier_invoices WHERE supplier_id=? ORDER BY invoice_date DESC LIMIT 10',
            ['${sp['id']}']);
        if (r.isEmpty) return AgentResult(true, 'مفيش فواتير للمورد ${sp['name']}.');
        return AgentResult(
            true,
            '${sp['name']}: ${r.map((e) => '${e['invoice_date']} ${money(num0(e['total_amount']))} (مدفوع ${money(num0(e['paid_amount']))})').join('، ')}.',
            {'count': r.length});
      },
    ),
    AgentTool(
      name: 'shift_summary',
      label: 'ملخص الوردية',
      permissions: const ['view_shift_reports', 'view_pos'],
      description: 'الوردية المفتوحة: بداية الدرج، المبيعات، المتوقع دلوقتي.',
      run: (_) async {
        if (Session.shift == null) {
          await Session.loadShift();
          if (Session.shift == null) return AgentResult.fail('مفيش وردية مفتوحة.');
        }
        final st = await Biz.stats(bizDate());
        return AgentResult(
            true,
            'الوردية: بداية ${money(num0(Session.shift?['start_cash']))}، مبيعات ${money(st['total_sales']!)}، المتوقع في الدرج ${money(st['expected']!)} في ${st['count']!.round()} عملية.',
            {'sales': st['total_sales'], 'expected': st['expected']});
      },
    ),
    AgentTool(
      name: 'purchase_orders_open',
      label: 'أوامر شراء مفتوحة',
      permissions: const ['view_suppliers'],
      description: 'أوامر الشراء اللي لسه ما اتحولتش لفاتورة.',
      run: (_) async {
        final r = await Db.q(
            "SELECT (SELECT name FROM suppliers s WHERE s.id=o.supplier_id) n, o.order_date, o.status FROM purchase_orders o WHERE COALESCE(o.status,'draft')<>'converted' ORDER BY o.created_at DESC LIMIT 10");
        if (r.isEmpty) return AgentResult(true, 'مفيش أوامر شراء مفتوحة.');
        return AgentResult(true, 'أوامر مفتوحة: ${r.map((e) => '${e['n'] ?? ''} ${e['order_date']}').join('، ')}.', {'count': r.length});
      },
    ),
    AgentTool(
      name: 'staff_consumption',
      label: 'استهلاك موظف',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يسجل صنف أخده موظف على حسابه، وبيرفض لو تعدى الحد اليومي.',
      params: const {'employee': 'text', 'item': 'text', 'qty': 'number'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final emp = '${a['employee'] ?? ''}'.trim();
        if (emp.isEmpty) return AgentResult.fail('محتاج اسم الموظف.');
        final known = await Db.one('SELECT employee_name FROM salary_employees WHERE employee_name=?', [emp]);
        if (known == null) return AgentResult.fail('مفيش موظف بالاسم ده.');
        final it = await _item(a['item']);
        if (it == null) return AgentResult.fail('مفيش صنف بالاسم ده في المنيو.');
        final q = int0(a['qty']);
        if (q < 1) return AgentResult.fail('محتاج كمية.');
        final now = DateTime.now();
        final lim = await Db.one('SELECT limit_value FROM employee_consumption_limits WHERE item_name=?', ['${it['name']}']);
        final used = await Db.one(
            'SELECT COALESCE(SUM(quantity),0) s FROM employee_consumption WHERE employee_name=? AND item_name=? AND business_date=?',
            [emp, '${it['name']}', bizDate(now)]);
        if (lim != null && int0(used?['s']) + q > int0(lim['limit_value'])) {
          return AgentResult.fail('تعدى الحد اليومي المسموح (${lim['limit_value']}) لصنف ${it['name']}.');
        }
        await Db.insert('employee_consumption', {
          'id': newId('ec_'),
          'employee_name': emp,
          'item_name': '${it['name']}',
          'quantity': q,
          'date': ymd(now),
          'time': ts(now),
          'consumed_by': Session.name,
          'shift_id': Session.shiftId,
          'month': two(now.month),
          'year': '${now.year}',
          'business_date': bizDate(now),
        });
        return AgentResult(true, 'سجلت $q ${it['name']} لـ $emp.', {'employee': emp, 'qty': q});
      },
    ),
    AgentTool(
      name: 'sales_return',
      label: 'مرتجع مبيعات',
      permissions: const ['view_pos'],
      needsConfirm: true,
      description: 'يرجع صنف اتباع النهاردة. لو فيه أكتر من عملية بيع لنفس الصنف لازم تحدد الطاولة.',
      params: const {'item': 'text', 'qty': 'number', 'table': 'table'},
      run: (a) async {
        final shift = await _needShift();
        if (shift != null) return AgentResult.fail(shift);
        final q = int0(a['qty']);
        if (q < 1) return AgentResult.fail('محتاج كمية.');
        final rows = await Db.q('SELECT * FROM sales WHERE business_date=? ORDER BY close_time DESC', [bizDate()]);
        final want = norm('${a['item'] ?? ''}');
        final tArg = '${a['table'] ?? ''}'.trim();
        Map<String, Object?>? table;
        if (tArg.isNotEmpty) {
          table = await _table(tArg);
          if (table == null) return AgentResult.fail('مفيش طاولة بالرقم أو الاسم ده.');
        }
        final hits = [
          for (final r in rows)
            if (norm('${r['item_name']}').contains(want) && (table == null || '${r['table_id']}' == '${table['id']}')) r
        ];
        if (hits.isEmpty) return AgentResult.fail('مفيش بيع لـ ${a['item']} النهاردة${table == null ? '' : ' على ${table['name']}'}.');
        if (hits.length > 1 && table == null) {
          final where = [for (final h in hits.take(5)) '${h['table_id']} (${int0(h['quantity'])})'].join('، ');
          return AgentResult.fail('فيه ${hits.length} عملية بيع لـ ${a['item']} النهاردة. حدد الطاولة: $where');
        }
        final sale = hits.first;
        final have = int0(sale['quantity']);
        if (q > have) return AgentResult.fail('الكمية المباعة ${have} بس.');
        final price = num0(sale['price']);
        final now = DateTime.now();
        await Db.insert('sales_returns', {
          'id': newId('ret_'),
          'sale_id': sale['id'],
          'table_id': sale['table_id'],
          'item_name': sale['item_name'],
          'customer_name': sale['customer_name'],
          'cashier_name': sale['cashier_name'],
          'returned_by': Session.name,
          'payment_method': sale['payment_method'],
          'unit_price': price,
          'returned_quantity': q,
          'returned_total': price * q,
          'reason': 'مرتجع من القهوجي',
          'shift_id': Session.shiftId,
          'business_date': bizDate(now),
          'returned_at': ts(now),
          'created_at': ts(now),
        });
        final left = have - q;
        if (left <= 0) {
          await Db.delete('sales', 'id=?', [sale['id']]);
        } else {
          await Db.update('sales', {'quantity': left}, 'id=?', [sale['id']]);
        }
        return AgentResult(true, 'رجعت $q ${sale['item_name']} بمبلغ ${money(price * q)}.', {'total': price * q});
      },
    ),
    AgentTool(
      name: 'stock_levels',
      label: 'أرصدة المخزون',
      permissions: const ['view_inventory'],
      description: 'أرصدة المخزون كلها.',
      run: (_) async {
        final r = await Db.q('SELECT name, stock, unit FROM inventory ORDER BY name');
        if (r.isEmpty) return AgentResult.fail('المخزون فاضي.');
        return AgentResult(
            true,
            'المخزون: ${r.take(15).map((e) => '${e['name']} ${num0(e['stock'])} ${e['unit'] ?? ''}').join('، ')}${r.length > 15 ? ' وكمان ${r.length - 15}' : ''}.',
            {'count': r.length});
      },
    ),
  ];

  static AgentTool? byName(String name) {
    for (final t in all) {
      if (t.name == name) return t;
    }
    return null;
  }

  /// Same rule everywhere: the tool needs one of its permissions, and the same check the
  /// screen makes decides. Returns the permission that allowed it, or null.
  static String? permissionFor(AgentTool t) {
    for (final p in t.permissions) {
      if (can(p)) return p;
    }
    return null;
  }

  static String denial(AgentTool t) {
    final labels = t.permissions.map((p) => permLabels[p]).whereType<String>().join(' أو ');
    return 'معلش يا ${Session.name}، العملية دي محتاجة صلاحية «$labels». كلم المدير يفعّلها لك.';
  }

  /// Every tool call leaves one row behind, so the inspector can still show it tomorrow.
  static Future<void> audit(AgentStep s) async {
    try {
      await Db.d.execute(
          'CREATE TABLE IF NOT EXISTS assistant_actions (id INTEGER PRIMARY KEY AUTOINCREMENT, tool TEXT, args TEXT, who TEXT, ok INTEGER, say TEXT, ts TEXT)');
      await Db.d.rawInsert('INSERT INTO assistant_actions (tool, args, who, ok, say, ts) VALUES (?,?,?,?,?,?)',
          [s.tool, jsonEncode(s.args), Session.name, s.result.ok ? 1 : 0, s.result.say, ts(DateTime.now())]);
    } catch (_) {}
  }

  /// Runs a tool with the permission gate and the timing the inspector shows.
  static Future<AgentStep> call(String name, Map<String, dynamic> args) async {
    final tool = byName(name);
    final started = DateTime.now();
    if (tool == null) {
      return AgentStep(name, name, args, AgentResult.fail('الأداة دي مش موجودة.'), 0, '', false);
    }
    final perm = permissionFor(tool);
    if (perm == null) {
      final step = AgentStep(name, tool.label, args, AgentResult.fail(denial(tool)),
          DateTime.now().difference(started).inMilliseconds, tool.permissions.first, false);
      await audit(step);
      return step;
    }
    try {
      final res = await tool.run(args);
      final step =
          AgentStep(name, tool.label, args, res, DateTime.now().difference(started).inMilliseconds, perm, true);
      await audit(step);
      return step;
    } catch (e) {
      final step = AgentStep(name, tool.label, args, AgentResult.fail('حصلت مشكلة وأنا بنفذ: $e'),
          DateTime.now().difference(started).inMilliseconds, perm, true);
      await audit(step);
      return step;
    }
  }
}
