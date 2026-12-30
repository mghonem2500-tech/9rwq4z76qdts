import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'core.dart';
import 'extras.dart';
import 'scan.dart';
import 'pages.dart';
import 'dart:io';
import 'dart:convert';
import 'purchases_extra.dart';

Widget secTitle(String t, IconData ic) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
      child: Row(children: [Icon(ic, color: gold, size: 20), const SizedBox(width: 8), Expanded(child: Text(t, style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16)))]),
    );

Widget kvRow(String k, String v, {Color? c, bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(k, style: const TextStyle(color: Colors.white70))),
        Text(v, style: TextStyle(color: c ?? Colors.white, fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
      ]),
    );

Widget sumCard(String t, String v, IconData ic, {Color color = gold}) => Builder(
    builder: (ctx) => Container(
          width: (MediaQuery.of(ctx).size.width - 44) / 2,
          margin: const EdgeInsets.all(4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF2E2118)]),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0x66D4AF37))),
          child: Row(children: [
            Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: color.withOpacity(.15), shape: BoxShape.circle),
                child: Icon(ic, color: color, size: 20)),
            const SizedBox(width: 10),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: Text(v, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold))),
            ])),
          ]),
        ));

// ================= Treasury (الخزنة الرئيسية) =================
class TreasuryPage extends StatefulWidget {
  const TreasuryPage({super.key});
  @override
  State<TreasuryPage> createState() => _TreasuryPageState();
}

class _TreasuryPageState extends State<TreasuryPage> {
  late String year = '${DateTime.now().year}', month = two(DateTime.now().month);
  static const mn = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];

  Future<Map<String, dynamic>> load() async {
    final like = '$year-$month-%';
    final days = <String>{};
    for (final t in ['sales', 'expenses', 'salaries']) {
      for (final r in await Db.q('SELECT DISTINCT business_date d FROM $t WHERE business_date LIKE ?', [like])) {
        if (r['d'] != null) days.add('${r['d']}');
      }
    }
    final recv = {for (final r in await Db.q('SELECT business_date FROM admin_received_days WHERE received=1')) '${r['business_date']}'};
    final shifts = <String, String>{};
    for (final r in await Db.q('SELECT business_date, cashier_name FROM shifts WHERE business_date LIKE ?', [like])) {
      shifts['${r['business_date']}'] = '${r['cashier_name']}';
    }
    final list = <Map<String, dynamic>>[];
    double got = 0, pend = 0;
    for (final d in (days.toList()..sort())) {
      final s = await Biz.stats(d);
      final net = s['net']!;
      final isR = recv.contains(d);
      isR ? got += net : pend += net;
      list.add({'d': d, 'cashier': shifts[d] ?? '—', 's': s, 'net': net, 'recv': isR});
    }
    final ae = await Db.q('SELECT * FROM admin_expenses WHERE month=? AND year=? ORDER BY date DESC', [month, year]);
    final aeTot = ae.fold<double>(0, (a, e) => a + num0(e['amount']));
    return {'days': list, 'got': got, 'pend': pend, 'ae': ae, 'aeTot': aeTot};
  }

  Future<void> toggle(String d, bool cur) async {
    final now = ts(DateTime.now());
    await Db.insert('admin_received_days', {'business_date': d, 'received': cur ? 0 : 1, 'received_at': now, 'received_by': Session.name}, idCol: 'business_date', conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<Map<String, dynamic>>(
        future: load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
          final d = snap.data!;
          final days = d['days'] as List<Map<String, dynamic>>;
          final ae = d['ae'] as List<Map<String, Object?>>;
          final got = d['got'] as double, pend = d['pend'] as double, aeTot = d['aeTot'] as double;
          return ListView(padding: const EdgeInsets.only(bottom: 80), children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                Expanded(
                    child: DropdownButtonFormField<String>(
                        value: month,
                        decoration: const InputDecoration(labelText: 'الشهر'),
                        items: [for (var i = 1; i <= 12; i++) DropdownMenuItem(value: two(i), child: Text(mn[i - 1]))],
                        onChanged: (v) => setState(() => month = v!))),
                const SizedBox(width: 8),
                Expanded(
                    child: DropdownButtonFormField<String>(
                        value: year,
                        decoration: const InputDecoration(labelText: 'السنة'),
                        items: [for (var y = DateTime.now().year; y >= 2025; y--) DropdownMenuItem(value: '$y', child: Text('$y'))],
                        onChanged: (v) => setState(() => year = v!))),
              ]),
            ),
            Wrap(alignment: WrapAlignment.start, children: [
              sumCard('إجمالي صافي الشهر', money(got + pend), Icons.account_balance),
              sumCard('تم استلامه', money(got), Icons.check_circle, color: const Color(0xFF4CAF50)),
              sumCard('لم يستلم بعد', money(pend), Icons.hourglass_bottom, color: Colors.orange),
              sumCard('مصروفات إدارية', money(aeTot), Icons.receipt, color: Colors.redAccent),
              sumCard('صافي المدير', money(got - aeTot), Icons.savings),
            ]),
            secTitle('تفاصيل الأيام - اضغط للتأكيد أو التراجع عن الاستلام', Icons.calendar_month),
            if (days.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد أيام في هذا الشهر'))),
            for (final x in days)
              Card(
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => toggle(x['d'], x['recv']),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(children: [
                      Row(children: [
                        Text(x['d'], style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 15)),
                        const SizedBox(width: 8),
                        Text('${x['cashier']}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        const Spacer(),
                        Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(color: x['recv'] ? const Color(0xFF2E9E3E) : const Color(0xFF8A5A14), borderRadius: BorderRadius.circular(20)),
                            child: Text(x['recv'] ? 'تم الاستلام' : 'لم يستلم', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
                      ]),
                      const Divider(color: Color(0x33D4AF37)),
                      kvRow('كاش البداية', money(x['s']['start_cash'])),
                      kvRow('إجمالي المبيعات', money(x['s']['total_sales'])),
                      kvRow('المصروفات', '- ${money(x['s']['expenses'])}', c: Colors.redAccent),
                      kvRow('الرواتب', '- ${money(x['s']['salaries'])}', c: Colors.redAccent),
                      kvRow('صافي اليوم', money(x['net']), c: gold, bold: true),
                    ]),
                  ),
                ),
              ),
            secTitle('المصروفات الإدارية', Icons.receipt_long),
            if (ae.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('لا توجد مصروفات إدارية')),
            for (final e in ae)
              Card(
                child: ListTile(
                  title: Text('${e['description']}'),
                  subtitle: Text('${e['date']}'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(money(num0(e['amount'])), style: const TextStyle(fontWeight: FontWeight.bold)),
                    if (Session.isManager)
                      IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            if (await confirmDlg(ctx, 'حذف المصروف الإداري؟')) await Db.delete('admin_expenses', 'id=?', [e['id']]);
                          }),
                  ]),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('إضافة مصروف إداري'),
                  onPressed: () async {
                    final desc = await askText(ctx, 'وصف المصروف');
                    if (desc == null || desc.isEmpty || !ctx.mounted) return;
                    final amt = double.tryParse(await askText(ctx, 'المبلغ', num: true) ?? '');
                    if (amt == null) return;
                    final now = DateTime.now();
                    await Db.insert('admin_expenses', {
                      'id': newId('adm_'), 'amount': amt, 'description': desc, 'date': ts(now), 'shift_id': Session.shiftId,
                      'month': two(now.month), 'year': '${now.year}', 'business_date': bizDate(now),
                    });
                  }),
            ),
          ]);
        },
      ));
}

