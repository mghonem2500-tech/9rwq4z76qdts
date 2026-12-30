import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart';
import 'pages2.dart';
import 'pages3.dart';
import 'pages.dart';
import 'main.dart' show SyncIcon;
import 'home.dart';

String clock(int secs) {
  final h = secs ~/ 3600, m = (secs % 3600) ~/ 60, s = secs % 60;
  return '${two(h)}:${two(m)}:${two(s)}';
}

String rentalLabel(String t) =>
    {'30min': 'نصف ساعة', '60min': 'ساعة', 'matches': 'مباريات', 'unlimited': 'غير محدود'}[t] ?? t;

/// Rental price snapshot, same rules as PHP calculateRentalSnapshot.
Map<String, dynamic> rentalSnap(Map r) {
  final start = parseTs('${r['start_time']}');
  final elapsed = DateTime.now().difference(start).inSeconds.clamp(0, 1 << 30);
  if (r['rental_type'] == 'unlimited') {
    final minutes = elapsed ~/ 60;
    var halves = ((minutes - 5).clamp(0, 1 << 30)) ~/ 30;
    if (minutes > 0 && halves == 0) halves = 1;
    return {'timer': clock(elapsed), 'amount': halves * 15.0, 'expired': false, 'count': true};
  }
  final dur = int0(r['end_time']);
  final rem = (dur - elapsed).clamp(0, 1 << 30);
  return {'timer': clock(rem), 'amount': num0(r['price']), 'expired': rem <= 0, 'count': false};
}

class TablesPage extends StatefulWidget {
  final bool home;
  const TablesPage({super.key, this.home = false});
  @override
  State<TablesPage> createState() => _TablesPageState();
}

class _TablesPageState extends State<TablesPage> {
  Timer? t;
  List<Map<String, Object?>> tables = [], rentals = [];
  Map<String, double> totals = {};
  Map<String, int> counts = {};
  bool loading = true;

  @override
  void initState() {
    super.initState();
    load();
    DbChanges.of('orders').addListener(load);
    t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    DbChanges.of('orders').removeListener(load);
    t?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    tables = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1 ORDER BY CAST(sort_order AS INTEGER), name");
    rentals = await Db.q("SELECT * FROM rental_tables WHERE status='active'");
    final o = await Db.q('SELECT table_id, SUM(price*quantity) t, COUNT(*) c FROM orders GROUP BY table_id');
    totals = {for (final r in o) '${r['table_id']}': num0(r['t'])};
    counts = {for (final r in o) '${r['table_id']}': int0(r['c'])};
    final ts0 = await Db.one('SELECT COALESCE(SUM(price*quantity),0) s FROM sales WHERE business_date=?', [bizDate()]);
    todaySales = num0(ts0?['s']).round();
    cafeNameKv = (await Db.one("SELECT value FROM settings WHERE `key`='cafe_name'"))?['value'] as String?;
    if (mounted) setState(() => loading = false);
  }

  String filter = 'all';
  int todaySales = 0;

  String kindOf(Map<String, Object?> tb) {
    final n = '${tb['name']}';
    if (tb['type'] != 'rental') return 'reg';
    if (n.contains('بليارد') || n.contains('بلياردو') || n.toLowerCase().contains('billiard') || n.toLowerCase().contains('pool')) return 'bil';
    return 'ps';
  }

