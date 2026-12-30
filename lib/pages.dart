import 'package:flutter/material.dart';
import 'core.dart';
import 'main.dart';
import 'home.dart';
import 'pages2.dart';
import 'pages2.dart' show sumCard;
import 'extras.dart' show gold;
import 'purchases_extra.dart';

// ---------------- Shifts ----------------
class ShiftsPage extends StatelessWidget {
  const ShiftsPage({super.key});

  /// The expected drawer cash in ONE query instead of the eight Biz.stats runs.
  static Future<double> expectedCash(String shiftId, String bd) async {
    const nc = "(is_carried_forward=0 OR is_carried_forward IS NULL)";
    final r = await Db.one('''
      SELECT
        (SELECT start_cash FROM shifts WHERE business_date=? AND start_cash>0 ORDER BY start_time ASC LIMIT 1) sc,
        (SELECT COALESCE(SUM(price*quantity),0) FROM sales WHERE business_date=? AND $nc) tot,
        (SELECT COALESCE(SUM(price*quantity),0) FROM sales WHERE business_date=? AND LOWER(TRIM(payment_method))='card' AND $nc) card,
        (SELECT COALESCE(SUM(price*quantity),0) FROM sales WHERE business_date=? AND LOWER(TRIM(payment_method))='transfer' AND $nc) tr,
        (SELECT COALESCE(SUM(amount),0) FROM expenses WHERE business_date=?) exp,
        (SELECT COALESCE(SUM(paid_amount),0) FROM salaries WHERE business_date=?) sal
    ''', [bd, bd, bd, bd, bd, bd]);
    final start = r?['sc'] == null ? await Biz.openingCash(bd) : num0(r?['sc']);
    final total = num0(r?['tot']);
    final cash = total - num0(r?['card']) - num0(r?['tr']);
    return start + cash - num0(r?['exp']) - num0(r?['sal']);
  }

  /// Offline mode: the shift is a local row that syncs later. One device, so there is
  /// no second phone to disagree with, and nothing waits for the network.
  static Future<String?> _openShiftLocal(Map<String, Object?> fields) async {
    final already = await Db.one("SELECT * FROM shifts WHERE status='open' LIMIT 1");
    if (already != null) return 'فيه وردية مفتوحة بالفعل باسم ${already['cashier_name']}';
    await Db.insert('shifts', fields, idCol: 'shift_id');
    await Session.loadShift();
    return null;
  }

  static Future<String?> _closeShiftLocal(Map<String, Object?> fields) async {
    final s = Session.shift;
    if (s == null) return 'مفيش وردية مفتوحة.';
    final id = '${s['shift_id']}';
    await Db.update('shifts', fields, 'shift_id=?', [id], rowId: id);
    await Session.loadShift();
    return null;
  }

  static Future<void> open(BuildContext c) async {
    final v = await askText(c, 'فتح وردية: رصيد بداية الدرج', num: true, hint: 'مبلغ الكاش');
    final amt = double.tryParse(v ?? '');
    if (amt == null) return;
    if (await Session.loadShift() != null) {
      if (c.mounted) toast(c, 'توجد وردية مفتوحة بالفعل باسم ${Session.shift!['cashier_name']}');
      return;
    }
    if (!c.mounted) return;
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
    final result = Prefs.offline.value
        ? await _openShiftLocal(fields)
        : await withBusy(c, 'بنسجل فتح الوردية على السيرفر...', () => Sync.changeShift(fields, opening: true));
    if (result != null && c.mounted) toast(c, result);
  }