// ================= Sales summary (ملخص المبيعات) =================
class SalesSummaryPage extends StatefulWidget {
  const SalesSummaryPage({super.key});
  @override
  State<SalesSummaryPage> createState() => _SalesSummaryPageState();
}

class _SalesSummaryPageState extends State<SalesSummaryPage> {
  String date = bizDate();

  Future<Map<String, dynamic>> load() async {
    final sales = await Db.q('SELECT * FROM sales WHERE business_date=? ORDER BY close_time DESC', [date]);
    final ret = await Db.q('SELECT * FROM sales_returns WHERE business_date=? ORDER BY returned_at DESC', [date]);
    final exp = await Db.q('SELECT * FROM expenses WHERE business_date=? ORDER BY time DESC', [date]);
    final sal = await Db.q('SELECT * FROM salaries WHERE business_date=? AND COALESCE(paid_amount,0)>0 ORDER BY time DESC', [date]);
    final st = await Biz.stats(date);
    // item cost = sum(raw material qty * inventory avg_cost)
    final costs = <String, double>{};
    final inv = {for (final r in await Db.q('SELECT name, avg_cost FROM inventory')) '${r['name']}': num0(r['avg_cost'])};
    for (final r in await Db.q('SELECT name, raw_materials FROM items')) {
      var c = 0.0;
      for (final m in parseJsonList('${r['raw_materials']}')) {
        if (m is Map) c += num0(m['quantity'] ?? m['qty']) * (inv['${m['material']}'] ?? 0);
      }
      costs['${r['name']}'] = c;
    }
    final byItem = <String, List<double>>{};
    for (final s in sales) {
      final e = byItem.putIfAbsent('${s['item_name']}', () => [0, 0]);
      e[0] += num0(s['quantity']);
      e[1] += num0(s['price']) * num0(s['quantity']);
    }
    return {'sales': sales, 'ret': ret, 'exp': exp, 'sal': sal, 'st': st, 'costs': costs, 'byItem': byItem};
  }