  Widget tile(Map<String, Object?> tb) {
    final id = '${tb['id']}';
    final rent = rentals.where((r) => '${r['table_id']}' == id).toList();
    final isRental = tb['type'] == 'rental';
    final busyO = (counts[id] ?? 0) > 0;
    final busyR = rent.isNotEmpty;
    double tot = totals[id] ?? 0;
    String sub = '';
    bool expired = false;
    if (busyR) {
      final sn = rentalSnap(rent.first);
      tot += sn['amount'] as double;
      sub = sn['timer'] as String;
      expired = sn['expired'] == true;
    }
    final busy = busyO || busyR;
    final k = kindOf(tb);
    final icon = k == 'reg' ? Icons.table_restaurant : (k == 'ps' ? Icons.sports_esports : Icons.sports_bar);
    Widget pill;
    if (expired) {
      pill = _pill('فاتورة جاهزة', const Color(0xFFC62828), Colors.white, Icons.flag);
    } else if (busyR) {
      pill = _pill(sub, gold, Colors.black, Icons.timer_outlined);
    } else if (busyO) {
      pill = _pill('مشغولة', const Color(0xFFE0A526), Colors.black, Icons.restaurant);
    } else {
      pill = _pill('متاحة', const Color(0xFF2E9E3E), Colors.white, Icons.check);
    }
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF4A3526), Color(0xFF2E2118)]),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: busy ? gold : const Color(0x55D4AF37), width: busy ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TableDetail(tableId: id, name: '${tb['name']}', isRental: isRental))),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text('${tb['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.white)),
            Icon(icon, size: 34, color: busy ? gold : const Color(0xFFD2A178)),
            pill,
            if (busy) Text(money(tot), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white)),
            if ('${tb['customer_name'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text('${tb['customer_name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Color(0xFFE7C878))),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _pill(String t, Color bg, Color fg, IconData ic) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(ic, size: 13, color: fg),
          const SizedBox(width: 3),
          Flexible(child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.bold))),
        ]),
      );

  Widget chip(String key, String label, IconData ic) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: ChoiceChip(
          selected: filter == key,
          showCheckmark: false,
          avatar: Icon(ic, size: 16, color: filter == key ? Colors.black : gold),
          label: Text(label),
          selectedColor: gold,
          backgroundColor: const Color(0xFF3B291D),
          labelStyle: TextStyle(color: filter == key ? Colors.black : Colors.white, fontWeight: FontWeight.bold),
          onSelected: (_) => setState(() => filter = key),
        ),
      );

  Widget header() {
    final sub = '${cafeNameKv ?? ''}';
    return Container(
      padding: EdgeInsets.fromLTRB(16, 14 + MediaQuery.of(context).padding.top, 12, 18),
      decoration: const BoxDecoration(
        gradient: LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF1F140E)]),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(bottom: BorderSide(color: gold, width: 1.5)),
      ),
      child: Row(children: [
        const Icon(Icons.coffee, color: gold, size: 40),
        const SizedBox(width: 10),
        Expanded(child: Text(sub.isEmpty ? 'نظام الكافيه' : sub, style: const TextStyle(color: gold, fontSize: 22, fontWeight: FontWeight.bold))),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(Session.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          Text(Session.role == 'admin' ? 'مدير' : (Session.role == 'manager' ? 'مدير' : 'كاشير'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
        const SizedBox(width: 6),
        const SyncIcon(),
      ]),
    );
  }

  Widget stat(String t, String v, IconData ic) => Expanded(
        child: Container(
          margin: const EdgeInsets.all(5),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF2E2118)]),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0x66D4AF37))),
          child: Row(children: [
            Icon(ic, color: gold, size: 36),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t, style: const TextStyle(color: Colors.white70, fontSize: 12)),
              Text(v, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            ])),
          ]),
        ),
      );

  Widget quick(String t, IconData ic, Widget page) => Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: Text(t)), body: page))),
          child: Container(
            margin: const EdgeInsets.all(4),
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(color: const Color(0xFF2E2118), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x88D4AF37))),
            child: Column(children: [Icon(ic, color: gold, size: 28), const SizedBox(height: 4), Text(t, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))]),
          ),
        ),
      );

  Widget _kv(String k, String v, {bool big = false}) => Expanded(
        child: Column(children: [
          Text(k, style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 2),
          FittedBox(child: Text(v, style: TextStyle(color: big ? gold : Colors.white, fontSize: big ? 20 : 15, fontWeight: FontWeight.bold))),
        ]),
      );

  Widget shiftCard() => FutureBuilder<List<Object?>>(
        future: () async {
          final sh = await Session.loadShift();
          if (sh == null) return <Object?>[null, 0.0, 0.0, 0.0, 0];
          final st = await Biz.stats('${sh['business_date']}');
          return <Object?>[sh, st['expected'], st['total_sales'], st['expenses']! + st['salaries']!, st['count']!.toInt()];
        }(),
        builder: (ctx, snap) {
          final d = snap.data;
          final sh = d?[0] as Map<String, Object?>?;
          return Container(
            margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF2E2118)]),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: gold, width: 1.2)),
            child: sh == null
                ? Row(children: [
                    const Icon(Icons.lock_clock, color: gold, size: 32),
                    const SizedBox(width: 10),
                    const Expanded(child: Text('لا توجد وردية مفتوحة', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))),
                    FilledButton.icon(onPressed: () async { await ShiftsPage.open(ctx); if (mounted) setState(() {}); }, icon: const Icon(Icons.play_arrow), label: const Text('فتح وردية')),
                  ])
                : Column(children: [
                    Row(children: [
                      const Icon(Icons.account_balance_wallet, color: gold),
                      const SizedBox(width: 8),
                      Expanded(child: Text('وردية ${sh['cashier_name']} - من ${'${sh['start_time']}'.substring(11, 16)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                      OutlinedButton(
                          style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: gold)),
                          onPressed: () async { await ShiftsPage.close(ctx); if (mounted) setState(() {}); },
                          child: const Text('قفل الوردية')),
                    ]),
                    const SizedBox(height: 12),
                    Row(children: [
                      _kv('كاش الدرج الحالي', money(d![1] as double), big: true),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      _kv('كاش البداية', money(num0(sh['start_cash']))),
                      _kv('المبيعات', money(d[2] as double)),
                      _kv('مصروفات + رواتب', money(d[3] as double)),
                      _kv('عدد البيع', '${d[4]}'),
                    ]),
                  ]),
          );
        },
      );

  String? cafeNameKv;

  @override
  Widget build(BuildContext c) {
    if (loading) return const Center(child: StaticSpinner(size: 26));
    final shown = tables.where((x) => filter == 'all' || kindOf(x) == filter).toList();
    final busyCount = tables.where((x) => (counts['${x['id']}'] ?? 0) > 0 || rentals.any((r) => '${r['table_id']}' == '${x['id']}')).length;
    return ListView(padding: EdgeInsets.zero, children: [
      if (widget.home) ...[
        header(),
        Padding(
          padding: const EdgeInsets.fromLTRB(5, 10, 5, 0),
          child: Row(children: [
            stat('الطلبات النشطة', '$busyCount', Icons.sports_esports),
            stat('مبيعات اليوم', money(todaySales), Icons.trending_up),
          ]),
        ),
      ],
      if (widget.home) shiftCard(),
      if (Session.shift == null && !widget.home)
        Container(
            margin: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: const Color(0xFF5A4A12), borderRadius: BorderRadius.circular(12)),
            padding: const EdgeInsets.all(10),
            child: const Text('لا توجد وردية مفتوحة. افتح وردية من صفحة الورديات قبل إضافة طلبات.', style: TextStyle(color: Colors.white))),
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            chip('all', 'الكل', Icons.apps),
            chip('reg', 'عادية', Icons.table_restaurant),
            chip('ps', 'بلايستيشن', Icons.sports_esports),
            chip('bil', 'بلياردو', Icons.sports_bar),
          ]),
        ),
      ),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(10),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.88, mainAxisSpacing: 10, crossAxisSpacing: 10),
        itemCount: shown.length,
        itemBuilder: (_, i) => tile(shown[i]),
      ),
      if (widget.home)
        Padding(
          padding: const EdgeInsets.all(6),
          child: Row(children: [
            quick('التقارير', Icons.bar_chart, const ReportsPage()),
            quick('الورديات', Icons.timer, const ShiftsPage()),
            quick('المصروفات', Icons.money_off, const ExpensesPage()),
            quick('المخزون', Icons.inventory_2, const InventoryPage()),
          ]),
        ),
    ]);
  }
}

