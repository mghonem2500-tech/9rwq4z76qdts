import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:flutter/material.dart';
import 'core.dart';
import 'backup.dart';
import 'assistant_ai.dart';
import 'extras.dart';
import 'pages2.dart';
import 'main.dart' show UsersPage, SettingsPage;
import 'home.dart' show Prefs, luxGlass;

// ================= Inventory (المخزون) =================
class InventoryPage extends StatelessWidget {
  const InventoryPage({super.key});

  Future<void> editMat(BuildContext ctx, Map<String, Object?>? m) async {
    final name = TextEditingController(text: '${m?['name'] ?? ''}');
    final stock = TextEditingController(text: m == null ? '0' : '${num0(m['stock'])}');
    final min = TextEditingController(text: m == null ? '0' : '${num0(m['min_stock'])}');
    final cost = TextEditingController(text: m == null ? '0' : '${num0(m['avg_cost'])}');
    String unit = '${m?['unit'] ?? 'جرام'}';
    const units = ['قطعة', 'كيلو', 'جرام', 'لتر', 'مل', 'علبة', 'كيس', 'كرتون'];
    if (!units.contains(unit)) unit = 'قطعة';
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
        context: ctx,
        builder: (d) => StatefulBuilder(
            builder: (d, set) => AlertDialog(
                  title: Text(m == null ? 'إضافة مادة خام' : 'تعديل ${m['name']}'),
                  content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم المادة الخام *')),
                      const SizedBox(height: 8),
                      TextField(controller: stock, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: const InputDecoration(labelText: 'الكمية الحالية *')),
                      const SizedBox(height: 8),
                      TextField(controller: min, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'الحد الأدنى')),
                      const SizedBox(height: 8),
                      TextField(controller: cost, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'سعر التكلفة (متوسط)')),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(value: unit, decoration: const InputDecoration(labelText: 'الوحدة'), items: [for (final u in units) DropdownMenuItem(value: u, child: Text(u))], onChanged: (v) => set(() => unit = v!)),
                    ]),
                  ),
                  actions: [
                    if (m != null && Session.isManager)
                      TextButton(
                          onPressed: () async {
                            if (await confirmDlg(d, 'حذف المادة الخام؟')) {
                              await Db.delete('inventory', 'id=?', [m['id']]);
                              if (d.mounted) Navigator.pop(d);
                            }
                          },
                          child: const Text('حذف')),
                    TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: () async {
                          final s = double.tryParse(stock.text);
                          if (name.text.trim().isEmpty || s == null) return;
                          final vals = {'name': name.text.trim(), 'stock': s, 'unit': unit, 'min_stock': double.tryParse(min.text) ?? 0, 'avg_cost': double.tryParse(cost.text) ?? 0};
                          if (m == null) {
                            final mx = await Db.one('SELECT COALESCE(MAX(CAST(id AS INTEGER)),0) n FROM inventory');
                            await Db.insert('inventory', {'id': int0(mx?['n']) + 1, ...vals});
                          } else {
                            if (num0(m['stock']) != s) await _log('${m['name']}', num0(m['stock']), s, 'edit');
                            await Db.update('inventory', vals, 'id=?', [m['id']]);
                          }
                          if (d.mounted) Navigator.pop(d);
                        },
                        child: const Text('حفظ')),
                  ],
                )));
  }

  static Future<void> _log(String item, double o, double n, String action) async {
    final mx = await Db.one('SELECT COALESCE(MAX(id),0) n FROM inventory_logs');
    await Db.insert('inventory_logs', {'id': int0(mx?['n']) + 1, 'item_name': item, 'old_stock': o, 'new_stock': n, 'difference': n - o, 'action': action, 'user_id': Session.name, 'created_at': ts(DateTime.now())});
  }

  Future<void> adjust(BuildContext ctx, Map<String, Object?> i) async {
    final q = double.tryParse(await askText(ctx, 'تعديل الكمية (+ زيادة / - نقص) لـ ${i['name']}', num: true) ?? '');
    if (q == null) return;
    final now = DateTime.now();
    final o = num0(i['stock']);
    await Db.update('inventory', {'stock': o + q}, 'id=?', [i['id']]);
    await _log('${i['name']}', o, o + q, 'adjust');
    await Db.insert('raw_material_transactions', {
      'id': newId('rmt_'), 'material': i['name'], 'quantity': q, 'date': ts(now), 'notes': '', 'shift_id': Session.shiftId,
      'month': two(now.month), 'year': '${now.year}', 'transaction_type': 'manual',
    });
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM inventory ORDER BY name'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          final low = l.where((i) => num0(i['min_stock']) > 0 && num0(i['stock']) <= num0(i['min_stock'])).length;
          final val = l.fold<double>(0, (a, i) => a + num0(i['stock']) * num0(i['avg_cost']));
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(icon: const Icon(Icons.add), label: const Text('إضافة مادة خام'), onPressed: () => editMat(ctx, null)),
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              Wrap(alignment: WrapAlignment.start, children: [
                sumCard('المواد الخام', '${l.length}', Icons.inventory_2),
                sumCard('نقص المخزون', '$low', Icons.warning_amber, color: low > 0 ? Colors.redAccent : const Color(0xFF4CAF50)),
                sumCard('قيمة المخزون', money(val), Icons.paid),
              ]),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(children: [
                  Expanded(
                      child: OutlinedButton.icon(
                          icon: const Icon(Icons.history, color: gold),
                          label: const Text('سجل الجرد', style: TextStyle(color: Colors.white)),
                          onPressed: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('سجل الجرد')), body: const InventoryLogPage()))))),
                  const SizedBox(width: 8),
                  Expanded(
                      child: OutlinedButton.icon(
                          icon: const Icon(Icons.fact_check, color: gold),
                          label: const Text('الجرد السريع', style: TextStyle(color: Colors.white)),
                          onPressed: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('الجرد السريع')), body: const QuickCountPage()))))),
                ]),
              ),
              secTitle('المواد الخام', Icons.list),
              if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد مواد خام في المخزون'))),
              for (final i in l)
                Card(
                  child: ListTile(
                    onTap: () => editMat(ctx, i),
                    title: Text('${i['name']}'),
                    subtitle: Text('الحد الأدنى ${num0(i['min_stock'])} ${i['unit'] ?? ''} | تكلفة ${money(num0(i['avg_cost']))}', style: const TextStyle(fontSize: 11)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(num0(i['stock']).toStringAsFixed(1), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        Text(num0(i['min_stock']) > 0 && num0(i['stock']) <= num0(i['min_stock']) ? 'منخفض' : 'جيد', style: TextStyle(fontSize: 11, color: num0(i['min_stock']) > 0 && num0(i['stock']) <= num0(i['min_stock']) ? Colors.redAccent : const Color(0xFF4CAF50))),
                      ]),
                      IconButton(icon: const Icon(Icons.exposure, color: gold), tooltip: 'تعديل الكمية', onPressed: () => adjust(ctx, i)),
                    ]),
                  ),
                ),
            ]),
          );
        },
      ));
}