  Future<void> doReturn(Map<String, Object?> s) async {
    final q = int.tryParse(await askText(context, 'الكمية المرتجعة (المتاح ${s['quantity']})', num: true, init: '1') ?? '');
    if (q == null || q < 1 || q > int0(s['quantity'])) return;
    if (!mounted) return;
    final reason = await askText(context, 'السبب (اختياري)') ?? '';
    final now = DateTime.now();
    final price = num0(s['price']);
    await Db.insert('sales_returns', {
      'id': newId('ret_'), 'sale_id': s['id'], 'table_id': s['table_id'], 'item_name': s['item_name'], 'customer_name': s['customer_name'],
      'cashier_name': s['cashier_name'], 'returned_by': Session.name, 'payment_method': s['payment_method'], 'unit_price': price,
      'returned_quantity': q, 'returned_total': price * q, 'reason': reason, 'shift_id': Session.shiftId, 'business_date': date,
      'returned_at': ts(now), 'created_at': ts(now),
    });
    final left = int0(s['quantity']) - q;
    if (left <= 0) {
      await Db.delete('sales', 'id=?', [s['id']]);
    } else {
      await Db.update('sales', {'quantity': left}, 'id=?', [s['id']]);
    }
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<Map<String, dynamic>>(
        future: load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
          final d = snap.data!;
          final sales = d['sales'] as List<Map<String, Object?>>;
          final ret = d['ret'] as List<Map<String, Object?>>;
          final exp = d['exp'] as List<Map<String, Object?>>;
          final sal = d['sal'] as List<Map<String, Object?>>;
          final st = d['st'] as Map<String, double>;
          final costs = d['costs'] as Map<String, double>;
          final byItem = d['byItem'] as Map<String, List<double>>;
          double cost = 0;
          for (final e in byItem.entries) {
            cost += (costs[e.key] ?? 0) * e.value[0];
          }
          return ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: OutlinedButton.icon(
                  icon: const Icon(Icons.event, color: gold),
                  label: Text('التاريخ: $date', style: const TextStyle(color: Colors.white)),
                  onPressed: () async {
                    final p = await showDatePicker(context: ctx, initialDate: parseTs(date), firstDate: DateTime(2025), lastDate: DateTime.now().add(const Duration(days: 1)));
                    if (p != null) setState(() => date = ymd(p));
                  }),
            ),
            Wrap(alignment: WrapAlignment.start, children: [
              sumCard('مبيعات عادية', money(st['total_sales']!), Icons.point_of_sale),
              sumCard('مصروفات', money(st['expenses']!), Icons.money_off, color: Colors.redAccent),
              sumCard('رواتب مدفوعة', money(st['salaries']!), Icons.badge, color: Colors.orange),
              sumCard('كاش البداية', money(st['start_cash']!), Icons.login),
              sumCard('كاش النهاية', money(st['expected']!), Icons.logout),
              sumCard('هامش الربح', money(st['total_sales']! - cost), Icons.trending_up, color: const Color(0xFF4CAF50)),
              sumCard('صافي هامش الربح', money(st['total_sales']! - cost - st['expenses']! - st['salaries']!), Icons.savings),
            ]),
            secTitle('تفاصيل المبيعات (${sales.length} عملية)', Icons.receipt_long),
            if (sales.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد مبيعات في هذا اليوم')),
            for (final s in sales)
              Card(
                child: ListTile(
                  title: Text('${s['item_name']}  x${s['quantity']}'),
                  subtitle: Text('${s['customer_name'] ?? ''} ${s['cashier_name'] ?? ''} | ${s['payment_method'] ?? ''} | ${'${s['close_time']}'.length >= 16 ? '${s['close_time']}'.substring(11, 16) : ''}'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(money(num0(s['price']) * num0(s['quantity'])), style: const TextStyle(fontWeight: FontWeight.bold)),
                    if (Session.isManager) IconButton(icon: const Icon(Icons.undo, color: gold), tooltip: 'ارجاع', onPressed: () => doReturn(s)),
                  ]),
                ),
              ),
            secTitle('تحليل تكلفة وربحية الأصناف', Icons.analytics),
            for (final e in byItem.entries)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(children: [
                    Row(children: [Expanded(child: Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold))), Text('x${e.value[0].toInt()}')]),
                    kvRow('الإيراد', money(e.value[1])),
                    kvRow('التكلفة', money((costs[e.key] ?? 0) * e.value[0])),
                    kvRow('صافي ربح الصنف', money(e.value[1] - (costs[e.key] ?? 0) * e.value[0]), c: gold, bold: true),
                  ]),
                ),
              ),
            secTitle('مرتجعات المبيعات', Icons.undo),
            if (ret.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد مرتجعات مسجلة في هذا اليوم')),
            for (final r in ret) Card(child: ListTile(title: Text('${r['item_name']} x${r['returned_quantity']}'), subtitle: Text('${r['returned_by'] ?? ''} ${r['reason'] ?? ''}'), trailing: Text(money(num0(r['returned_total']))))),
            secTitle('المصروفات', Icons.money_off),
            if (exp.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد مصروفات في هذا اليوم')),
            for (final r in exp) Card(child: ListTile(title: Text('${r['description']}'), subtitle: Text('${r['time']}'), trailing: Text(money(num0(r['amount']))))),
            secTitle('الرواتب المدفوعة', Icons.badge),
            if (sal.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد رواتب مدفوعة في هذا اليوم')),
            for (final r in sal) Card(child: ListTile(title: Text('${r['employee_name']}'), subtitle: Text('${r['date'] ?? ''}'), trailing: Text(money(num0(r['paid_amount']))))),
          ]);
        },
      ));
}