class TableDetail extends StatefulWidget {
  final String tableId, name;
  final bool isRental;
  const TableDetail({super.key, required this.tableId, required this.name, required this.isRental});
  @override
  State<TableDetail> createState() => _TableDetailState();
}

class _TableDetailState extends State<TableDetail> {
  Timer? t;
  List<Map<String, Object?>> orders = [], items = [];
  Map<String, Object?>? rental, cfg;
  String search = '';
  List<Map<String, Object?>> customers = [];
  Set<String> unsel = {};
  Set<String> sent = {};
  bool taxOn = false;
  double taxRate = 0;
  final newCust = TextEditingController();
  String? pickedCust;
  bool saveCust = false;

  @override
  void initState() {
    super.initState();
    load();
    t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && rental != null) setState(() {});
    });
  }

  @override
  void dispose() {
    t?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    orders = await Db.q('SELECT * FROM orders WHERE table_id=? ORDER BY order_time', [widget.tableId]);
    items = await Db.q('SELECT * FROM items ORDER BY is_fast DESC, CASE WHEN is_fast=1 THEN fast_button_order ELSE sort_order END, name');
    final r = await Db.q("SELECT * FROM rental_tables WHERE table_id=? AND status='active' ORDER BY start_time DESC LIMIT 1", [widget.tableId]);
    rental = r.isEmpty ? null : r.first;
    cfg = await Db.one('SELECT * FROM tables_config WHERE id=?', [widget.tableId]);
    customers = await Db.q('SELECT id, customer_name, phone FROM customers ORDER BY customer_name');
    sent = {for (final r in await Db.q('SELECT order_id FROM kitchen_order_states WHERE table_id=? AND sent=1', [widget.tableId])) '${r['order_id']}'};
    taxOn = await getSetting('tax_enabled', '0') == '1';
    taxRate = double.tryParse(await getSetting('tax_rate', '0')) ?? 0;
    if (newCust.text.isEmpty) newCust.text = '${cfg?['customer_name'] ?? ''}';
    if (mounted) setState(() {});
  }

  List<Map<String, Object?>> get selOrders => orders.where((o) => !unsel.contains('${o['id']}')).toList();
  double get ordersTotal => selOrders.fold(0.0, (s, o) => s + num0(o['price']) * int0(o['quantity']));
  double get taxAmt => taxOn ? ordersTotal * taxRate / 100 : 0;

  Future<void> saveCustomerForm({bool remove = false}) async {
    final name = remove ? '' : (newCust.text.trim().isNotEmpty ? newCust.text.trim() : (pickedCust ?? ''));
    if (saveCust && name.isNotEmpty && !customers.any((x) => x['customer_name'] == name)) {
      await Db.insert('customers', {'id': newId('cus_'), 'customer_name': name, 'created_at': ts(DateTime.now())});
    }
    await Db.update('tables_config', {'customer_name': name}, 'id=?', [widget.tableId], rowId: widget.tableId);
    await Db.update('orders', {'customer_name': name}, 'table_id=?', [widget.tableId]);
    newCust.text = name;
    pickedCust = null;
    await load();
    if (mounted) toast(context, name.isEmpty ? 'تم إزالة العميل' : 'تم تعيين العميل $name');
  }

  Future<void> sendToBuffet() async {
    final list = selOrders.where((o) => !sent.contains('${o['id']}')).toList();
    if (list.isEmpty) return toast(context, 'مفيش أصناف جديدة للإرسال');
    final now = ts(DateTime.now());
    final batch = newId('b_');
    for (final o in list) {
      final ex = await Db.one('SELECT order_id FROM kitchen_order_states WHERE order_id=?', [o['id']]);
      if (ex == null) {
        await Db.d.insert('kitchen_order_states', {'order_id': o['id'], 'table_id': widget.tableId, 'batch_uuid': batch, 'pending': 1, 'sent': 1, 'prepared': 0, 'item_name': o['item_name'], 'quantity': o['quantity'], 'order_time': o['order_time'], 'updated_at': now});
      } else {
        await Db.d.update('kitchen_order_states', {'sent': 1, 'pending': 1, 'updated_at': now}, where: 'order_id=?', whereArgs: [o['id']]);
      }
    }
    Db.changes.value++;
    DbChanges.bumpAll();
    await load();
    if (mounted) toast(context, 'تم إرسال ${list.length} صنف للبوفيه');
  }

  Future<void> addItem(Map<String, Object?> it) async {
    if (Session.shift == null) {
      toast(context, 'افتح وردية أولاً');
      return;
    }
    final ex = orders.where((o) => o['item_name'] == it['name'] && num0(o['price']) == num0(it['price'])).toList();
    final now = DateTime.now();
    if (ex.isNotEmpty) {
      await Db.update('orders', {'quantity': int0(ex.first['quantity']) + 1}, 'id=?', [ex.first['id']]);
    } else {
      await Db.insert('orders', {
        'id': newId('ord_'),
        'table_id': widget.tableId,
        'item_name': it['name'],
        'price': num0(it['price']),
        'quantity': 1,
        'order_time': ts(now),
        'shift_id': Session.shiftId,
        'customer_name': cfg?['customer_name'] ?? '',
        'month': now.month,
        'year': now.year,
        'business_date': bizDate(now),
        'status': 'pending',
        'payment_status': 'pending',
        'total_amount': num0(it['price']),
        'created_at': ts(now),
      });
    }
    await load();
  }

  Future<void> changeQty(Map<String, Object?> o, int delta) async {
    final q = int0(o['quantity']) + delta;
    if (q <= 0) {
      if (!Session.isManager && !await confirmDlg(context, 'حذف الصنف من الطلب؟ (الكاشير يحتاج موافقة المدير في النظام القديم)')) return;
      await Db.delete('orders', 'id=?', [o['id']]);
      await clearCustomerIfEmpty(widget.tableId);
    } else {
      await Db.update('orders', {'quantity': q}, 'id=?', [o['id']]);
    }
    await load();
  }

  Future<void> setCustomer() async {
    final v = await askText(context, 'اسم العميل', init: '${cfg?['customer_name'] ?? ''}');
    if (v == null) return;
    await Db.update('tables_config', {'customer_name': v}, 'id=?', [widget.tableId]);
    await Db.update('orders', {'customer_name': v}, 'table_id=?', [widget.tableId]);
    await load();
  }

  Future<void> startRental() async {
    if (Session.shift == null) return toast(context, 'افتح وردية أولاً');
    final type = await pickOne(context, 'نوع الإيجار', ['نصف ساعة (15 ج)', 'ساعة (30 ج)', 'مباريات (10 ج للمباراة)', 'غير محدود']);
    if (type == null) return;
    String rt = '30min';
    double price = 15;
    int dur = 1800;
    if (type.startsWith('ساعة')) {
      rt = '60min';
      price = 30;
      dur = 3600;
    } else if (type.startsWith('مباريات')) {
      final n = int.tryParse(await askText(context, 'عدد المباريات', num: true, init: '1') ?? '') ?? 1;
      rt = 'matches';
      price = n * 10.0;
      dur = n * 15 * 60;
    } else if (type == 'غير محدود') {
      rt = 'unlimited';
      price = 0;
      dur = 0;
    }
    final now = DateTime.now();
    await Db.insert('rental_tables', {
      'id': newId('rent_'),
      'table_id': widget.tableId,
      'rental_type': rt,
      'start_time': ts(now),
      'status': 'active',
      'price': price,
      'shift_id': Session.shiftId,
      'end_time': dur.toString(),
      'month': '${now.month}',
      'year': '${now.year}',
    });
    await load();
  }

  Future<void> extendRental() async {
    final r = rental;
    if (r == null || r['rental_type'] == 'unlimited') return;
    final type = await pickOne(context, 'وقت إضافي', ['نصف ساعة (15 ج)', 'ساعة (30 ج)', 'مباريات']);
    if (type == null) return;
    int d = 1800;
    double p = 15;
    if (type.startsWith('ساعة')) {
      d = 3600;
      p = 30;
    } else if (type.startsWith('مباريات')) {
      final n = int.tryParse(await askText(context, 'عدد المباريات', num: true, init: '1') ?? '') ?? 1;
      d = n * 900;
      p = n * 10.0;
    }
    await Db.update('rental_tables', {'end_time': '${int0(r['end_time']) + d}', 'price': num0(r['price']) + p}, 'id=?', [r['id']]);
    await load();
  }

  Future<void> cancelRental() async {
    final r = rental;
    if (r == null) return;
    if (!await confirmDlg(context, 'إلغاء الإيجار بدون حساب؟')) return;
    await Db.update('rental_tables', {'status': 'cancelled'}, 'id=?', [r['id']]);
    await clearCustomerIfEmpty(widget.tableId);
    await load();
  }

  Future<void> pay() async {
    final snap = rental == null ? null : rentalSnap(rental!);
    final total = ordersTotal + taxAmt + (snap == null ? 0 : snap['amount'] as double);
    if (selOrders.isEmpty && rental == null) return toast(context, 'حدد أصناف للإغلاق');
    String method = 'cash';
    final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
        context: context,
        builder: (d) => StatefulBuilder(
            builder: (d, set) => AlertDialog(
                  title: Text('دفع ${widget.name}'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: SingleChildScrollView(
                            child: Column(children: [
                          for (final o in selOrders) Row(children: [Expanded(child: Text('${o['item_name']} x${o['quantity']}')), Text(money(num0(o['price']) * int0(o['quantity'])))]),
                          if (taxOn) Row(children: [Expanded(child: Text('ضريبة ${taxRate.toStringAsFixed(0)}%')), Text(money(taxAmt))]),
                          if (snap != null) Row(children: [const Expanded(child: Text('حساب الإيجار')), Text(money(snap['amount'] as double))]),
                        ]))),
                    const Divider(),
                    const Text('الإجمالي النهائي'),
                    Text(money(total), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 10),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'cash', label: Text('كاش')),
                        ButtonSegment(value: 'card', label: Text('فيزا')),
                        ButtonSegment(value: 'transfer', label: Text('تحويل')),
                      ],
                      selected: {method},
                      onSelectionChanged: (s) => set(() => method = s.first),
                    ),
                  ]),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('رجوع')),
                    FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('تأكيد الدفع')),
                  ],
                )));
    if (ok != true) return;
    final snapOrders = List<Map<String, Object?>>.of(selOrders);
    final err = await closeTable(widget.tableId, widget.name, method, snapOrders, rental);
    if (!mounted) return;
    if (err != null) {
      toast(context, err);
      return;
    }
    final cafe = await getSetting('cafe_name', 'الكافيه');
    final foot = await getSetting('footer_text', '');
    final lines = StringBuffer()
      ..writeln(cafe)
      ..writeln('فاتورة الطاولة ${widget.name}')
      ..writeln(ts(DateTime.now()))
      ..writeln('--------------------');
    for (final o in snapOrders) {
      lines.writeln('${o['item_name']}  x${o['quantity']}  ${money(num0(o['price']) * int0(o['quantity']))}');
    }
    if (snap != null) lines.writeln('حساب الإيجار  ${money(snap['amount'] as double)}');
    lines
      ..writeln('--------------------')
      ..writeln(taxOn ? 'ضريبة ${taxRate.toStringAsFixed(0)}%: ${money(taxAmt)}' : '')
      ..writeln('الإجمالي: ${money(total)}')
      ..writeln('الدفع: ${{'cash': 'نقدي', 'card': 'بطاقة', 'transfer': 'تحويل'}[method]}')
      ..writeln(foot);
    if (!mounted) return;
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
        context: context,
        builder: (d) => AlertDialog(
              title: const Text('فاتورة'),
              content: SingleChildScrollView(child: SelectableText(lines.toString())),
              actions: [
                TextButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: lines.toString()));
                      if (d.mounted) toast(d, 'تم نسخ الفاتورة');
                    },
                    child: const Text('نسخ')),
                FilledButton(onPressed: () => Navigator.pop(d), child: const Text('تم')),
              ],
            ));
    if (!mounted) return;
    await load();
    if (!mounted) return;
    final low = await lowStock();
    if (low.isNotEmpty && mounted) toast(context, 'تنبيه مخزون: ${low.take(3).map((e) => e['name']).join('، ')} وصلت للحد الأدنى');
    if (!mounted) return;
    if (orders.isEmpty) Navigator.pop(context);
    toast(context, 'تم الدفع ${money(total)}');
  }

  Widget _card(String title, IconData ic, Widget child, {Widget? trailing}) => Container(
        margin: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        decoration: BoxDecoration(
            gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF3A2A1F), Color(0xFF2B1E15)]),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x55D4AF37))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
              child: Row(children: [
                Icon(ic, color: gold, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16))),
                if (trailing != null) trailing,
              ])),
          const Divider(color: Color(0x33D4AF37), height: 10),
          Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 14), child: child),
        ]),
      );

  /// Quick customer editor opened from the floating icon inside the table screen.
  Future<void> customerDialog() async {
    final name = TextEditingController(text: '${cfg?['customer_name'] ?? ''}');
    String? picked = '${cfg?['customer_name'] ?? ''}';
    var save = true;
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const Text('بيانات العميل'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              value: customers.any((x) => x['customer_name'] == picked) ? picked : null,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'عميل محفوظ'),
              items: [for (final x in customers) DropdownMenuItem(value: '${x['customer_name']}', child: Text('${x['customer_name']}', overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setD(() {
                picked = v;
                name.text = v ?? '';
              }),
            ),
            const SizedBox(height: 8),
            TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم العميل')),
            CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: save, onChanged: (v) => setD(() => save = v ?? true), title: const Text('حفظ في قائمة العملاء', style: TextStyle(fontSize: 13))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
            FilledButton(
              onPressed: () async {
                final nm = name.text.trim();
                Navigator.pop(d);
                if (save && nm.isNotEmpty && !customers.any((x) => x['customer_name'] == nm)) {
                  await Db.insert('customers', {'id': newId('cus_'), 'customer_name': nm, 'created_at': ts(DateTime.now())});
                }
                await Db.update('tables_config', {'customer_name': nm}, 'id=?', [widget.tableId], rowId: widget.tableId);
                await Db.update('orders', {'customer_name': nm}, 'table_id=?', [widget.tableId]);
                await load();
                if (mounted) toast(context, nm.isEmpty ? 'تم إزالة العميل' : 'تم ربط العميل $nm');
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }

  /// Current orders of this table, in a bottom sheet.
  void ordersSheet() {
    showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
      context: context,
      backgroundColor: const Color(0xFF241912),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Icon(Icons.receipt_long, color: gold),
              const SizedBox(width: 8),
              Expanded(child: Text('طلبات ${widget.name}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: gold))),
              Text('${orders.length} طلب', style: const TextStyle(color: Colors.white60, fontSize: 12)),
            ]),
            const SizedBox(height: 8),
            if (orders.isEmpty) const Padding(padding: EdgeInsets.all(18), child: Text('لا توجد طلبات على الطاولة', style: TextStyle(color: Colors.white60))),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final o in orders)
                  ListTile(
                    dense: true,
                    title: Text('${o['item_name']}'),
                    subtitle: Text('${o['quantity']} × ${money(num0(o['price']))}'),
                    trailing: Text(money(num0(o['price']) * num0(o['quantity'])), style: const TextStyle(color: gold, fontWeight: FontWeight.bold)),
                  ),
              ]),
            ),
            const Divider(color: Color(0x33D4AF37)),
            Row(children: [
              const Expanded(child: Text('الإجمالي', style: TextStyle(fontWeight: FontWeight.bold))),
              Text(money(ordersTotal + taxAmt), style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 17)),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final snap = rental == null ? null : rentalSnap(rental!);
    final shown = items.where((i) => search.isEmpty || '${i['name']}'.contains(search)).toList();
    final rentAmt = snap == null ? 0.0 : snap['amount'] as double;
    final total = ordersTotal + taxAmt + rentAmt;
    final cust = '${cfg?['customer_name'] ?? ''}';
    final occupied = orders.isNotEmpty || rental != null;
    return Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, children: [
        FloatingActionButton.small(
          heroTag: 'cust_fab',
          tooltip: 'بيانات العميل',
          backgroundColor: gold,
          onPressed: () => customerDialog(),
          child: const Icon(Icons.person, color: Colors.black),
        ),
        const SizedBox(height: 10),
        FloatingActionButton.small(
          heroTag: 'ord_fab',
          tooltip: 'طلبات الطاولة',
          backgroundColor: const Color(0xFF4A3526),
          onPressed: () => ordersSheet(),
          child: const Icon(Icons.receipt_long, color: gold),
        ),
      ]),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.only(bottom: 16), children: [
            // hero
            Container(
              margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFF5A4030), Color(0xFF2B1E15)]),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: gold, width: 1)),
              child: Row(children: [
                Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: gold.withOpacity(.15), shape: BoxShape.circle),
                    child: Icon(widget.isRental ? Icons.sports_esports : Icons.table_restaurant, color: gold, size: 30)),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.name, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  Text(cust.isEmpty ? 'بدون عميل' : 'العميل: $cust', style: const TextStyle(color: Colors.white70, fontSize: 13)),
                ])),
                Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(color: (occupied ? const Color(0xFFC0392B) : const Color(0xFF2E9E3E)).withOpacity(.85), borderRadius: BorderRadius.circular(20)),
                    child: Text(occupied ? 'مشغولة' : 'متاحة', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
              ]),
            ),
            if (widget.isRental)
              _card(
                  'الإيجار',
                  Icons.timer,
                  rental == null
                      ? Row(children: [const Expanded(child: Text('لا يوجد إيجار شغال')), FilledButton(onPressed: startRental, child: const Text('بدء إيجار'))])
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${rentalLabel('${rental!['rental_type']}')}', style: const TextStyle(color: Colors.white70)),
                          Center(
                              child: Text('${snap!['timer']}',
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(fontSize: 38, fontWeight: FontWeight.bold, color: snap['expired'] == true ? Colors.redAccent : gold))),
                          Center(child: Text('${snap['count'] == true ? 'الوقت المنقضي' : 'الوقت المتبقي'}  |  حساب الإيجار: ${money(rentAmt)}', style: const TextStyle(color: Colors.white70, fontSize: 12))),
                          const SizedBox(height: 8),
                          Row(children: [
                            if (rental!['rental_type'] != 'unlimited') Expanded(child: OutlinedButton(onPressed: extendRental, child: const Text('وقت إضافي'))),
                            if (rental!['rental_type'] != 'unlimited') const SizedBox(width: 8),
                            Expanded(child: OutlinedButton(onPressed: cancelRental, child: const Text('إلغاء الإيجار'))),
                          ]),
                        ])),
            // add items
            _card(
                'إضافة أصناف',
                Icons.add_shopping_cart,
                Column(children: [
                  TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'بحث عن صنف', isDense: true), onChanged: (v) => setState(() => search = v)),
                  const SizedBox(height: 8),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.35,
                    children: [
                      for (final i in shown)
                        InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => addItem(i),
                          onLongPress: () async {
                            final q = int.tryParse(await askText(context, 'الكمية', num: true, init: '1') ?? '');
                            if (q == null || q < 1) return;
                            for (var k = 0; k < q; k++) {
                              await addItem(i);
                            }
                          },
                          child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(color: const Color(0xFF3F2E22), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x44D4AF37))),
                              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                                Text('${i['name']}', textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                                const SizedBox(height: 2),
                                Text(money(num0(i['price'])), style: const TextStyle(color: gold, fontSize: 12)),
                              ])),
                        ),
                    ],
                  ),
                  const Padding(padding: EdgeInsets.only(top: 6), child: Text('اضغط ضغطة مطولة على الصنف لإضافة كمية', style: TextStyle(color: Colors.white38, fontSize: 11))),
                ])),
            // orders
            _card(
                'الطلبات الحالية',
                Icons.receipt_long,
                Column(children: [
                  Row(children: [
                    Expanded(child: OutlinedButton(onPressed: () => setState(() => unsel.clear()), child: const Text('تحديد الكل', style: TextStyle(fontSize: 12)))),
                    const SizedBox(width: 6),
                    Expanded(child: OutlinedButton(onPressed: () => setState(() => unsel = {for (final o in orders) '${o['id']}'}), child: const Text('إلغاء الكل', style: TextStyle(fontSize: 12)))),
                    const SizedBox(width: 6),
                    if (Prefs.buffet.value) Expanded(child: OutlinedButton(onPressed: sendToBuffet, child: const Text('إرسال للبوفيه', style: TextStyle(fontSize: 12)))),
                  ]),
                  const SizedBox(height: 6),
                  if (orders.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('لا توجد طلبات على هذه الطاولة حالياً', style: TextStyle(color: Colors.white60))),
                  for (final o in orders)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.fromLTRB(0, 2, 6, 2),
                      decoration: BoxDecoration(color: const Color(0x22000000), borderRadius: BorderRadius.circular(12)),
                      child: Row(children: [
                        Checkbox(value: !unsel.contains('${o['id']}'), onChanged: (v) => setState(() => v == true ? unsel.remove('${o['id']}') : unsel.add('${o['id']}'))),
                        Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${o['item_name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                          Row(children: [
                            Text('${money(num0(o['price']))} × ${o['quantity']} = ${money(num0(o['price']) * int0(o['quantity']))}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
                            if (sent.contains('${o['id']}')) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.check_circle, color: Color(0xFF2E9E3E), size: 14)),
                          ]),
                        ])),
                        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.remove_circle_outline, color: gold), onPressed: () => changeQty(o, -1)),
                        Text('${o['quantity']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.add_circle_outline, color: gold), onPressed: () => changeQty(o, 1)),
                      ]),
                    ),
                  if (taxOn && orders.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Row(children: [const Expanded(child: Text('ضريبة القيمة المضافة', style: TextStyle(color: Colors.white70))), Text('${taxRate.toStringAsFixed(0)}%  ${money(taxAmt)}')])),
                ]),
                trailing: Text('${selOrders.length}/${orders.length}', style: const TextStyle(color: Colors.white54))),
            // customer
            _card(
                'بيانات العميل',
                Icons.person,
                Column(children: [
                  DropdownButtonFormField<String>(
                    value: customers.any((x) => x['customer_name'] == pickedCust) ? pickedCust : null,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'اختر عميلاً محفوظاً'),
                    items: [for (final x in customers) DropdownMenuItem(value: '${x['customer_name']}', child: Text('${x['customer_name']}${(x['phone'] ?? '').toString().isEmpty ? '' : ' - ${x['phone']}'}', overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setState(() {
                      pickedCust = v;
                      newCust.text = v ?? '';
                    }),
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: newCust, decoration: const InputDecoration(labelText: 'أو اكتب اسم العميل')),
                  CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: saveCust, onChanged: (v) => setState(() => saveCust = v ?? false), title: const Text('حفظ العميل في القائمة', style: TextStyle(fontSize: 13))),
                  Row(children: [
                    Expanded(child: FilledButton(onPressed: () => saveCustomerForm(), child: const Text('حفظ العميل'))),
                    if (cust.isNotEmpty) const SizedBox(width: 8),
                    if (cust.isNotEmpty) Expanded(child: OutlinedButton(onPressed: () => saveCustomerForm(remove: true), child: const Text('إزالة العميل'))),
                  ]),
                ])),
          ]),
        ),
        Material(
          color: const Color(0xFF1F140E),
          elevation: 12,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Row(children: [
                Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('إجمالي المحدد', style: TextStyle(color: Colors.white60, fontSize: 12)),
                  Text(money(total), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: gold)),
                ])),
                FilledButton.icon(icon: const Icon(Icons.payments), onPressed: (selOrders.isEmpty && rental == null) ? null : pay, label: const Text('معاينة الإغلاق والدفع')),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// A table with nothing on it has no customer: when its last order line goes, or a