class InventoryLogPage extends StatelessWidget {
  const InventoryLogPage({super.key});
  @override
  Widget build(BuildContext c) => FutureBuilder(
        future: Db.q('SELECT * FROM inventory_logs ORDER BY id DESC LIMIT 200'),
        builder: (ctx, snap) => ListView(children: [
          for (final r in snap.data ?? [])
            Card(child: ListTile(dense: true, title: Text('${r['item_name']}'), subtitle: Text('${r['created_at']} | ${r['action']} | ${r['user_id'] ?? ''}'), trailing: Text('${num0(r['old_stock'])} → ${num0(r['new_stock'])}'))),
        ]),
      );
}

class QuickCountPage extends StatefulWidget {
  const QuickCountPage({super.key});
  @override
  State<QuickCountPage> createState() => _QuickCountPageState();
}

class _QuickCountPageState extends State<QuickCountPage> {
  final ctrl = <String, TextEditingController>{};
  List<Map<String, Object?>> l = [];

  @override
  void initState() {
    super.initState();
    Db.q('SELECT * FROM inventory ORDER BY name').then((r) => setState(() {
          l = r;
          for (final i in r) {
            ctrl['${i['id']}'] = TextEditingController(text: '${num0(i['stock'])}');
          }
        }));
  }

  @override
  Widget build(BuildContext c) => Column(children: [
        Expanded(
            child: ListView(children: [
          for (final i in l)
            Card(child: Padding(padding: const EdgeInsets.all(8), child: Row(children: [Expanded(child: Text('${i['name']} (${i['unit'] ?? ''})')), SizedBox(width: 100, child: TextField(controller: ctrl['${i['id']}'], keyboardType: const TextInputType.numberWithOptions(decimal: true)))]))),
        ])),
        Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                    onPressed: () async {
                      var n = 0;
                      for (final i in l) {
                        final v = double.tryParse(ctrl['${i['id']}']!.text);
                        if (v != null && v != num0(i['stock'])) {
                          await InventoryPage._log('${i['name']}', num0(i['stock']), v, 'quick_count');
                          await Db.update('inventory', {'stock': v}, 'id=?', [i['id']]);
                          n++;
                        }
                      }
                      if (c.mounted) {
                        toast(c, 'تم تحديث $n صنف');
                        Navigator.pop(c);
                      }
                    },
                    child: const Text('حفظ الجرد')))),
      ]);
}

// ================= Products (المنتجات) =================
class ItemsPage extends StatelessWidget {
  const ItemsPage({super.key});