// ================= Purchases (المشتريات) =================
class PurchasesPage extends StatefulWidget {
  const PurchasesPage({super.key});
  @override
  State<PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends State<PurchasesPage> {
  Future<List<List<Map<String, Object?>>>> _load() => Future.wait([
        Db.q('SELECT i.*, (SELECT name FROM suppliers s WHERE s.id=i.supplier_id) sname FROM supplier_invoices i ORDER BY invoice_date DESC, created_at DESC LIMIT 100'),
        Db.q('SELECT p.*, (SELECT name FROM suppliers s WHERE s.id=p.supplier_id) sname FROM supplier_payments p ORDER BY paid_at DESC LIMIT 100'),
        Db.q('SELECT r.*, (SELECT name FROM suppliers s WHERE s.id=r.supplier_id) sname FROM purchase_returns r ORDER BY return_date DESC LIMIT 100'),
        Db.q('SELECT * FROM inventory WHERE COALESCE(stock,0) <= COALESCE(min_stock,0) AND COALESCE(min_stock,0)>0 ORDER BY name'),
        Db.q('SELECT s.id, s.name, COALESCE((SELECT SUM(total_amount-paid_amount) FROM supplier_invoices i WHERE i.supplier_id=s.id),0) - COALESCE((SELECT SUM(total_amount) FROM purchase_returns r WHERE r.supplier_id=s.id),0) due FROM suppliers s ORDER BY due DESC, s.name'),
      ]);

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<List<List<Map<String, Object?>>>>(
        future: _load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
          final inv = snap.data![0], pay = snap.data![1], ret = snap.data![2], low = snap.data![3], sups = snap.data![4];
          final tot = inv.fold<double>(0, (a, e) => a + num0(e['total_amount']));
          final paid = inv.fold<double>(0, (a, e) => a + num0(e['paid_amount']));
          final owing = sups.where((s) => num0(s['due']) > 0.5).toList();
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(
                onPressed: () => newPurchaseInvoice(ctx),
                icon: const Icon(Icons.add),
                label: const Text('فاتورة مشتريات')),
            body: ListView(padding: const EdgeInsets.only(bottom: 96), children: [
              Wrap(alignment: WrapAlignment.start, children: [
                sumCard('عدد الفواتير', '${inv.length}', Icons.description),
                sumCard('إجمالي الفواتير', money(tot), Icons.summarize),
                sumCard('المدفوع', money(paid), Icons.payments, color: const Color(0xFF4CAF50)),
                InkWell(onTap: () => showRemainingSuppliers(ctx), child: sumCard('المتبقي', money(tot - paid), Icons.pending_actions, color: Colors.orange)),
              ]),
              if (owing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                  child: InkWell(
                    onTap: () => showRemainingSuppliers(ctx),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.orange.withOpacity(.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.orange.withOpacity(.5))),
                      child: Row(children: [
                        const Icon(Icons.account_balance_wallet, color: Colors.orange, size: 20),
                        const SizedBox(width: 8),
                        Expanded(child: Text('عليك ${money(owing.fold<double>(0, (a, e) => a + num0(e['due'])))} لـ ${owing.length} مورد', style: const TextStyle(fontWeight: FontWeight.bold))),
                        const Text('اعرض', style: TextStyle(color: Colors.orange, fontSize: 12)),
                        const Icon(Icons.chevron_left, color: Colors.orange, size: 18),
                      ]),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(
                      onPressed: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => const PurchaseOrdersPage())),
                      icon: const Icon(Icons.assignment_outlined, size: 18),
                      label: const Text('أوامر الشراء')),
                  OutlinedButton.icon(
                      onPressed: () => newPurchaseReturn(ctx),
                      icon: const Icon(Icons.undo, size: 18),
                      label: const Text('مرتجع مشتريات')),
                  OutlinedButton.icon(
                      onPressed: () => pickSupplierStatement(ctx),
                      icon: const Icon(Icons.receipt_long, size: 18),
                      label: const Text('كشف حساب مورد')),
                ]),
              ),
              secTitle('فواتير الموردين', Icons.receipt_long),
              if (inv.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد فواتير موردين مسجلة')),
              for (final i in inv) _invoiceTile(ctx, i),
              secTitle('سجل الدفعات', Icons.payments),
              if (pay.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد دفعات مسجلة')),
              for (final p in pay) Card(child: ListTile(dense: true, title: Text('${p['sname'] ?? ''}'), subtitle: Text('${p['paid_at']} ${p['paid_by'] ?? ''}'), trailing: Text(money(num0(p['amount']))))),
              secTitle('مرتجعات الموردين', Icons.undo),
              if (ret.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد مرتجعات مسجلة')),
              for (final r in ret) Card(child: ListTile(dense: true, title: Text('${r['sname'] ?? ''}'), subtitle: Text('${r['return_date']} ${r['return_type'] ?? ''}'), trailing: Text(money(num0(r['total_amount']))))),
              secTitle('نواقص (أصناف أقل من الحد الأدنى)', Icons.warning_amber),
              if (low.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('لا توجد أصناف ناقصة حالياً')),
              for (final l in low)
                Card(child: ListTile(dense: true, title: Text('${l['name']}'), subtitle: Text('الحد الأدنى ${l['min_stock']} ${l['unit'] ?? ''}'), trailing: Text('${l['stock']}', style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)))),
            ]),
          );
        },
      ));

  Widget _invoiceTile(BuildContext ctx, Map<String, Object?> i) {
    final rest = num0(i['total_amount']) - num0(i['paid_amount']);
    final img = '${i['image_path'] ?? ''}';
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: gold.withOpacity(.15),
          backgroundImage: img.isNotEmpty && File(img).existsSync() ? FileImage(File(img)) : null,
          child: img.isEmpty || !File(img).existsSync() ? const Icon(Icons.receipt_long, color: gold) : null,
        ),
        title: Text('${i['sname'] ?? ''}'),
        subtitle: Text('${i['invoice_date']}  مدفوع ${money(num0(i['paid_amount']))}'),
        trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(money(num0(i['total_amount'])), style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(rest <= 0.5 ? 'مدفوعة' : 'متبقي ${money(rest)}', style: TextStyle(fontSize: 11, color: rest <= 0.5 ? const Color(0xFF4CAF50) : Colors.orange)),
        ]),
        onTap: () => invoiceDetail(ctx, i),
      ),
    );
  }

  // ---------- invoice detail ----------
  void invoiceDetail(BuildContext ctx, Map<String, Object?> i) {
    final rest = num0(i['total_amount']) - num0(i['paid_amount']);
    final canEdit = Session.role == 'admin' && '${i['invoice_date']}' == ymd(DateTime.now());
    final img = '${i['image_path'] ?? ''}';
    List<Map<String, Object?>> lines = [];
    try {
      final raw = jsonDecode('${i['items_json'] ?? '[]'}');
      if (raw is List) lines = raw.whereType<Map>().map((e) => e.cast<String, Object?>()).toList();
    } catch (_) {}
    showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
      context: ctx,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF241912),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (d) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.receipt_long, color: gold),
                const SizedBox(width: 8),
                Expanded(child: Text('فاتورة ${i['sname'] ?? ''}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: gold))),
                Text('${i['invoice_date']}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _kv('الإجمالي', money(num0(i['total_amount'])))),
                Expanded(child: _kv('المدفوع', money(num0(i['paid_amount'])))),
                Expanded(child: _kv('المتبقي', money(rest))),
              ]),
              if ('${i['notes'] ?? ''}'.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('ملاحظات: ${i['notes']}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
              ],
              const SizedBox(height: 12),
              const Text('محتويات الفاتورة', style: TextStyle(color: gold, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              if (lines.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('مفيش أصناف مسجلة على الفاتورة دي', style: TextStyle(color: Colors.white54, fontSize: 13))),
              for (final l in lines)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${l['name'] ?? l['item_name'] ?? l['item'] ?? ''}'),
                  subtitle: Text('${l['qty'] ?? l['quantity'] ?? 1} × ${money(num0(l['price'] ?? l['unit_price']))}'),
                  trailing: Text(money(num0(l['total'] ?? (num0(l['qty'] ?? l['quantity'] ?? 1) * num0(l['price'] ?? l['unit_price']))))), 
                ),
              if (img.isNotEmpty && File(img).existsSync()) ...[
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () => showDialog(animationStyle: AnimationStyle.noAnimation, context: ctx, builder: (x) => Dialog(child: InteractiveViewer(child: Image.file(File(img))))),
                  child: ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.file(File(img), height: 180, width: double.infinity, fit: BoxFit.cover)),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (rest > 0.5)
                  FilledButton.icon(
                      onPressed: () async {
                        Navigator.pop(d);
                        await paySupplierInvoice(ctx, i);
                      },
                      icon: const Icon(Icons.payments, size: 18),
                      label: const Text('سداد')),
                OutlinedButton.icon(
                    onPressed: canEdit
                        ? () async {
                            Navigator.pop(d);
                            await editPurchaseInvoice(ctx, i);
                          }
                        : null,
                    icon: const Icon(Icons.edit, size: 18),
                    label: Text(canEdit ? 'تعديل' : 'التعديل مقفول (أدمن وفي نفس اليوم)')),
                OutlinedButton.icon(
                    onPressed: () async {
                      Navigator.pop(d);
                      final p = await scanDocument(ctx, prefix: 'inv_${i['id']}');
                      if (p == null) return;
                      await Db.update('supplier_invoices', {'image_path': p}, 'id=?', [i['id']], rowId: '${i['id']}');
                      if (ctx.mounted) toast(ctx, 'تم تحديث صورة الفاتورة');
                    },
                    icon: const Icon(Icons.photo_camera, size: 18),
                    label: Text(img.isEmpty ? 'إضافة صورة' : 'تبديل الصورة')),
                if (canEdit)
                  OutlinedButton.icon(
                      onPressed: () async {
                        if (!await confirmDlg(ctx, 'حذف الفاتورة نهائياً؟')) return;
                        Navigator.pop(d);
                        await Db.delete('supplier_invoices', 'id=?', [i['id']]);
                        if (ctx.mounted) toast(ctx, 'تم حذف الفاتورة');
                      },
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('حذف')),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _kv(String k, String v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(k, style: const TextStyle(color: Colors.white54, fontSize: 11)),
        Text(v, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
      ]);

}

// ---------- pay one invoice ----------
Future<void> paySupplierInvoice(BuildContext ctx, Map<String, Object?> i) async {
  final rest = num0(i['total_amount']) - num0(i['paid_amount']);
  final a = double.tryParse(await askText(ctx, 'مبلغ السداد (المتبقي ${money(rest)})', num: true, init: rest.toStringAsFixed(0)) ?? '');
  if (a == null || a <= 0 || !ctx.mounted) return;
  final now = DateTime.now();
  await Db.update('supplier_invoices', {'paid_amount': num0(i['paid_amount']) + a}, 'id=?', [i['id']], rowId: '${i['id']}');
  await Db.insert('supplier_payments', {'id': newId('pay_'), 'invoice_id': i['id'], 'supplier_id': i['supplier_id'], 'amount': a, 'paid_by': Session.name, 'paid_at': ts(now), 'notes': ''});
  final sup = await Db.one('SELECT name FROM suppliers WHERE id=?', [i['supplier_id']]);
  await adminExpenseForPayment('${sup?['name'] ?? ''}', a, '${i['invoice_date']}', 'p_${i['id']}_${now.microsecondsSinceEpoch}');
  if (ctx.mounted) toast(ctx, 'تم سداد ${money(a)}');
}

/// Every supplier we still owe, one under the other, each with a Pay button.
void showRemainingSuppliers(BuildContext ctx) {
  showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF241912),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (d) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Icon(Icons.account_balance_wallet, color: gold),
            const SizedBox(width: 8),
            const Expanded(child: Text('فلوس عليك للموردين', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: gold))),
            IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(d)),
          ]),
          Flexible(
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: Db.q('SELECT s.id, s.name, COALESCE((SELECT SUM(total_amount-paid_amount) FROM supplier_invoices i WHERE i.supplier_id=s.id),0) - COALESCE((SELECT SUM(total_amount) FROM purchase_returns r WHERE r.supplier_id=s.id),0) due FROM suppliers s ORDER BY due DESC, s.name'),
              builder: (x, snap) {
                final rows = (snap.data ?? []).where((r) => num0(r['due']) > 0.5).toList();
                if (!snap.hasData) return const Padding(padding: EdgeInsets.all(20), child: StaticSpinner(size: 26));
                if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(24), child: Text('مفيش فلوس مستحقة لموردين', style: TextStyle(color: Colors.white70)));
                final total = rows.fold<double>(0, (a, e) => a + num0(e['due']));
                return ListView(shrinkWrap: true, children: [
                  for (final r in rows)
                    Card(
                      child: ListTile(
                        title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text('عليك ${money(num0(r['due']))}', style: const TextStyle(color: Colors.orange)),
                        trailing: FilledButton.tonal(
                          onPressed: () async {
                            Navigator.pop(d);
                            await paySupplierTotal(x, r);
                          },
                          child: const Text('سداد'),
                        ),
                      ),
                    ),
                  const Divider(color: Color(0x33D4AF37)),
                  Row(children: [
                    const Expanded(child: Text('الإجمالي', style: TextStyle(fontWeight: FontWeight.bold))),
                    Text(money(total), style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 18)),
                  ]),
                ]);
              },
            ),
          ),
        ]),
      ),
    ),
  );
}