/// rental is cancelled, the customer name goes with it, so a free table never shows a
/// customer it no longer has. Closing a table clears the name inside closeTable().
Future<void> clearCustomerIfEmpty(String tableId) async {
  final left = await Db.one('SELECT COUNT(*) n FROM orders WHERE table_id=?', [tableId]);
  if (int0(left?['n']) != 0) return;
  final rent = await Db.one("SELECT COUNT(*) n FROM rental_tables WHERE table_id=? AND status='active'", [tableId]);
  if (int0(rent?['n']) != 0) return;
  final cfg = await Db.one('SELECT customer_name FROM tables_config WHERE id=?', [tableId]);
  if ('${cfg?['customer_name'] ?? ''}'.trim().isEmpty) return;
  await Db.update('tables_config', {'customer_name': ''}, 'id=?', [tableId], rowId: tableId);
  await Db.update('orders', {'customer_name': ''}, 'table_id=?', [tableId]);
}

/// Close a table: write sales rows, consume raw materials, clear orders. Mirrors PHP TablesController.
/// Returns an error message or null on success.
Future<String?> closeTable(String tableId, String tableName, String method, List<Map<String, Object?>> orders, Map<String, Object?>? rental) async {
  final db = Db.d;
  final now = DateTime.now();
  final closeTime = ts(now);
  final bd = bizDate(now);
  final month = two(DateTime.parse(bd).month), year = '${DateTime.parse(bd).year}';
  final cust = '${(await Db.one('SELECT customer_name FROM tables_config WHERE id=?', [tableId]))?['customer_name'] ?? ''}';

  // materials needed
  final itemRows = await Db.q('SELECT name, raw_materials FROM items');
  final recipe = {for (final r in itemRows) '${r['name']}': parseJsonList('${r['raw_materials'] ?? ''}')};
  final need = <String, double>{};
  for (final o in orders) {
    for (final m in recipe['${o['item_name']}'] ?? []) {
      final name = '${m['material']}';
      need[name] = (need[name] ?? 0) + num0(m['quantity']) * int0(o['quantity']);
    }
  }
  for (final e in need.entries) {
    final inv = await Db.one('SELECT stock FROM inventory WHERE name=?', [e.key]);
    if (inv != null && num0(inv['stock']) < e.value) {
      return 'المخزون مش كفاية للخامة ${e.key}: المتاح ${num0(inv['stock'])} والمطلوب ${e.value}';
    }
  }
  final snap = rental == null ? null : rentalSnap(rental);
  try {
  await db.transaction((tx) async {
    final merged = <String, Map<String, Object?>>{};
    for (final o in orders) {
      final k = '${o['item_name']}|${num0(o['price'])}';
      merged.update(k, (m) => {...m, 'quantity': int0(m['quantity']) + int0(o['quantity'])}, ifAbsent: () => {'item_name': o['item_name'], 'price': num0(o['price']), 'quantity': int0(o['quantity']), 'order_time': o['order_time']});
    }
    for (final m in merged.values) {
      final id = newId('sale_');
      await Db.insertIn(tx, 'sales', {
        'id': id,
        'table_id': tableId,
        'item_name': m['item_name'],
        'price': m['price'],
        'quantity': m['quantity'],
        'order_time': m['order_time'],
        'close_time': closeTime,
        'shift_id': Session.shiftId,
        'cashier_name': Session.name,
        'customer_name': cust,
        'month': month,
        'year': year,
        'business_date': bd,
        'payment_method': method,
      });
    }
    if (rental != null && snap != null) {
      final id = newId('sale_');
      await Db.insertIn(tx, 'sales', {
        'id': id,
        'table_id': tableId,
        'item_name': 'إيجار طاولة $tableName (${rentalLabel('${rental['rental_type']}')})',
        'price': snap['amount'],
        'quantity': 1,
        'order_time': rental['start_time'],
        'close_time': closeTime,
        'shift_id': Session.shiftId,
        'cashier_name': Session.name,
        'customer_name': '',
        'month': month,
        'year': year,
        'business_date': bd,
        'payment_method': method,
      });
      await Db.updateIn(tx, 'rental_tables', {'status': 'closed'}, 'id=?', [rental['id']]);
    }
    for (final e in need.entries) {
      final inventory = await tx.rawQuery('SELECT id,stock FROM inventory WHERE name=? LIMIT 2', [e.key]);
      if (inventory.length > 1) throw StateError('Ambiguous recipe inventory');
      if (inventory.isNotEmpty) {
        final item = inventory.single;
        if (num0(item['stock']) < e.value) throw StateError('Recipe stock changed before checkout');
        await Db.changeStockIn(tx, '${item['id']}', -e.value);
      }
      await Db.recordDailyIn(tx, bd, e.key, e.value);
    }
    for (final o in orders) {
      await Db.deleteIn(tx, 'orders', 'id=?', [o['id']]);
      await tx.delete('kitchen_order_states', where: 'order_id=?', whereArgs: [o['id']]);
    }
    final left = await tx.rawQuery('SELECT COUNT(*) n FROM orders WHERE table_id=?', [tableId]);
    if (int0(left.first['n']) == 0) await Db.updateIn(tx, 'tables_config', {'customer_name': ''}, 'id=?', [tableId]);
  });
  } catch (_) { return 'متمش قفل الطاولة. راجع المخزون وحاول تاني.'; }
  Db.changes.value++;
    DbChanges.bumpAll();
  return null;
}