  static Future<void> close(BuildContext c) async {
    final s = Session.shift;
    if (s == null) return;
    final open = await Db.one('SELECT COUNT(*) n FROM orders');
    final rent = await Db.one("SELECT COUNT(*) n FROM rental_tables WHERE status='active'");
    if (int0(open?['n']) > 0 || int0(rent?['n']) > 0) {
      if (c.mounted) toast(c, 'فيه طاولات مفتوحة. اقفلها الأول.');
      return;
    }
    // The dialog opens immediately; the expected cash is computed behind it, with a spinner, never in front of it.
    final exp = await showDialog<double>(context: c, builder: (_) => CloseShiftDialog(shiftId: '${s['shift_id']}', bd: '${s['business_date']}'));
    if (exp == null) return;
    if (!c.mounted) return;
    final fields = <String, Object?>{
      'shift_id': s['shift_id'],
      'status': 'closed',
      'end_time': ts(DateTime.now()),
      'end_cash_expected': exp,
    };
    final result = Prefs.offline.value
        ? await _closeShiftLocal(fields)
        : await withBusy(c, 'بنسجل قفل الوردية على السيرفر...', () => Sync.changeShift(fields, opening: false));
    if (result != null && c.mounted) toast(c, result);
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Future.wait([Session.loadShift(), Db.q('SELECT * FROM shifts ORDER BY start_time DESC LIMIT 40')]),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final cur = snap.data![0] as Map<String, Object?>?;
          final list = snap.data![1] as List<Map<String, Object?>>;
          return ListView(padding: const EdgeInsets.all(8), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: cur == null
                    ? Row(children: [const Expanded(child: Text('لا توجد وردية مفتوحة')), FilledButton(onPressed: () => open(ctx), child: const Text('فتح وردية'))])
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('وردية مفتوحة: ${cur['cashier_name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        Text('من ${cur['start_time']}  |  بداية الدرج ${money(num0(cur['start_cash']))}'),
                        const SizedBox(height: 8),
                        FilledButton(onPressed: () => close(ctx), child: const Text('قفل الوردية')),
                      ]),
              ),
            ),
            const Padding(padding: EdgeInsets.all(8), child: Text('آخر الورديات', style: TextStyle(fontWeight: FontWeight.bold))),
            for (final s in list)
              Card(
                margin: const EdgeInsets.symmetric(vertical: 4),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.person, color: gold, size: 18),
                      const SizedBox(width: 6),
                      Expanded(child: Text('${s['cashier_name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
                      Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(color: (s['status'] == 'open' ? Colors.green : Colors.grey).withOpacity(.25), borderRadius: BorderRadius.circular(20)),
                          child: Text(s['status'] == 'open' ? 'مفتوحة' : 'مقفولة', style: const TextStyle(fontSize: 12))),
                    ]),
                    const SizedBox(height: 6),
                    Text('${s['start_time']}${s['end_time'] == null ? '' : '  ←  ${s['end_time']}'}', textDirection: TextDirection.ltr, style: const TextStyle(color: Colors.white60, fontSize: 12)),
                    const SizedBox(height: 6),
                    Row(children: [
                      Expanded(child: Text('بداية الدرج: ${money(num0(s['start_cash']))}', style: const TextStyle(fontSize: 13))),
                      if (s['end_cash_expected'] != null) Text('الكاش المتوقع: ${money(num0(s['end_cash_expected']))}', style: const TextStyle(fontSize: 13, color: gold)),
                    ]),
                  ]),
                ),
              ),
          ]);
        },
      ));
}


// ---------------- Expenses ----------------
// ---------------- Inventory ----------------
// ---------------- Suppliers ----------------
class SuppliersPage extends StatelessWidget {
  const SuppliersPage({super.key});
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT s.*, COALESCE((SELECT SUM(total_amount-paid_amount) FROM supplier_invoices i WHERE i.supplier_id=s.id),0) - COALESCE((SELECT SUM(total_amount) FROM purchase_returns r WHERE r.supplier_id=s.id),0) due FROM suppliers s ORDER BY name'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          return Scaffold(
            floatingActionButton: FloatingActionButton(
                child: const Icon(Icons.add),
                onPressed: () async {
                  final n = await askText(ctx, 'اسم المورد');
                  if (n == null || n.isEmpty || !ctx.mounted) return;
                  final ph = await askText(ctx, 'التليفون') ?? '';
                  await Db.insert('suppliers', {'id': newId('sup_'), 'name': n, 'phone': ph, 'address': '', 'notes': '', 'created_at': ts(DateTime.now())});
                }),
            backgroundColor: Colors.transparent,
            body: ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              FutureBuilder(
                  future: Db.one('SELECT COALESCE(SUM(total_amount),0) t, COALESCE(SUM(paid_amount),0) p FROM supplier_invoices'),
                  builder: (c2, s2) {
                    final t = num0(s2.data?['t']), pd = num0(s2.data?['p']);
                    return Wrap(alignment: WrapAlignment.start, children: [
                      sumCard('إجمالي فواتير الموردين', money(t), Icons.receipt_long),
                      sumCard('إجمالي المدفوع', money(pd), Icons.payments, color: const Color(0xFF4CAF50)),
                      InkWell(onTap: () => showRemainingSuppliers(c2), child: sumCard('الرصيد المستحق', money(t - pd), Icons.account_balance_wallet, color: Colors.orange)),
                    ]);
                  }),
              for (final s in l)
                ListTile(
                  title: Text('${s['name']}'),
                  subtitle: Text('${s['phone'] ?? ''}'),
                  trailing: InkWell(
                    onTap: num0(s['due']) > 0 ? () => paySupplierTotal(ctx, s) : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                          color: num0(s['due']) > 0 ? Colors.orange.withOpacity(.14) : Colors.green.withOpacity(.12),
                          borderRadius: BorderRadius.circular(20)),
                      child: Text(num0(s['due']) > 0 ? 'عليك ${money(num0(s['due']))}' : 'مسدد',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: num0(s['due']) > 0 ? Colors.orange : const Color(0xFF4CAF50))),
                    ),
                  ),
                  onTap: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => SupplierDetail(id: '${s['id']}', name: '${s['name']}'))),
                ),
            ]),
          );
        },
      ));
}