/// Pay a lump sum to a supplier: settles oldest invoices first.
Future<void> paySupplierTotal(BuildContext ctx, Map<String, Object?> sup) async {
  final due = num0(sup['due']);
  final a = double.tryParse(await askText(ctx, 'مبلغ السداد لـ ${sup['name']} (عليك ${money(due)})', num: true, init: due.toStringAsFixed(0)) ?? '');
  if (a == null || a <= 0 || !ctx.mounted) return;
  var left = a;
  final now = DateTime.now();
  final invs = await Db.q('SELECT * FROM supplier_invoices WHERE supplier_id=? AND total_amount > paid_amount ORDER BY invoice_date ASC', [sup['id']]);
  for (final i in invs) {
    if (left <= 0.01) break;
    final rest = num0(i['total_amount']) - num0(i['paid_amount']);
    final take = rest < left ? rest : left;
    await Db.update('supplier_invoices', {'paid_amount': num0(i['paid_amount']) + take}, 'id=?', [i['id']], rowId: '${i['id']}');
    await Db.insert('supplier_payments', {'id': newId('pay_'), 'invoice_id': i['id'], 'supplier_id': sup['id'], 'amount': take, 'paid_by': Session.name, 'paid_at': ts(now), 'notes': ''});
    left -= take;
  }
  await adminExpenseForPayment('${sup['name']}', a - left, ymd(now), 'p_${sup['id']}_${now.microsecondsSinceEpoch}');
  if (ctx.mounted) toast(ctx, 'تم سداد ${money(a - left)} لـ ${sup['name']}');
}

