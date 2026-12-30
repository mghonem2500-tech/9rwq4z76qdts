import 'package:flutter/material.dart';
import 'core.dart';

const gold = Color(0xFFD4AF37);
const ink = Color(0xFF241912);
const panel = Color(0xFF34261D);

/// Screens open instantly: the incoming page is drawn, no slide, no fade, no zoom.
class NoMotionPageTransitionsBuilder extends PageTransitionsBuilder {
  const NoMotionPageTransitionsBuilder();
  @override
  Widget buildTransitions<T>(PageRoute<T>? route, BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, Widget child) =>
      child;
}

ThemeData luxTheme() {
  final base = ColorScheme.fromSeed(seedColor: gold, brightness: Brightness.dark).copyWith(
      primary: gold, onPrimary: Colors.black, surface: panel, secondary: const Color(0xFFB08D57));
  return ThemeData(
    useMaterial3: true,
    colorScheme: base,
    // No motion, anywhere. Ripples, page slides and fades are decoration, and on a weak
    // phone every frame of them is time the cashier waits. Screens are on screen at once.
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: const Color(0x22D4AF37),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: NoMotionPageTransitionsBuilder(),
      TargetPlatform.iOS: NoMotionPageTransitionsBuilder(),
      TargetPlatform.fuchsia: NoMotionPageTransitionsBuilder(),
      TargetPlatform.linux: NoMotionPageTransitionsBuilder(),
      TargetPlatform.macOS: NoMotionPageTransitionsBuilder(),
      TargetPlatform.windows: NoMotionPageTransitionsBuilder(),
    }),
    // Latin glyphs (model names, API keys, numbers) must never fall back to tofu
    // if an Arabic-only font is ever set as the app font: Android always ships Roboto.
    fontFamilyFallback: const ['Roboto', 'Noto Sans Arabic', 'Noto Naskh Arabic', 'Noto Sans', 'sans-serif'],
    scaffoldBackgroundColor: ink,
    appBarTheme: const AppBarTheme(
        backgroundColor: ink, foregroundColor: gold, elevation: 0, centerTitle: true,
        titleTextStyle: TextStyle(color: gold, fontSize: 20, fontWeight: FontWeight.bold, letterSpacing: .5)),
    cardTheme: CardTheme(
        color: panel, elevation: 0, margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: const BorderSide(color: Color(0x33D4AF37)))),
    listTileTheme: const ListTileThemeData(iconColor: gold, textColor: Color(0xFFF3E9D2)),
    navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF1F140E),
        elevation: 8,
        height: 66,
        indicatorColor: const Color(0x33D4AF37),
        labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 11, color: Color(0xFFF3E9D2)))),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0x1FFFFFFF),
        labelStyle: const TextStyle(color: Color(0xFFCDBB95)),
        hintStyle: const TextStyle(color: Colors.white38),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0x55D4AF37))),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0x44D4AF37))),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: gold, width: 1.4))),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            backgroundColor: gold,
            foregroundColor: const Color(0xFF1B120C),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
            elevation: 2,
            shadowColor: const Color(0x66000000))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            foregroundColor: gold,
            side: const BorderSide(color: Color(0x88D4AF37)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14))),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: gold)),
    dialogTheme: DialogTheme(backgroundColor: panel, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: gold, foregroundColor: Colors.black),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
    pageTransitionsTheme: PageTransitionsTheme(builders: {
      TargetPlatform.android: ZoomPageTransitionsBuilder(),
    }),
  );
}

// ---------- Sales returns ----------
class SalesReturnsPage extends StatelessWidget {
  const SalesReturnsPage({super.key});
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM sales_returns ORDER BY returned_at DESC LIMIT 200'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton(
                child: const Icon(Icons.undo),
                onPressed: () async {
                  if (!Session.isManager) return toast(ctx, 'للمدير فقط');
                  final recent = await Db.q("SELECT * FROM sales WHERE business_date=? ORDER BY close_time DESC LIMIT 60", [bizDate()]);
                  if (!ctx.mounted) return;
                  final names = [for (final s in recent) '${s['item_name']} | ${money(num0(s['price']))} x${s['quantity']} | ${s['id']}'];
                  final pick = await pickOne(ctx, 'اختار عملية بيع اليوم', names);
                  if (pick == null) return;
                  final s = recent[names.indexOf(pick)];
                  if (!ctx.mounted) return;
                  final q = int.tryParse(await askText(ctx, 'كمية المرتجع (من ${s['quantity']})', num: true, init: '1') ?? '');
                  if (q == null || q < 1 || q > int0(s['quantity'])) return;
                  if (!ctx.mounted) return;
                  final reason = await askText(ctx, 'السبب') ?? '';
                  final now = DateTime.now();
                  final price = num0(s['price']);
                  await Db.insert('sales_returns', {
                    'id': newId('ret_'), 'sale_id': s['id'], 'table_id': s['table_id'], 'item_name': s['item_name'],
                    'customer_name': s['customer_name'], 'cashier_name': s['cashier_name'], 'returned_by': Session.name,
                    'payment_method': s['payment_method'], 'unit_price': price, 'returned_quantity': q, 'returned_total': price * q,
                    'reason': reason, 'shift_id': Session.shiftId, 'business_date': bizDate(now),
                    'returned_at': ts(now), 'created_at': ts(now),
                  });
                }),
            body: l.isEmpty
                ? const Center(child: Text('مفيش مرتجعات'))
                : ListView(children: [
                    for (final e in l)
                      Card(
                          child: ListTile(
                              title: Text('${e['item_name']} x${e['returned_quantity']}'),
                              subtitle: Text('${e['returned_at']} ${e['reason'] ?? ''}'),
                              trailing: Text(money(num0(e['returned_total']))))),
                  ]),
          );
        },
      ));
}

