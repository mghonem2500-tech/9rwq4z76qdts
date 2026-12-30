import 'package:flutter/material.dart';

import 'assistant.dart' show norm, tableNo;
import 'core.dart';
import 'home.dart' show Prefs, lowStock, addOrderLine;
import 'main.dart' show can, permLabels, Sync;
import 'pages.dart' show ShiftsPage;
import 'tables.dart' show clearCustomerIfEmpty, closeTable;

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
      return step;
    }
    try {
      final res = await tool.run(args);
      return AgentStep(name, tool.label, args, res, DateTime.now().difference(started).inMilliseconds, perm, true);
    } catch (e) {
      return AgentStep(name, tool.label, args, AgentResult.fail('حصلت مشكلة وأنا بنفذ: $e'),
          DateTime.now().difference(started).inMilliseconds, perm, true);
    }
  }
}