// ---- month filter helper ----
class MonthBar extends StatelessWidget {
  final String month, year;
  final void Function(String m, String y) onChange;
  const MonthBar(this.month, this.year, this.onChange, {super.key});
  static const mn = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];
  @override
  Widget build(BuildContext c) => Padding(
        padding: const EdgeInsets.all(10),
        child: Row(children: [
          Expanded(
              child: DropdownButtonFormField<String>(
                  value: month,
                  decoration: const InputDecoration(labelText: 'الشهر'),
                  items: [for (var i = 1; i <= 12; i++) DropdownMenuItem(value: two(i), child: Text(mn[i - 1]))],
                  onChanged: (v) => onChange(v!, year))),
          const SizedBox(width: 8),
          Expanded(
              child: DropdownButtonFormField<String>(
                  value: year,
                  decoration: const InputDecoration(labelText: 'السنة'),
                  items: [for (var y = DateTime.now().year; y >= 2025; y--) DropdownMenuItem(value: '$y', child: Text('$y'))],
                  onChanged: (v) => onChange(month, v!))),
        ]),
      );
}

// ================= Expenses (المصروفات) =================
class ExpensesPage extends StatefulWidget {
  const ExpensesPage({super.key});
  @override
  State<ExpensesPage> createState() => _ExpensesPageState();
}