  Future<void> edit(BuildContext ctx, Map<String, Object?>? it) async {
    final name = TextEditingController(text: '${it?['name'] ?? ''}');
    final price = TextEditingController(text: it == null ? '' : '${num0(it['price'])}');
    bool fast = int0(it?['is_fast']) == 1, always = int0(it?['can_always_delete']) == 1;
    final mats = [for (final m in parseJsonList('${it?['raw_materials']}')) if (m is Map) {'material': '${m['material']}', 'quantity': num0(m['quantity'])}];
    final inv = [for (final r in await Db.q('SELECT name FROM inventory ORDER BY name')) '${r['name']}'];
    if (!ctx.mounted) return;
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
        context: ctx,
        builder: (d) => StatefulBuilder(
            builder: (d, set) => AlertDialog(
                  title: Text(it == null ? 'إضافة منتج جديد' : 'تعديل ${it['name']}'),
                  content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم المنتج *')),
                      const SizedBox(height: 8),
                      TextField(controller: price, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'السعر *')),
                      SwitchListTile(title: const Text('سريع التحضير'), value: fast, onChanged: (v) => set(() => fast = v)),
                      SwitchListTile(title: const Text('يمكن حذفه دائمًا'), value: always, onChanged: (v) => set(() => always = v)),
                      const Align(alignment: Alignment.centerRight, child: Text('المواد الخام المستهلكة لكل كوب/قطعة', style: TextStyle(color: gold))),
                      for (var k = 0; k < mats.length; k++)
                        Row(children: [
                          Expanded(child: Text('${mats[k]['material']}')),
                          SizedBox(
                              width: 70,
                              child: TextFormField(
                                  initialValue: '${mats[k]['quantity']}',
                                  keyboardType: TextInputType.number,
                                  onChanged: (v) => mats[k]['quantity'] = double.tryParse(v) ?? 0)),
                          IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => set(() => mats.removeAt(k))),
                        ]),
                      TextButton.icon(
                          icon: const Icon(Icons.add),
                          label: const Text('إضافة مادة خام'),
                          onPressed: () async {
                            final m = await pickOne(d, '-- اختر المادة الخام --', inv);
                            if (m != null) set(() => mats.add({'material': m, 'quantity': 1.0}));
                          }),
                    ]),
                  ),
                  actions: [
                    if (it != null && Session.isManager)
                      TextButton(
                          onPressed: () async {
                            if (await confirmDlg(d, 'حذف المنتج؟')) {
                              await Db.delete('items', 'id=?', [it['id']]);
                              if (d.mounted) Navigator.pop(d);
                            }
                          },
                          child: const Text('حذف')),
                    TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: () async {
                          final p = double.tryParse(price.text);
                          if (name.text.trim().isEmpty || p == null) return;
                          final vals = {'name': name.text.trim(), 'price': p, 'raw_materials': jsonEncode(mats), 'is_fast': fast ? 1 : 0, 'can_always_delete': always ? 1 : 0};
                          if (it == null) {
                            await Db.insert('items', {'id': newId('it_'), ...vals, 'sort_order': 0, 'fast_button_order': 0});
                          } else {
                            await Db.update('items', vals, 'id=?', [it['id']]);
                          }
                          if (d.mounted) Navigator.pop(d);
                        },
                        child: const Text('حفظ')),
                  ],
                )));
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM items ORDER BY is_fast DESC, name'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          final avg = l.isEmpty ? 0.0 : l.fold<double>(0, (a, i) => a + num0(i['price'])) / l.length;
          final linked = l.where((i) => parseJsonList('${i['raw_materials']}').isNotEmpty).length;
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(icon: const Icon(Icons.add), label: const Text('إضافة منتج'), onPressed: () => edit(ctx, null)),
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              Wrap(alignment: WrapAlignment.start, children: [
                sumCard('إجمالي المنتجات', '${l.length}', Icons.restaurant_menu),
                sumCard('مواد خام مرتبطة', '$linked', Icons.link),
                sumCard('متوسط السعر', money(avg), Icons.functions),
              ]),
              secTitle('قائمة المنتجات', Icons.list),
              for (final i in l)
                Card(
                  child: ListTile(
                    onTap: () => edit(ctx, i),
                    leading: Icon(int0(i['is_fast']) == 1 ? Icons.bolt : Icons.local_cafe, color: gold),
                    title: Text('${i['name']}'),
                    subtitle: Text(() {
                      final m = parseJsonList('${i['raw_materials']}');
                      return m.isEmpty ? 'لا توجد مواد خام' : 'يستهلك: ${m.map((e) => '${e['material']} ${e['quantity']}').join('، ')}';
                    }(), style: const TextStyle(fontSize: 11)),
                    trailing: Text(money(num0(i['price'])), style: const TextStyle(fontWeight: FontWeight.bold, color: gold)),
                  ),
                ),
            ]),
          );
        },
      ));
}

// ================= Employee consumption (استهلاك الموظفين) =================
class EmpConsumptionPage extends StatefulWidget {
  const EmpConsumptionPage({super.key});
  @override
  State<EmpConsumptionPage> createState() => _EmpConsumptionPageState();
}

class _EmpConsumptionPageState extends State<EmpConsumptionPage> {
  late String year = '${DateTime.now().year}', month = two(DateTime.now().month);

  Future<void> record(BuildContext ctx) async {
    final emps = await Db.q('SELECT employee_name FROM salary_employees ORDER BY employee_name');
    if (!ctx.mounted) return;
    final emp = await pickOne(ctx, 'اختر الموظف', [for (final e in emps) '${e['employee_name']}']);
    if (emp == null || !ctx.mounted) return;
    final items = await Db.q('SELECT name FROM items ORDER BY name');
    if (!ctx.mounted) return;
    final it = await pickOne(ctx, 'اختر الصنف', [for (final e in items) '${e['name']}']);
    if (it == null || !ctx.mounted) return;
    final q = int.tryParse(await askText(ctx, 'الكمية', num: true, init: '1') ?? '');
    if (q == null || q < 1) return;
    final now = DateTime.now();
    final lim = await Db.one('SELECT limit_value FROM employee_consumption_limits WHERE item_name=?', [it]);
    final used = await Db.one('SELECT COALESCE(SUM(quantity),0) s FROM employee_consumption WHERE employee_name=? AND item_name=? AND business_date=?', [emp, it, bizDate(now)]);
    if (lim != null && int0(used?['s']) + q > int0(lim['limit_value'])) {
      if (ctx.mounted) toast(ctx, 'تعدى الحد اليومي المسموح (${lim['limit_value']}) لهذا الصنف');
      return;
    }
    await Db.insert('employee_consumption', {
      'id': newId('ec_'), 'employee_name': emp, 'item_name': it, 'quantity': q, 'date': ymd(now), 'time': ts(now), 'consumed_by': Session.name,
      'shift_id': Session.shiftId, 'month': two(now.month), 'year': '${now.year}', 'business_date': bizDate(now),
    });
  }