// ---------- Admin expenses ----------
class AdminExpensesPage extends StatelessWidget {
  const AdminExpensesPage({super.key});
  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT * FROM admin_expenses ORDER BY date DESC LIMIT 200'),
        builder: (ctx, snap) {
          final l = snap.data ?? [];
          return Scaffold(
            backgroundColor: Colors.transparent,
            floatingActionButton: FloatingActionButton(
                child: const Icon(Icons.add),
                onPressed: () async {
                  final desc = await askText(ctx, 'بيان المصروف الإداري');
                  if (desc == null || desc.isEmpty || !ctx.mounted) return;
                  final amt = double.tryParse(await askText(ctx, 'المبلغ', num: true) ?? '');
                  if (amt == null) return;
                  final now = DateTime.now();
                  await Db.insert('admin_expenses', {
                    'id': newId('adm_'), 'amount': amt, 'description': desc, 'date': ts(now),
                    'shift_id': Session.shiftId, 'month': two(now.month), 'year': '${now.year}', 'business_date': bizDate(now),
                  });
                }),
            body: ListView(children: [
              for (final e in l)
                Card(
                    child: ListTile(
                        title: Text('${e['description']}'),
                        subtitle: Text('${e['date']}'),
                        trailing: Text(money(num0(e['amount']))))),
            ]),
          );
        },
      ));
}

// ---------- Kitchen / buffet orders (الطلبات) ----------
class KitchenPage extends StatefulWidget {
  const KitchenPage({super.key});
  @override
  State<KitchenPage> createState() => _KitchenPageState();
}

class _KitchenPageState extends State<KitchenPage> {
  bool showDone = false;

  Future<List<Map<String, Object?>>> load() => Db.q(
      "SELECT o.id, o.table_id, o.item_name, o.quantity, o.order_time, COALESCE(k.prepared,0) prepared, COALESCE(k.cancelled,0) cancelled, "
      "(SELECT name FROM tables_config t WHERE t.id=o.table_id) tname FROM orders o LEFT JOIN kitchen_order_states k ON k.order_id=o.id "
      "ORDER BY o.order_time ASC");

  Future<void> setPrepared(Map<String, Object?> o, bool v) async {
    final now = ts(DateTime.now());
    final ex = await Db.one('SELECT order_id FROM kitchen_order_states WHERE order_id=?', [o['id']]);
    if (ex == null) {
      await Db.d.insert('kitchen_order_states', {
        'order_id': o['id'], 'table_id': o['table_id'], 'batch_uuid': newId('b_'), 'pending': v ? 0 : 1, 'sent': 1,
        'prepared': v ? 1 : 0, 'prepared_at': v ? now : null, 'item_name': o['item_name'], 'quantity': o['quantity'], 'order_time': o['order_time'],
      });
    } else {
      await Db.d.update('kitchen_order_states', {'prepared': v ? 1 : 0, 'pending': v ? 0 : 1, 'prepared_at': v ? now : null, 'updated_at': now}, where: 'order_id=?', whereArgs: [o['id']]);
    }
    Db.changes.value++;
    DbChanges.bumpAll();
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: load(),
        builder: (ctx, snap) {
          final all = snap.data ?? [];
          final list = all.where((o) => int0(o['cancelled']) == 0 && (int0(o['prepared']) == 1) == showDone).toList();
          final byTable = <String, List<Map<String, Object?>>>{};
          for (final o in list) {
            byTable.putIfAbsent('${o['tname'] ?? o['table_id']}', () => []).add(o);
          }
          return Column(children: [
            Container(
              padding: EdgeInsets.fromLTRB(16, 12 + MediaQuery.of(c).padding.top, 16, 12),
              decoration: const BoxDecoration(
                  gradient: LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF1F140E)]),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
                  border: Border(bottom: BorderSide(color: gold, width: 1.5))),
              child: Column(children: [
                const Row(children: [
                  Icon(Icons.restaurant, color: gold),
                  SizedBox(width: 8),
                  Expanded(child: Text('طلبات البوفيه / المطبخ', style: TextStyle(color: gold, fontSize: 20, fontWeight: FontWeight.bold))),
                ]),
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [ButtonSegment(value: false, label: Text('قيد التحضير')), ButtonSegment(value: true, label: Text('جاهز'))],
                  selected: {showDone},
                  onSelectionChanged: (s) => setState(() => showDone = s.first),
                ),
              ]),
            ),
            Expanded(
              child: byTable.isEmpty
                  ? const Center(child: Text('مفيش طلبات'))
                  : ListView(padding: const EdgeInsets.only(top: 8), children: [
                      for (final e in byTable.entries)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Row(children: [
                                const Icon(Icons.table_restaurant, color: gold, size: 20),
                                const SizedBox(width: 6),
                                Text(e.key, style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16)),
                              ]),
                              const Divider(color: Color(0x44D4AF37)),
                              for (final o in e.value)
                                Row(children: [
                                  Expanded(child: Text('${o['item_name']}  x${o['quantity']}', style: const TextStyle(fontSize: 15))),
                                  Text('${o['order_time']}'.length >= 16 ? '${o['order_time']}'.substring(11, 16) : '', style: const TextStyle(fontSize: 12, color: Colors.white60)),
                                  IconButton(
                                      icon: Icon(showDone ? Icons.undo : Icons.check_circle, color: showDone ? Colors.white60 : const Color(0xFF2E9E3E)),
                                      onPressed: () => setPrepared(o, !showDone)),
                                ]),
                            ]),
                          ),
                        ),
                    ]),
            ),
          ]);
        },
      ));
}