class _ExpensesPageState extends State<ExpensesPage> {
  late String year = '${DateTime.now().year}', month = two(DateTime.now().month);

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM expenses WHERE business_date LIKE ? ORDER BY time DESC', ['$year-$month-%']),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          final tot = l.fold<double>(0, (a, e) => a + num0(e['amount']));
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton.extended(
                icon: const Icon(Icons.add),
                label: const Text('إضافة مصروف'),
                onPressed: () async {
                  if (Session.shift == null) return toast(ctx, 'افتح وردية أولاً');
                  final desc = await askText(ctx, 'إضافة مصروف جديد - الوصف');
                  if (desc == null || desc.isEmpty || !ctx.mounted) return;
                  final amt = double.tryParse(await askText(ctx, 'المبلغ', num: true) ?? '');
                  if (amt == null || amt <= 0 || !ctx.mounted) return;
                  if (!await confirmDlg(ctx, 'تأكيد العملية: مصروف $desc بمبلغ ${money(amt)}؟')) return;
                  final now = DateTime.now();
                  await Db.insert('expenses', {
                    'id': newId('exp_'), 'shift_id': Session.shiftId, 'description': desc, 'amount': amt, 'time': ts(now),
                    'business_date': bizDate(now), 'cashier': Session.name, 'month': two(now.month), 'year': '${now.year}',
                  });
                }),
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              MonthBar(month, year, (m, y) => setState(() { month = m; year = y; })),
              Wrap(alignment: WrapAlignment.start, children: [
                sumCard('إجمالي المصروفات', money(tot), Icons.money_off, color: Colors.redAccent),
                sumCard('عدد المصروفات', '${l.length} عملية', Icons.format_list_numbered),
                sumCard('متوسط المصروف', money(l.isEmpty ? 0 : tot / l.length), Icons.functions),
              ]),
              secTitle('سجل المصروفات', Icons.receipt_long),
              if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد مصروفات في هذا الشهر'))),
              for (final e in l)
                Card(
                  child: ListTile(
                    title: Text('${e['description']}'),
                    subtitle: Text('${e['cashier'] ?? ''} | ${e['shift_id'] ?? ''} | ${e['time']}', style: const TextStyle(fontSize: 11)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text(money(num0(e['amount'])), style: const TextStyle(fontWeight: FontWeight.bold, color: gold)),
                      if (Session.isManager)
                        IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              if (await confirmDlg(ctx, 'حذف المصروف؟')) await Db.delete('expenses', 'id=?', [e['id']]);
                            }),
                    ]),
                  ),
                ),
            ]),
          );
        },
      ));
}

// ================= Salaries (الرواتب) =================
class SalariesPage extends StatefulWidget {
  const SalariesPage({super.key});
  @override
  State<SalariesPage> createState() => _SalariesPageState();
}