  Future<void> limits(BuildContext ctx) async {
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
        context: ctx,
        builder: (d) => StatefulBuilder(builder: (d, set) {
              return FutureBuilder(
                  future: Db.q('SELECT * FROM employee_consumption_limits ORDER BY item_name'),
                  builder: (d, snap) => AlertDialog(
                        title: const Text('الحدود اليومية المسموحة'),
                        content: SizedBox(
                            width: double.maxFinite,
                            child: ListView(shrinkWrap: true, children: [
                              for (final l in snap.data ?? [])
                                ListTile(
                                    dense: true,
                                    title: Text('${l['item_name']}'),
                                    subtitle: Text('${l['limit_value']} / يوم'),
                                    trailing: IconButton(
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () async {
                                          await Db.d.delete('employee_consumption_limits', where: 'id=?', whereArgs: [l['id']]);
                                          set(() {});
                                        })),
                            ])),
                        actions: [
                          TextButton(
                              onPressed: () async {
                                final items = await Db.q('SELECT name FROM items ORDER BY name');
                                if (!d.mounted) return;
                                final it = await pickOne(d, 'الصنف', [for (final e in items) '${e['name']}']);
                                if (it == null || !d.mounted) return;
                                final v = int.tryParse(await askText(d, 'الحد اليومي', num: true, init: '1') ?? '');
                                if (v == null) return;
                                await Db.d.insert('employee_consumption_limits', {'item_name': it, 'limit_value': v, 'updated_at': ts(DateTime.now()), 'updated_by': Session.name},
                                    conflictAlgorithm: ConflictAlgorithm.replace);
                                set(() {});
                              },
                              child: const Text('إضافة/تحديث حد يومي')),
                          TextButton(onPressed: () => Navigator.pop(d), child: const Text('إغلاق')),
                        ],
                      ));
            }));
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM employee_consumption WHERE month=? AND year=? ORDER BY time DESC', [month, year]),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          final qty = l.fold<int>(0, (a, e) => a + int0(e['quantity']));
          final kinds = l.map((e) => e['item_name']).toSet().length;
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(icon: const Icon(Icons.add), label: const Text('تسجيل استهلاك'), onPressed: () => record(ctx)),
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              MonthBar(month, year, (m, y) => setState(() { month = m; year = y; })),
              Wrap(alignment: WrapAlignment.start, children: [
                sumCard('إجمالي الاستهلاك', '$qty', Icons.coffee),
                sumCard('عدد السجلات', '${l.length}', Icons.format_list_numbered),
                sumCard('الأصناف المحددة', '$kinds', Icons.category),
              ]),
              if (Session.isManager) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: OutlinedButton.icon(icon: const Icon(Icons.settings, color: gold), label: const Text('إدارة الحدود', style: TextStyle(color: Colors.white)), onPressed: () => limits(ctx))),
              secTitle('سجل الاستهلاك', Icons.history),
              if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد سجلات استهلاك'))),
              for (final e in l)
                Card(
                    child: ListTile(
                  title: Text('${e['employee_name']} - ${e['item_name']}'),
                  subtitle: Text('${e['time']} | ${e['consumed_by'] ?? ''}', style: const TextStyle(fontSize: 11)),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('x${e['quantity']}', style: const TextStyle(fontWeight: FontWeight.bold, color: gold)),
                    if (Session.isManager)
                      IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            if (await confirmDlg(ctx, 'حذف السجل؟')) await Db.delete('employee_consumption', 'id=?', [e['id']]);
                          }),
                  ]),
                )),
            ]),
          );
        },
      ));
}

// ================= Settings (الإعدادات) =================
Future<String> getSetting(String k, String def) async => '${(await Db.one('SELECT value FROM settings WHERE `key`=?', [k]))?['value'] ?? def}';
Future<void> putSetting(String k, String v) async {
  final ex = await Db.one('SELECT id FROM settings WHERE `key`=?', [k]);
  final now = ts(DateTime.now());
  if (ex == null) {
    await Db.insert('settings', {'key': k, 'value': v, 'created_at': now, 'updated_at': now});
  } else {
    await Db.update('settings', {'value': v, 'updated_at': now}, '`key`=?', [k]);
  }
  Db.changes.value++;
    DbChanges.bumpAll();
}

class SettingsHub extends StatelessWidget {
  const SettingsHub({super.key});
  @override
  Widget build(BuildContext c) => DefaultTabController(
        length: 6,
        animationDuration: Duration.zero,
        child: Column(children: [
          const TabBar(isScrollable: true, indicatorColor: gold, labelColor: gold, tabs: [
            Tab(text: 'عام'),
            Tab(text: 'الضريبة'),
            Tab(text: 'إدارة الطاولات'),
            Tab(text: 'إدارة المستخدمين'),
            Tab(text: 'المزامنة والنسخ الاحتياطي'),
            Tab(text: 'القهوجي والبوفيه'),
          ]),
          Expanded(child: TabBarView(children: [const _GeneralSettings(), const _TaxSettings(), const TablesAdminPage(), const UsersPage(), const SettingsPage(), const AssistantSettings()])),
        ]),
      );
}

class _GeneralSettings extends StatefulWidget {
  const _GeneralSettings();
  @override
  State<_GeneralSettings> createState() => _GeneralSettingsState();
}

class _GeneralSettingsState extends State<_GeneralSettings> {
  final site = TextEditingController(), cafe = TextEditingController(), cur = TextEditingController(), tz = TextEditingController(), foot = TextEditingController();
  @override
  void initState() {
    super.initState();
    () async {
      site.text = await getSetting('site_name', '');
      cafe.text = await getSetting('cafe_name', '');
      cur.text = await getSetting('currency', 'EGP');
      tz.text = await getSetting('timezone', 'Africa/Cairo');
      foot.text = await getSetting('footer_text', '');
      if (mounted) setState(() {});
    }();
  }