class SupplierDetail extends StatelessWidget {
  final String id, name;
  const SupplierDetail({super.key, required this.id, required this.name});
  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: AppBar(title: Text(name), actions: [
          IconButton(
              tooltip: 'كشف حساب',
              icon: const Icon(Icons.receipt_long),
              onPressed: () => showSupplierStatement(c, id)),
        ]),
        floatingActionButton: FloatingActionButton.extended(
            label: const Text('فاتورة جديدة'),
            icon: const Icon(Icons.add),
            onPressed: () => newPurchaseInvoice(c, supplierId: id)),
        body: DbBuilder((ctx) => FutureBuilder(
              future: Db.q('SELECT * FROM supplier_invoices WHERE supplier_id=? ORDER BY invoice_date DESC', [id]),
              builder: (ctx, snap) => ListView(children: [
                for (final i in snap.data ?? [])
                  ListTile(
                    title: Text('${i['invoice_date']}  ${money(num0(i['total_amount']))}'),
                    subtitle: Text('مدفوع ${money(num0(i['paid_amount']))}  ${i['notes'] ?? ''}'),
                    trailing: num0(i['total_amount']) > num0(i['paid_amount'])
                        ? TextButton(
                            child: const Text('سداد'),
                            onPressed: () async {
                              final rest = num0(i['total_amount']) - num0(i['paid_amount']);
                              final a = double.tryParse(await askText(ctx, 'مبلغ السداد', num: true, init: rest.toStringAsFixed(0)) ?? '');
                              if (a == null) return;
                              final now = DateTime.now();
                              await Db.update('supplier_invoices', {'paid_amount': num0(i['paid_amount']) + a}, 'id=?', [i['id']]);
                              await Db.insert('supplier_payments', {'id': newId('pay_'), 'invoice_id': i['id'], 'supplier_id': id, 'amount': a, 'paid_by': Session.name, 'paid_at': ts(now), 'notes': ''});
                              await adminExpenseForPayment(name, a, '${i['invoice_date']}', 'p_${i['id']}_${now.microsecondsSinceEpoch}');
                            })
                        : null,
                  ),
              ]),
            )),
      );
}

// ---------------- Customers ----------------
class CustomersPage extends StatelessWidget {
  const CustomersPage({super.key});
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM customers ORDER BY customer_name'),
        builder: (ctx, snap) => Scaffold(
          floatingActionButton: FloatingActionButton(
              child: const Icon(Icons.add),
              onPressed: () async {
                final n = await askText(ctx, 'اسم العميل');
                if (n == null || n.isEmpty || !ctx.mounted) return;
                final ph = await askText(ctx, 'التليفون') ?? '';
                await Db.insert('customers', {'id': newId('cus_'), 'customer_name': n, 'phone': ph, 'created_at': ts(DateTime.now())});
              }),
          body: ListView(children: [for (final x in snap.data ?? []) ListTile(dense: true, title: Text('${x['customer_name']}'), subtitle: Text('${x['phone'] ?? ''}'))]),
        ),
      ));
}

// ---------------- Menu items ----------------

/// Same as PHP PurchasesController: a supplier payment is deducted from the main treasury (admin_expenses).
Future<void> adminExpenseForPayment(String supplier, double amount, String invoiceDate, String ref) async {
  final now = DateTime.now();
  await Db.insert('admin_expenses', {
    'id': newId('admin_exp_'), 'amount': amount, 'description': 'دفعة مورد - $supplier - تاريخ الفاتورة $invoiceDate - ${money(amount)}',
    'date': ts(now), 'shift_id': Session.shiftId, 'month': two(now.month), 'year': '${now.year}', 'business_date': bizDate(now),
    'source_type': 'supplier_payment', 'source_ref_id': ref,
  });
}


/// Close-shift confirmation. Appears at once and fills the expected cash in when the one query returns.
class CloseShiftDialog extends StatefulWidget {
  final String shiftId;
  final String bd;
  const CloseShiftDialog({super.key, required this.shiftId, required this.bd});
  @override
  State<CloseShiftDialog> createState() => _CloseShiftDialogState();
}

class _CloseShiftDialogState extends State<CloseShiftDialog> {
  double? _exp;
  String? _err;
  @override
  void initState() {
    super.initState();
    ShiftsPage.expectedCash(widget.shiftId, widget.bd).then((v) {
      if (mounted) setState(() => _exp = v);
    }).catchError((Object e) {
      if (mounted) setState(() => _err = 'مقدرتش أحسب الكاش: $e');
    });
  }

  @override
  Widget build(BuildContext c) => AlertDialog(
        title: const Text('قفل الوردية؟'),
        content: _err != null
            ? Text(_err!)
            : _exp == null
                ? const Row(children: [
                    SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                    SizedBox(width: 14),
                    Expanded(child: Text('بنحسب الكاش المتوقع في الدرج...')),
                  ])
                : Text('الكاش المتوقع في الدرج: ${money(_exp!)}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          FilledButton(
            onPressed: _exp == null ? null : () => Navigator.pop(c, _exp),
            child: const Text('تأكيد القفل'),
          ),
        ],
      );
}