class _SalariesPageState extends State<SalariesPage> with SingleTickerProviderStateMixin {
  late String year = '${DateTime.now().year}', month = two(DateTime.now().month);
  late final tab = TabController(length: 2, vsync: this, animationDuration: Duration.zero);

  Future<void> pay(BuildContext ctx, Map<String, Object?> e) async {
    if (Session.shift == null) return toast(ctx, 'افتح وردية أولاً');
    final bd = bizDate();
    final dup = await Db.one('SELECT id, paid_amount FROM salaries WHERE business_date=? AND employee_id=?', [bd, e['id']]);
    if (dup != null && ctx.mounted) {
      if (!await confirmDlg(ctx, 'تأكيد دفع مكرر: ${e['employee_name']} اتصرفله ${money(num0(dup['paid_amount']))} النهاردة. تصرف تاني؟')) return;
    }
    if (!ctx.mounted) return;
    final amt = num0(e['daily_salary']);
    if (!await confirmDlg(ctx, 'صرف ${money(amt)} لـ ${e['employee_name']}؟ (المبلغ من راتب الموظف ولا يتعدل)')) return;
    final now = DateTime.now();
    await Db.insert('salaries', {
      'id': newId('sal_'), 'employee_id': e['id'], 'employee_name': e['employee_name'], 'amount': amt, 'paid_amount': amt,
      'date': ymd(now), 'paid_by': Session.name, 'notes': '', 'status': 'paid', 'shift_id': Session.shiftId,
      'month': two(now.month), 'year': '${now.year}', 'business_date': bd, 'time': ts(now),
    });
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Future.wait([
          Db.q('SELECT * FROM salary_employees ORDER BY employee_name'),
          Db.q('SELECT * FROM salaries WHERE business_date LIKE ? ORDER BY time DESC', ['$year-$month-%']),
        ]),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
          final emps = snap.data![0], hist = snap.data![1];
          final tot = hist.fold<double>(0, (a, e) => a + num0(e['paid_amount']));
          return Scaffold(
            backgroundColor: Colors.transparent,
            appBar: TabBar(controller: tab, indicatorColor: gold, labelColor: gold, tabs: const [Tab(text: 'الرواتب'), Tab(text: 'الموظفون')]),
            floatingActionButton: Session.isManager
                ? FloatingActionButton.extended(
                    icon: const Icon(Icons.person_add),
                    label: const Text('إضافة موظف'),
                    onPressed: () async {
                      final n = await askText(ctx, 'اسم الموظف');
                      if (n == null || n.isEmpty || !ctx.mounted) return;
                      final s = double.tryParse(await askText(ctx, 'الراتب اليومي', num: true) ?? '');
                      if (s == null) return;
                      await Db.insert('salary_employees', {'id': newId('emp_'), 'employee_name': n, 'daily_salary': s, 'notes': '', 'created_at': ts(DateTime.now())});
                    })
                : null,
            body: TabBarView(controller: tab, children: [
              ListView(padding: const EdgeInsets.only(bottom: 90), children: [
                MonthBar(month, year, (m, y) => setState(() { month = m; year = y; })),
                Wrap(alignment: WrapAlignment.start, children: [
                  sumCard('إجمالي الرواتب', money(tot), Icons.badge),
                  sumCard('عدد الموظفين', '${emps.length} موظف', Icons.groups),
                ]),
                secTitle('سجل الرواتب', Icons.history),
                if (hist.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد رواتب مسجلة في هذا الشهر'))),
                for (final h in hist)
                  Card(child: ListTile(title: Text('${h['employee_name']}'), subtitle: Text('${h['paid_by'] ?? ''} | ${h['time'] ?? h['date']} | ${h['status'] ?? ''}', style: const TextStyle(fontSize: 11)), trailing: Text(money(num0(h['paid_amount'])), style: const TextStyle(fontWeight: FontWeight.bold, color: gold)))),
              ]),
              ListView(padding: const EdgeInsets.only(bottom: 90), children: [
                secTitle('قائمة الموظفين', Icons.groups),
                if (emps.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا يوجد موظفون مسجلون'))),
                for (final e in emps)
                  Card(
                    child: ListTile(
                      title: Text('${e['employee_name']}'),
                      subtitle: Text('الراتب اليومي ${money(num0(e['daily_salary']))} ${e['notes'] ?? ''}'),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        FilledButton.tonal(onPressed: () => pay(ctx, e), child: const Text('إضافة راتب')),
                        if (Session.isManager)
                          IconButton(
                              icon: const Icon(Icons.edit, size: 20),
                              onPressed: () async {
                                final s = double.tryParse(await askText(ctx, 'تعديل الراتب اليومي', num: true, init: '${num0(e['daily_salary']).round()}') ?? '');
                                if (s != null) await Db.update('salary_employees', {'daily_salary': s}, 'id=?', [e['id']]);
                              }),
                      ]),
                    ),
                  ),
              ]),
            ]),
          );
        },
      ));
}