  @override
  Widget build(BuildContext c) => ListView(padding: const EdgeInsets.all(14), children: [
        ValueListenableBuilder<bool>(
            valueListenable: Prefs.reduceFx,
            builder: (c, on, _) => Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: luxGlass(r: 16, active: on),
                  child: SwitchListTile(
                    title: const Text('تقليل التأثيرات'),
                    subtitle: const Text('للموبايلات الضعيفة: بيقفل الحركة والشفافية والتوهج، التطبيق بيبقى أخف وأسرع'),
                    secondary: const Icon(Icons.speed, color: gold),
                    value: on,
                    onChanged: (v) => Prefs.setReduceFx(v),
                  ),
                )),
        ValueListenableBuilder<bool>(
            valueListenable: Prefs.offline,
            builder: (c, on, _) => Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: luxGlass(r: 16, active: on),
                  child: SwitchListTile(
                    title: const Text('تشغيل أوفلاين'),
                    subtitle: const Text('جهاز واحد. المزامنة تفضل بترفع الداتا على النت كنسخة احتياطية، بس مفيش حاجة بتستنى الشبكة: الوردية تفتح وتقفل محلياً، والتطبيق مبيجيبش داتا من السيرفر (الاسترجاع بيبقى بالاستيراد)، وتحديث التطبيق والقهوجي الذكي بيقفوا لحد ما ترجع تشيل العلامة.'),
                    secondary: Icon(on ? Icons.cloud_off : Icons.cloud_queue, color: gold),
                    value: on,
                    onChanged: (v) async {
                      await Prefs.setOffline(v);
                      if (c.mounted) toast(c, v ? 'أوفلاين شغال: جهاز واحد، والمزامنة بترفع بس' : 'رجع أونلاين: المزامنة الكاملة رجعت');
                    },
                  ),
                )),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(spacing: 10, runSpacing: 8, children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.save_alt, size: 18),
              label: const Text('تصدير قاعدة البيانات'),
              onPressed: () async {
                final path = await DbBackup.export();
                if (c.mounted) toast(c, 'اتعملت نسخة: ${path.split('/').last}');
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.restore, size: 18),
              label: const Text('استيراد قاعدة البيانات'),
              onPressed: () async {
                final ok = await confirmDlg(c, 'الاستيراد بيستبدل البيانات الحالية بالملف اللي هتختاره. بنعمل نسخة أمان من الحالية الأول. نكمل؟');
                if (ok != true) return;
                final err = await DbBackup.pickAndImport();
                if (!c.mounted) return;
                toast(c, err ?? 'تم الاستيراد. اقفل التطبيق وافتحه تاني.', ok: err == null);
              },
            ),
          ]),
        ),
        TextField(controller: site, decoration: const InputDecoration(labelText: 'اسم النظام')),
        const SizedBox(height: 10),
        TextField(controller: cafe, decoration: const InputDecoration(labelText: 'اسم الكافيه')),
        const SizedBox(height: 10),
        TextField(controller: cur, decoration: const InputDecoration(labelText: 'العملة')),
        const SizedBox(height: 10),
        TextField(controller: tz, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'المنطقة الزمنية')),
        const SizedBox(height: 10),
        TextField(controller: foot, decoration: const InputDecoration(labelText: 'نص التذييل')),
        const SizedBox(height: 14),
        FilledButton(
            onPressed: !Session.isManager
                ? null
                : () async {
                    await putSetting('site_name', site.text.trim());
                    await putSetting('cafe_name', cafe.text.trim());
                    await putSetting('currency', cur.text.trim());
                    await putSetting('timezone', tz.text.trim());
                    await putSetting('footer_text', foot.text.trim());
                    if (c.mounted) toast(c, 'تم حفظ الإعدادات العامة');
                  },
            child: const Text('حفظ الإعدادات العامة')),
      ]);
}

class _TaxSettings extends StatefulWidget {
  const _TaxSettings();
  @override
  State<_TaxSettings> createState() => _TaxSettingsState();
}

class _TaxSettingsState extends State<_TaxSettings> {
  bool on = false;
  final rate = TextEditingController();
  @override
  void initState() {
    super.initState();
    () async {
      on = await getSetting('tax_enabled', '0') == '1';
      rate.text = await getSetting('tax_rate', '14');
      if (mounted) setState(() {});
    }();
  }

  @override
  Widget build(BuildContext c) => ListView(padding: const EdgeInsets.all(14), children: [
        SwitchListTile(title: const Text('تفعيل الضريبة'), value: on, onChanged: (v) => setState(() => on = v)),
        TextField(controller: rate, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'نسبة الضريبة %')),
        const SizedBox(height: 14),
        FilledButton(
            onPressed: !Session.isManager
                ? null
                : () async {
                    await putSetting('tax_enabled', on ? '1' : '0');
                    await putSetting('tax_rate', rate.text.trim());
                    if (c.mounted) toast(c, 'تم حفظ إعدادات الضريبة');
                  },
            child: const Text('حفظ إعدادات الضريبة')),
      ]);
}

class TablesAdminPage extends StatelessWidget {
  const TablesAdminPage({super.key});
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM tables_config ORDER BY CAST(sort_order AS INTEGER), name'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(
                icon: const Icon(Icons.add),
                label: const Text('إضافة الطاولة'),
                onPressed: () async {
                  if (!Session.isManager) return toast(ctx, 'للمدير فقط');
                  final n = await askText(ctx, 'اسم الطاولة');
                  if (n == null || n.isEmpty || !ctx.mounted) return;
                  final t = await pickOne(ctx, 'النوع', ['عادية', 'إيجار']);
                  if (t == null || !ctx.mounted) return;
                  final mx = await Db.one('SELECT COALESCE(MAX(CAST(sort_order AS INTEGER)),0) n FROM tables_config');
                  final so = int.tryParse(await askText(ctx, 'ترتيب العرض', num: true, init: '${int0(mx?['n']) + 1}') ?? '') ?? int0(mx?['n']) + 1;
                  await Db.insert('tables_config', {
                    'id': newId('table_'), 'name': n, 'type': t == 'إيجار' ? 'rental' : 'regular', 'status': 'active', 'customer_name': '',
                    'sort_order': '$so', 'section': 'main', 'capacity': 4, 'is_active': 1,
                  });
                }),
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              secTitle('الطاولات الحالية', Icons.table_restaurant),
              for (final t in l)
                Card(
                  child: ListTile(
                    title: Text('${t['name']}'),
                    subtitle: Text('${t['type'] == 'rental' ? 'إيجار' : 'عادية'} | الترتيب ${t['sort_order']}', style: const TextStyle(fontSize: 11)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Switch(
                          value: int0(t['is_active']) == 1,
                          onChanged: Session.isManager ? (v) => Db.update('tables_config', {'is_active': v ? 1 : 0}, 'id=?', [t['id']]) : null),
                      if (Session.isManager)
                        IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              final o = await Db.one('SELECT COUNT(*) n FROM orders WHERE table_id=?', [t['id']]);
                              final r = await Db.one("SELECT COUNT(*) n FROM rental_tables WHERE table_id=? AND status='active'", [t['id']]);
                              if (int0(o?['n']) + int0(r?['n']) > 0) {
                                if (ctx.mounted) toast(ctx, 'لا يمكن حذف طاولة عليها طلبات أو إيجار نشط');
                                return;
                              }
                              if (ctx.mounted && await confirmDlg(ctx, 'حذف الطاولة؟')) await Db.delete('tables_config', 'id=?', [t['id']]);
                            }),
                    ]),
                  ),
                ),
            ]),
          );
        },
      ));
}

// ================= Dashboard (لوحة التحكم) =================
class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  Future<Map<String, dynamic>> load() async {
    final bd = bizDate();
    final st = await Biz.stats(bd);
    final now = DateTime.now();
    final b = parseTs(bd);
    final wStart = ymd(b.subtract(Duration(days: (b.weekday + 1) % 7)));
    final mStart = '${b.year}-${two(b.month)}-01';
    Future<Map<String, double>> range(String from) async {
      final s = await Db.one('SELECT COALESCE(SUM(price*quantity),0) t, COUNT(*) n FROM sales WHERE business_date>=? AND business_date<=?', [from, bd]);
      final e = await Db.one('SELECT COALESCE(SUM(amount),0) t FROM expenses WHERE business_date>=? AND business_date<=?', [from, bd]);
      final sa = await Db.one('SELECT COALESCE(SUM(paid_amount),0) t FROM salaries WHERE business_date>=? AND business_date<=?', [from, bd]);
      final sv = num0(s?['t']), ev = num0(e?['t']), sav = num0(sa?['t']);
      return {'sales': sv, 'exp': ev, 'sal': sav, 'net': sv - ev - sav, 'n': num0(s?['n'])};
    }
    final busy = await Db.one('SELECT COUNT(DISTINCT table_id) n FROM orders');
    final rent = await Db.one("SELECT COUNT(*) n FROM rental_tables WHERE status='active'");
    final low = await Db.one('SELECT COUNT(*) n FROM inventory WHERE COALESCE(min_stock,0)>0 AND stock<=min_stock');
    final cashiers = await Db.q('SELECT COALESCE(cashier_name,"-") c, SUM(price*quantity) t FROM sales WHERE business_date=? GROUP BY c ORDER BY t DESC', [bd]);
    final exps = await Db.q('SELECT * FROM expenses WHERE business_date=? ORDER BY time DESC LIMIT 20', [bd]);
    final sals = await Db.q('SELECT * FROM salaries WHERE business_date=? ORDER BY time DESC LIMIT 20', [bd]);
    return {
      'bd': bd, 'st': st, 'day': await range(bd), 'week': await range(wStart), 'month': await range(mStart),
      'busy': int0(busy?['n']) + int0(rent?['n']), 'low': int0(low?['n']), 'cashiers': cashiers, 'exps': exps, 'sals': sals, 'now': ts(now),
    };
  }

  Widget block(String title, Map<String, double> m) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Text(title, style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 15)),
            const Divider(color: Color(0x33D4AF37)),
            kvRow('إجمالي المبيعات', money(m['sales']!)),
            kvRow('المصروفات', money(m['exp']!), c: Colors.redAccent),
            kvRow('الرواتب المدفوعة', money(m['sal']!), c: Colors.orange),
            kvRow('صافي الإيراد', money(m['net']!), c: gold, bold: true),
          ]),
        ),
      );

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<Map<String, dynamic>>(
        future: load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
          final d = snap.data!;
          final st = d['st'] as Map<String, double>;
          return ListView(padding: const EdgeInsets.only(bottom: 30), children: [
            Padding(padding: const EdgeInsets.all(12), child: Text('وقت السيرفر: ${d['now']}  |  يوم العمل: ${d['bd']}', style: const TextStyle(color: Colors.white70, fontSize: 12))),
            Wrap(alignment: WrapAlignment.start, children: [
              sumCard('إجمالي المبيعات', money(st['total_sales']!), Icons.point_of_sale),
              sumCard('صافي الإيراد', money(st['net']!), Icons.savings),
              sumCard('المصروفات', money(st['expenses']!), Icons.money_off, color: Colors.redAccent),
              sumCard('الرواتب المدفوعة', money(st['salaries']!), Icons.badge, color: Colors.orange),
              sumCard('كاش البداية', money(st['start_cash']!), Icons.login),
              sumCard('الكاش المتوقع', money(st['expected']!), Icons.account_balance_wallet),
              sumCard('عدد عمليات البيع', '${st['count']!.toInt()}', Icons.receipt),
              sumCard('الطاولات المشغولة', '${d['busy']}', Icons.table_restaurant),
              sumCard('أصناف منخفضة', '${d['low']}', Icons.warning_amber, color: (d['low'] as int) > 0 ? Colors.redAccent : const Color(0xFF4CAF50)),
              sumCard('كاش', money(st['cash']!), Icons.payments),
              sumCard('بطاقة', money(st['card']!), Icons.credit_card),
              sumCard('تحويل', money(st['transfer']!), Icons.swap_horiz),
            ]),
            block('اليوم', d['day'] as Map<String, double>),
            block('الأسبوع الحالي', d['week'] as Map<String, double>),
            block('الشهر الحالي', d['month'] as Map<String, double>),
            secTitle('الكاشير', Icons.person),
            for (final r in d['cashiers'] as List<Map<String, Object?>>) Card(child: ListTile(dense: true, title: Text('${r['c']}'), trailing: Text(money(num0(r['t']))))),
            secTitle('مصروفات اليوم', Icons.money_off),
            if ((d['exps'] as List).isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('لا توجد مصروفات اليوم')),
            for (final r in d['exps'] as List<Map<String, Object?>>) Card(child: ListTile(dense: true, title: Text('${r['description']}'), trailing: Text(money(num0(r['amount']))))),
            secTitle('رواتب اليوم', Icons.badge),
            if ((d['sals'] as List).isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('لا توجد رواتب اليوم')),
            for (final r in d['sals'] as List<Map<String, Object?>>) Card(child: ListTile(dense: true, title: Text('${r['employee_name']}'), trailing: Text(money(num0(r['paid_amount']))))),
          ]);
        },
      ));
}

// ================= Activity logs (السجلات) =================
class ActivityLogsPage extends StatefulWidget {
  const ActivityLogsPage({super.key});
  @override
  State<ActivityLogsPage> createState() => _ActivityLogsPageState();
}

class _ActivityLogsPageState extends State<ActivityLogsPage> {
  String from = ymd(DateTime.now().subtract(const Duration(days: 7))), to = ymd(DateTime.now()), module = 'all';
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q("SELECT * FROM activity_logs WHERE created_at>=? AND created_at<=? ${module == 'all' ? '' : "AND module='$module'"} ORDER BY id DESC LIMIT 300", ['$from 00:00:00', '$to 23:59:59']),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          Widget dateBtn(String label, String v, void Function(String) set) => Expanded(
              child: OutlinedButton(
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10)),
                  onPressed: () async {
                    final p = await showDatePicker(context: ctx, initialDate: parseTs(v), firstDate: DateTime(2025), lastDate: DateTime.now().add(const Duration(days: 1)));
                    if (p != null) setState(() => set(ymd(p)));
                  },
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('$label: $v', maxLines: 1, style: const TextStyle(color: Colors.white, fontSize: 12)))));
          return ListView(children: [
            Padding(
                padding: const EdgeInsets.all(10),
                child: Row(children: [dateBtn('من', from, (v) => from = v), const SizedBox(width: 8), dateBtn('إلى', to, (v) => to = v)])),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: DropdownButtonFormField<String>(
                    value: module,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'القسم'),
                    items: [
                      const DropdownMenuItem(value: 'all', child: Text('كل الأقسام')),
                      for (final m in ['sales', 'expenses', 'salaries', 'shifts', 'inventory', 'products', 'treasury', 'suppliers', 'employee_consumption', 'tables', 'customers']) DropdownMenuItem(value: m, child: Text(m)),
                    ],
                    onChanged: (v) => setState(() => module = v!))),
            secTitle('سجل العمليات', Icons.history),
            if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد سجلات في الفترة المحددة'))),
            for (final r in l) Card(child: ListTile(dense: true, title: Text('${r['title']}'), subtitle: Text('${r['created_at']} | ${r['username'] ?? ''} | ${r['description'] ?? ''}', style: const TextStyle(fontSize: 11)))),
          ]);
        },
      ));
}

// ================= Reports (التقارير) =================
class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key});
  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late String year = '${DateTime.now().year}', month = two(DateTime.now().month);
  String type = 'daily';
  static const types = {
    'daily': 'التقرير اليومي', 'sales': 'المبيعات', 'products': 'المنتجات', 'customers': 'العملاء', 'expenses': 'المصروفات', 'salaries': 'الرواتب',
    'employee_consumption': 'استهلاك الموظفين', 'daily_consumption': 'استهلاك الخامات', 'inventory': 'المخزون', 'manager_revenue': 'إيراد المدير',
  };

  Future<(List<String>, List<List<String>>)> load() async {
    final like = '$year-$month-%';
    String n(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
    switch (type) {
      case 'sales':
        final r = await Db.q('SELECT * FROM sales WHERE business_date LIKE ? ORDER BY close_time DESC', [like]);
        return (['#', 'الترابيزة', 'الصنف', 'الكمية', 'السعر', 'الإجمالي', 'العميل', 'التاريخ'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['table_id'] ?? ''}', '${r[i]['item_name']}', '${r[i]['quantity']}', n(num0(r[i]['price'])), n(num0(r[i]['price']) * num0(r[i]['quantity'])), '${r[i]['customer_name'] ?? ''}', '${r[i]['close_time'] ?? ''}']]);
      case 'expenses':
        final r = await Db.q('SELECT * FROM expenses WHERE business_date LIKE ? ORDER BY time DESC', [like]);
        return (['#', 'الوصف', 'المبلغ', 'الوقت', 'الكاشير'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['description']}', n(num0(r[i]['amount'])), '${r[i]['time']}', '${r[i]['cashier'] ?? ''}']]);
      case 'salaries':
        final r = await Db.q('SELECT * FROM salaries WHERE business_date LIKE ? ORDER BY time DESC', [like]);
        return (['#', 'الموظف', 'الراتب الكلي', 'المدفوع', 'الحالة', 'التاريخ'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['employee_name']}', n(num0(r[i]['amount'])), n(num0(r[i]['paid_amount'])), '${r[i]['status'] ?? ''}', '${r[i]['date'] ?? ''}']]);
      case 'products':
        final r = await Db.q('SELECT item_name, SUM(quantity) q, SUM(price*quantity) t FROM sales WHERE business_date LIKE ? GROUP BY item_name ORDER BY t DESC', [like]);
        return (['#', 'المنتج', 'الكمية المباعة', 'إجمالي المبيعات'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['item_name']}', n(num0(r[i]['q'])), n(num0(r[i]['t']))]]);
      case 'customers':
        final r = await Db.q("SELECT customer_name, SUM(price*quantity) t, COUNT(*) c FROM sales WHERE business_date LIKE ? AND COALESCE(customer_name,'')<>'' GROUP BY customer_name ORDER BY t DESC", [like]);
        return (['#', 'العميل', 'إجمالي ما صرف', 'عدد الطلبات'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['customer_name']}', n(num0(r[i]['t'])), '${r[i]['c']}']]);
      case 'employee_consumption':
        final r = await Db.q('SELECT employee_name, item_name, SUM(quantity) q, date FROM employee_consumption WHERE business_date LIKE ? GROUP BY employee_name, item_name, date ORDER BY date DESC', [like]);
        return (['#', 'الموظف', 'الصنف', 'الكمية', 'التاريخ'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['employee_name']}', '${r[i]['item_name']}', n(num0(r[i]['q'])), '${r[i]['date']}']]);
      case 'daily_consumption':
        final r = await Db.q('SELECT * FROM daily_consumption WHERE date LIKE ? ORDER BY date DESC', [like]);
        return (['#', 'التاريخ', 'الخامة', 'الاستهلاك'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['date']}', '${r[i]['material']}', n(num0(r[i]['total']))]]);
      case 'inventory':
        final r = await Db.q('SELECT * FROM inventory ORDER BY name');
        return (['#', 'الصنف', 'المخزون', 'الحد الأدنى', 'الوحدة', 'متوسط التكلفة'], [for (var i = 0; i < r.length; i++) ['${i + 1}', '${r[i]['name']}', n(num0(r[i]['stock'])), n(num0(r[i]['min_stock'])), '${r[i]['unit'] ?? ''}', n(num0(r[i]['avg_cost']))]]);
      case 'manager_revenue':
        final days = <String>{};
        for (final t in ['sales', 'expenses', 'salaries']) {
          for (final r in await Db.q('SELECT DISTINCT business_date d FROM $t WHERE business_date LIKE ?', [like])) {
            if (r['d'] != null) days.add('${r['d']}');
          }
        }
        final recv = {for (final r in await Db.q('SELECT business_date FROM admin_received_days WHERE received=1')) '${r['business_date']}'};
        final rows = <List<String>>[];
        for (final d in (days.toList()..sort())) {
          final s = await Biz.stats(d);
          final sh = await Db.one('SELECT cashier_name FROM shifts WHERE business_date=? LIMIT 1', [d]);
          rows.add([d, '${sh?['cashier_name'] ?? '—'}', n(s['start_cash']!), n(s['total_sales']!), n(s['expenses']!), n(s['salaries']!), n(s['net']!), recv.contains(d) ? 'تم الاستلام' : 'لم يستلم']);
        }
        return (['التاريخ', 'الكاشير', 'كاش البداية', 'المبيعات', 'المصروفات', 'الرواتب', 'الصافي', 'الاستلام'], rows);
      default: // daily
        final days = <String>{};
        for (final t in ['sales', 'expenses', 'salaries']) {
          for (final r in await Db.q('SELECT DISTINCT business_date d FROM $t WHERE business_date LIKE ?', [like])) {
            if (r['d'] != null) days.add('${r['d']}');
          }
        }
        final rows = <List<String>>[];
        for (final d in (days.toList()..sort())) {
          final s = await Biz.stats(d);
          rows.add([d, n(s['start_cash']!), n(s['total_sales']!), n(s['expenses']!), n(s['salaries']!), n(s['net']!)]);
        }
        return (['التاريخ', 'كاش البداية', 'المبيعات', 'المصروفات', 'الرواتب', 'الصافي'], rows);
    }
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<(List<String>, List<List<String>>)>(
        future: load(),
        builder: (ctx, snap) {
          final h = snap.data?.$1 ?? [], rows = snap.data?.$2 ?? [];
          return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
                child: DropdownButtonFormField<String>(
                    value: type,
                    decoration: const InputDecoration(labelText: 'نوع التقرير'),
                    items: [for (final e in types.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                    onChanged: (v) => setState(() => type = v!))),
            MonthBar(month, year, (m, y) => setState(() { month = m; year = y; })),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(children: [
                  Expanded(child: Text('${types[type]} - ${rows.length} صف', style: const TextStyle(color: gold, fontWeight: FontWeight.bold))),
                  OutlinedButton.icon(
                      icon: const Icon(Icons.copy, color: gold, size: 18),
                      label: const Text('نسخ CSV', style: TextStyle(color: Colors.white)),
                      onPressed: () async {
                        final b = StringBuffer()..writeln(h.join(','));
                        for (final r in rows) {
                          b.writeln(r.map((e) => '"${e.replaceAll('"', '""')}"').join(','));
                        }
                        await Clipboard.setData(ClipboardData(text: b.toString()));
                        if (ctx.mounted) toast(ctx, 'تم نسخ التقرير CSV');
                      }),
                ])),
            if (!snap.hasData) const Padding(padding: EdgeInsets.all(30), child: Center(child: StaticSpinner(size: 26))),
            if (snap.hasData && rows.isEmpty) const Padding(padding: EdgeInsets.all(30), child: Center(child: Text('لا توجد بيانات'))),
            if (rows.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: DataTable(
                    headingRowHeight: 40,
                    dataRowMinHeight: 34,
                    dataRowMaxHeight: 40,
                    columnSpacing: 18,
                    headingTextStyle: const TextStyle(color: gold, fontWeight: FontWeight.bold),
                    columns: [for (final x in h) DataColumn(label: Text(x))],
                    rows: [for (final r in rows.take(500)) DataRow(cells: [for (final x in r) DataCell(Text(x, style: const TextStyle(fontSize: 12)))])],
                  ),
                ),
              ),
          ]);
        },
      ));
}
