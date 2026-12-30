import 'dart:async';
import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart';
import 'main.dart';
import 'pages.dart';
import 'pages2.dart';
import 'pages3.dart';
import 'tables.dart';

/// App-wide switches (buffet on/off).
class Prefs {
  static final buffet = ValueNotifier<bool>(true);
  static final moreGrid = ValueNotifier<bool>(true);
  /// Weak phones: no entrance animation, no translucency, no shimmer.
  static final reduceFx = ValueNotifier<bool>(false);
  /// Offline mode: one device. Sync keeps uploading the data as a backup, but nothing
  /// waits for the network: shifts open and close locally, the app never pulls (a pull
  /// is only for restoring after an import), and the update check and القهوجي's AI
  /// stay off until the mode is switched back.
  static final offline = ValueNotifier<bool>(false);
  static Future<void> load() async {
    try {
      buffet.value = await getSetting('buffet_enabled', '1') == '1';
      moreGrid.value = await getSetting('more_grid', '1') == '1';
      reduceFx.value = await getSetting('reduce_fx', '0') == '1';
      offline.value = (await Db.kv('offline_mode')) == '1';
    } catch (_) {}
  }

  static Future<void> setReduceFx(bool v) async {
    reduceFx.value = v;
    await putSetting('reduce_fx', v ? '1' : '0');
  }

  static Future<void> setMoreGrid(bool v) async {
    moreGrid.value = v;
    await putSetting('more_grid', v ? '1' : '0');
  }

  static Future<void> setOffline(bool v) async {
    offline.value = v;
    await Db.setKv('offline_mode', v ? '1' : '0');
  }

  static Future<void> setBuffet(bool v) async {
    buffet.value = v;
    await putSetting('buffet_enabled', v ? '1' : '0');
  }
}

/// Materials at or below their minimum stock (same rule everywhere).
Future<List<Map<String, Object?>>> lowStock() =>
    Db.q('SELECT * FROM inventory WHERE COALESCE(min_stock,0)>0 AND COALESCE(stock,0)<=COALESCE(min_stock,0) ORDER BY (COALESCE(stock,0)/min_stock) ASC, name');

/// Light entrance animation (fade + small slide). Cheap: one tween per widget.
class FadeSlide extends StatelessWidget {
  final Widget child;
  final int index;
  const FadeSlide({super.key, required this.child, this.index = 0});
  @override
  Widget build(BuildContext c) => ValueListenableBuilder<bool>(
        valueListenable: Prefs.reduceFx,
        builder: (c, reduce, _) => reduce
            ? child
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: Duration(milliseconds: 240 + (index.clamp(0, 12)) * 35),
                curve: Curves.easeOutCubic,
                builder: (c, v, ch) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, (1 - v) * 14), child: ch)),
                child: child,
              ),
      );
}

/// Depth without blur: a light top edge, a warm body and a soft shadow.
/// This is what makes the app read as glass on a weak phone with zero blur cost.
BoxDecoration luxBox({double r = 18, bool glow = false}) => BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: glow
            ? const [Color(0xFF4A3627), Color(0xFF33241A), Color(0xFF241912)]
            : const [Color(0xFF3C2C21), Color(0xFF2E2118), Color(0xFF231810)],
        stops: const [0, .55, 1],
      ),
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: glow ? gold : const Color(0x55D4AF37), width: glow ? 1.4 : 1),
      boxShadow: [
        const BoxShadow(color: Color(0x66000000), blurRadius: 10, offset: Offset(0, 4)),
        if (glow) BoxShadow(color: gold.withValues(alpha: .16), blurRadius: 18, spreadRadius: 1),
      ],
    );

/// Translucent "glass" tile: layered alpha gradients plus a hairline. No BackdropFilter,
/// so it costs the same as a flat colour on a cheap GPU.
BoxDecoration luxGlass({double r = 18, bool active = false, bool dark = false}) => BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: dark
            ? const [Color(0xCC1B120C), Color(0xE61F150F)]
            : active
                ? const [Color(0x66D4AF37), Color(0x1FD4AF37)]
                : const [Color(0x14FFFFFF), Color(0x08FFFFFF)],
      ),
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: active ? gold : const Color(0x33FFFFFF), width: active ? 1.4 : 1),
      boxShadow: const [BoxShadow(color: Color(0x4D000000), blurRadius: 8, offset: Offset(0, 3))],
    );

/// Gold gradient text, drawn once per frame with a shader mask (no animation).
class GoldTitle extends StatelessWidget {
  final String text;
  final double size;
  final TextAlign align;
  const GoldTitle(this.text, {super.key, this.size = 20, this.align = TextAlign.right});
  @override
  Widget build(BuildContext c) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (b) => const LinearGradient(
            begin: Alignment.centerRight, end: Alignment.centerLeft, colors: [Color(0xFFF3D98B), Color(0xFFD4AF37), Color(0xFF9C7A22)]).createShader(b),
        child: Text(text, textAlign: align, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: size, fontWeight: FontWeight.bold, letterSpacing: .2)),
      );
}

/// Button press feedback that is one scale tween and nothing else.
class PressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const PressScale({super.key, required this.child, this.onTap});
  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool down = false;
  @override
  Widget build(BuildContext c) => ValueListenableBuilder<bool>(
        valueListenable: Prefs.reduceFx,
        builder: (c, reduce, _) => GestureDetector(
          onTapDown: (_) => reduce ? null : setState(() => down = true),
          onTapCancel: () => reduce ? null : setState(() => down = false),
          onTapUp: (_) => reduce ? null : setState(() => down = false),
          onTap: widget.onTap,
          child: AnimatedScale(scale: down ? .96 : 1, duration: const Duration(milliseconds: 90), child: widget.child),
        ),
      );
}

/// Small label/value chip used in headers and stat rows.
Widget luxChip(String label, String value, {IconData? icon, bool highlight = false}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: luxGlass(r: 14, active: highlight),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 14, color: gold), const SizedBox(width: 6)],
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: const TextStyle(color: Colors.white60, fontSize: 10)),
          Text(value, style: TextStyle(color: highlight ? gold : Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
        ]),
      ]),
    );

class ShiftCard extends StatefulWidget {
  const ShiftCard({super.key});
  @override
  State<ShiftCard> createState() => _ShiftCardState();
}

class _ShiftCardState extends State<ShiftCard> {
  Future<List<Object?>>? _future;
  Timer? _t;

  Future<List<Object?>> _load() async {
    final sh = await Session.loadShift();
    if (sh == null) return <Object?>[null, 0.0, 0.0, 0.0, 0];
    final st = await Biz.stats('${sh['business_date']}');
    return <Object?>[sh, st['expected'], st['total_sales'], st['expenses']! + st['salaries']!, st['count']!.toInt()];
  }

  void _refresh() {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _future = _load());
    });
  }

  @override
  void initState() {
    super.initState();
    _future = _load();
    Db.changes.addListener(_refresh);
  }

  @override
  void dispose() {
    Db.changes.removeListener(_refresh);
    _t?.cancel();
    super.dispose();
  }

  Widget _kv(String k, String v, {bool big = false}) => Expanded(
        child: Column(children: [
          Text(k, style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 2),
          FittedBox(child: Text(v, style: TextStyle(color: big ? gold : Colors.white, fontSize: big ? 22 : 14, fontWeight: FontWeight.bold))),
        ]),
      );

  @override
  Widget build(BuildContext ctx) => DbBuilder((c) => FutureBuilder<List<Object?>>(
        future: _future ??= _load(),
        builder: (ctx, snap) {
          final d = snap.data;
          final sh = d?[0] as Map<String, Object?>?;
          return Container(
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            padding: const EdgeInsets.all(14),
            decoration: luxBox(glow: true),
            child: sh == null
                ? Row(children: [
                    const Icon(Icons.lock_clock, color: gold, size: 32),
                    const SizedBox(width: 10),
                    const Expanded(child: Text('لا توجد وردية مفتوحة', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))),
                    FilledButton.icon(
                        onPressed: () async {
                          await ShiftsPage.open(ctx);
                          if (mounted) setState(() {});
                        },
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('فتح وردية')),
                  ])
                : Column(children: [
                    Row(children: [
                      const Icon(Icons.account_balance_wallet, color: gold),
                      const SizedBox(width: 8),
                      Expanded(child: Text('وردية ${sh['cashier_name']} - من ${'${sh['start_time']}'.length >= 16 ? '${sh['start_time']}'.substring(11, 16) : ''}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                      OutlinedButton(
                          style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: gold)),
                          onPressed: () async {
                            await ShiftsPage.close(ctx);
                            if (mounted) setState(() {});
                          },
                          child: const Text('قفل الوردية')),
                    ]),
                    const SizedBox(height: 12),
                    Row(children: [_kv('كاش الدرج الحالي', money(d![1] as double), big: true)]),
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
      ));
}

/// Home: header, shift, low-stock alert, stats, page buttons, analytics.
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Future<Map<String, Object?>>? _future;
  Timer? _t;

  void _refresh() {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _future = load());
    });
  }

  @override
  void initState() {
    super.initState();
    _future = load();
    Db.changes.addListener(_refresh);
  }

  @override
  void dispose() {
    Db.changes.removeListener(_refresh);
    _t?.cancel();
    super.dispose();
  }

  Future<Map<String, Object?>> load() async {
    final bd = bizDate();
    final st = await Biz.stats(bd);
    final low = await lowStock();
    final busy = await Db.one('SELECT COUNT(DISTINCT table_id) n FROM orders');
    final rent = await Db.one("SELECT COUNT(*) n FROM rental_tables WHERE status='active'");
    final days = await Db.q('SELECT business_date d, SUM(price*quantity) t FROM sales WHERE business_date>=? GROUP BY business_date ORDER BY business_date', [bizDate(DateTime.now().subtract(const Duration(days: 6)))]);
    var top = await Db.q('SELECT item_name n, SUM(quantity) q, SUM(price*quantity) t FROM sales WHERE business_date=? GROUP BY item_name ORDER BY t DESC LIMIT 5', [bd]);
    var topLabel = 'الأكثر مبيعاً اليوم';
    if (top.isEmpty) {
      top = await Db.q('SELECT item_name n, SUM(quantity) q, SUM(price*quantity) t FROM sales WHERE business_date>=? GROUP BY item_name ORDER BY t DESC LIMIT 5', [bizDate(DateTime.now().subtract(const Duration(days: 30)))]);
      topLabel = 'الأكثر مبيعاً آخر 30 يوم';
    }
    final pay = await Db.q("SELECT COALESCE(payment_method,'cash') m, SUM(price*quantity) t FROM sales WHERE business_date=? GROUP BY m", [bd]);
    return {'st': st, 'low': low, 'busy': int0(busy?['n']) + int0(rent?['n']), 'days': days, 'top': top, 'topLabel': topLabel, 'pay': pay, 'cafe': await getSetting('cafe_name', 'نظام الكافيه')};
  }

  Widget header(String cafe) => Container(
        padding: EdgeInsets.fromLTRB(16, 12 + MediaQuery.of(context).padding.top, 8, 18),
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF6B4C36), Color(0xFF3A281C), Color(0xFF1B120C)]),
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
          border: Border(bottom: BorderSide(color: Color(0x88D4AF37), width: 1.2)),
          boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 14, offset: Offset(0, 6))],
        ),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [Color(0xFFF3D98B), Color(0xFF9C7A22)]),
              boxShadow: [BoxShadow(color: gold.withValues(alpha: .35), blurRadius: 10, spreadRadius: 1)],
            ),
            child: ClipOval(child: Image.asset('assets/logo.png', width: 44, height: 44)),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            GoldTitle(cafe, size: 21),
            const SizedBox(height: 2),
            Row(children: [
              const Icon(Icons.person_outline, size: 13, color: Colors.white54),
              const SizedBox(width: 4),
              Flexible(child: Text('أهلاً ${Session.name}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12))),
            ]),
          ])),
          ValueListenableBuilder<bool>(
              valueListenable: Prefs.buffet,
              builder: (c, on, _) => IconButton(
                    tooltip: on ? 'البوفيه شغال' : 'البوفيه مقفول',
                    icon: Icon(on ? Icons.restaurant : Icons.no_meals, color: on ? gold : Colors.white38),
                    onPressed: () async {
                      await Prefs.setBuffet(!on);
                      if (mounted) {
                        toast(context, !on ? 'تم تشغيل البوفيه' : 'تم قفل البوفيه');
                        setState(() {});
                      }
                    },
                  )),
          const SyncIcon(),
          IconButton(icon: const Icon(Icons.logout, color: Colors.white70, size: 20), onPressed: () => logout(context)),
        ]),
      );

  Widget sectionTitle(String t, IconData ic) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Row(children: [Icon(ic, color: gold, size: 20), const SizedBox(width: 8), Text(t, style: const TextStyle(color: gold, fontSize: 17, fontWeight: FontWeight.bold))]),
      );

  Widget pageButtons() {
    final entries = menuEntries().where((e) => e.$1 != 'لوحة التحكم').toList();
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 1.0),
      itemCount: entries.length + 1,
      itemBuilder: (c, i) {
        final e = i == 0 ? ('لوحة التحكم', Icons.dashboard, const DashboardPage() as Widget) : entries[i - 1];
        return FadeSlide(
          index: i ~/ 3,
          child: Material(
            color: Colors.transparent,
            child: Ink(
              decoration: luxBox(r: 20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => openPage(c, e.$1, e.$3),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [gold.withOpacity(.30), gold.withOpacity(.08)])),
                        child: Icon(e.$2, color: gold, size: 26)),
                    const SizedBox(height: 8),
                    Text(e.$1, textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, height: 1.2)),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget weekChart(List<Map<String, Object?>> days) {
    final map = {for (final d in days) '${d['d']}': num0(d['t'])};
    final labels = <String>[], vals = <double>[];
    for (var k = 6; k >= 0; k--) {
      final day = DateTime.now().subtract(Duration(days: k));
      final key = bizDate(day);
      labels.add(key.substring(8));
      vals.add(map[key] ?? 0);
    }
    final mx = vals.fold<double>(1, (a, b) => b > a ? b : a);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
      decoration: luxBox(),
      child: SizedBox(
        height: 150,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var k = 0; k < 7; k++)
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Text(vals[k] == 0 ? '' : vals[k].round().toString(), style: const TextStyle(fontSize: 9, color: Colors.white70)),
                const SizedBox(height: 3),
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: vals[k] / mx),
                  duration: Duration(milliseconds: 500 + k * 60),
                  curve: Curves.easeOutCubic,
                  builder: (c, v, _) => Container(
                    height: 4 + 100 * v,
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [k == 6 ? gold : const Color(0xFFD2A178), const Color(0xFF8A5A3A)])),
                  ),
                ),
                const SizedBox(height: 4),
                Text(labels[k], style: TextStyle(fontSize: 10, color: k == 6 ? gold : Colors.white60)),
              ]),
            ),
        ]),
      ),
    );
  }

  Widget topList(List<Map<String, Object?>> top) {
    if (top.isEmpty) return Container(margin: const EdgeInsets.symmetric(horizontal: 12), padding: const EdgeInsets.all(16), decoration: luxBox(), child: const Center(child: Text('لا توجد مبيعات بعد', style: TextStyle(color: Colors.white60))));
    final mx = top.fold<double>(1, (a, b) => num0(b['t']) > a ? num0(b['t']).toDouble() : a);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.all(12),
      decoration: luxBox(),
      child: Column(children: [
        for (var k = 0; k < top.length; k++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(children: [
              Row(children: [
                CircleAvatar(radius: 11, backgroundColor: gold.withOpacity(.2), child: Text('${k + 1}', style: const TextStyle(fontSize: 11, color: gold))),
                const SizedBox(width: 8),
                Expanded(child: Text('${top[k]['n']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
                Text('${num0(top[k]['q']).round()} ×  ${money(num0(top[k]['t']))}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ]),
              const SizedBox(height: 4),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: num0(top[k]['t']) / mx),
                duration: const Duration(milliseconds: 600),
                curve: Curves.easeOut,
                builder: (c, v, _) => ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: v, minHeight: 5, backgroundColor: Colors.white10, color: gold)),
              ),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder<Map<String, Object?>>(
        future: _future ??= load(),
        builder: (ctx, snap) {
          final d = snap.data;
          final st = d?['st'] as Map<String, double>?;
          final low = (d?['low'] as List<Map<String, Object?>>?) ?? [];
          final pay = (d?['pay'] as List<Map<String, Object?>>?) ?? [];
          String pm(String k) => money(pay.where((e) => e['m'] == k).fold<double>(0, (a, e) => a + num0(e['t'])));
          return ListView(padding: const EdgeInsets.only(bottom: 90), children: [
            header('${d?['cafe'] ?? 'نظام الكافيه'}'),
            const ShiftCard(),
            ValueListenableBuilder<String>(
              valueListenable: Sync.conflict,
              builder: (c, msg, _) => msg.isEmpty
                  ? const SizedBox.shrink()
                  : Container(
                      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.red.withValues(alpha: .15), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.redAccent)),
                      child: Row(children: [
                        const Icon(Icons.error_outline, color: Colors.redAccent),
                        const SizedBox(width: 10),
                        Expanded(child: Text(msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                      ]),
                    ),
            ),
            if (low.isNotEmpty)
              FadeSlide(
                child: InkWell(
                  onTap: () => openPage(ctx, 'المخزون', const InventoryPage()),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0x33E67E22), borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.orange)),
                    child: Row(children: [
                      const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 30),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('تنبيه: ${low.length} من الخامات وصلت للحد الأدنى', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.orange)),
                        Text(low.take(4).map((e) => '${e['name']} (${num0(e['stock'])})').join('، ') + (low.length > 4 ? '...' : ''), style: const TextStyle(fontSize: 12, color: Colors.white70)),
                      ])),
                      const Icon(Icons.chevron_left, color: Colors.orange),
                    ]),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Wrap(children: [
                sumCard('مبيعات اليوم', money(st?['total_sales'] ?? 0), Icons.trending_up),
                sumCard('عدد الفواتير', '${(st?['count'] ?? 0).round()}', Icons.receipt_long),
                sumCard('المصروفات', money(st?['expenses'] ?? 0), Icons.money_off, color: Colors.redAccent),
                sumCard('صافي اليوم', money(st?['net'] ?? 0), Icons.savings, color: const Color(0xFF4CAF50)),
                sumCard('طاولات مفتوحة', '${d?['busy'] ?? 0}', Icons.table_restaurant),
                sumCard('نواقص المخزون', '${low.length}', Icons.inventory, color: low.isEmpty ? const Color(0xFF4CAF50) : Colors.orange),
              ]),
            ),
            sectionTitle('الصفحات', Icons.grid_view_rounded),
            pageButtons(),
            sectionTitle('مبيعات آخر 7 أيام', Icons.show_chart),
            weekChart((d?['days'] as List<Map<String, Object?>>?) ?? []),
            sectionTitle('${d?['topLabel'] ?? 'الأكثر مبيعاً'}', Icons.emoji_events),
            topList((d?['top'] as List<Map<String, Object?>>?) ?? []),
            sectionTitle('طرق الدفع اليوم', Icons.payments),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(children: [
                sumCard('كاش', pm('cash'), Icons.money),
                sumCard('فيزا', pm('card'), Icons.credit_card),
                sumCard('تحويل', pm('transfer'), Icons.swap_horiz),
              ]),
            ),
          ]);
        },
      ));
}

/// Add [qty] of [item] to a table (same merge rules as the table screen). Returns an error message or null.
Future<String?> addOrderLine(String tableId, Map<String, Object?> item, int qty) async {
  if (Session.shift == null) return 'افتح وردية الأول';
  final ex = await Db.q('SELECT * FROM orders WHERE table_id=? AND item_name=? AND price=?', [tableId, item['name'], num0(item['price'])]);
  final now = DateTime.now();
  if (ex.isNotEmpty) {
    await Db.update('orders', {'quantity': int0(ex.first['quantity']) + qty}, 'id=?', [ex.first['id']]);
  } else {
    final cfg = await Db.one('SELECT customer_name FROM tables_config WHERE id=?', [tableId]);
    await Db.insert('orders', {
      'id': newId('ord_'), 'table_id': tableId, 'item_name': item['name'], 'price': num0(item['price']), 'quantity': qty, 'order_time': ts(now),
      'shift_id': Session.shiftId, 'customer_name': cfg?['customer_name'] ?? '', 'month': now.month, 'year': now.year, 'business_date': bizDate(now),
      'status': 'pending', 'payment_status': 'pending', 'total_amount': num0(item['price']) * qty, 'created_at': ts(now),
    });
  }
  return null;
}

/// نقاط البيع: only the OPEN tables, for easy follow-up.
class PosPage extends StatefulWidget {
  const PosPage({super.key});
  @override
  State<PosPage> createState() => _PosPageState();
}

class _PosPageState extends State<PosPage> {
  Timer? t;
  @override
  void initState() {
    super.initState();
    t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    t?.cancel();
    super.dispose();
  }

  Future<List<Object>> load() async {
    final tables = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1 ORDER BY CAST(sort_order AS INTEGER), name");
    final ords = await Db.q('SELECT table_id, SUM(price*quantity) t, SUM(quantity) q, MIN(order_time) first FROM orders GROUP BY table_id');
    final rents = await Db.q("SELECT * FROM rental_tables WHERE status='active'");
    final sent = await Db.q('SELECT table_id, COUNT(*) n FROM kitchen_order_states WHERE sent=1 AND COALESCE(prepared,0)=0 GROUP BY table_id');
    return [tables, ords, rents, sent];
  }

  Future<void> openNew(BuildContext c, List<Map<String, Object?>> free) async {
    if (free.isEmpty) return toast(c, 'كل الطاولات مفتوحة');
    final pick = await pickOne(c, 'اختر طاولة لفتحها', [for (final f in free) '${f['name']}']);
    if (pick == null || !c.mounted) return;
    final tb = free.firstWhere((f) => '${f['name']}' == pick);
    await Navigator.push(c, MaterialPageRoute(builder: (_) => TableDetail(tableId: '${tb['id']}', name: '${tb['name']}', isRental: tb['type'] == 'rental')));
  }

  @override
  Widget build(BuildContext c) => DbGroupsBuilder(const ['orders'], (ctx) => FutureBuilder<List<Object>>(
        future: load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final tables = snap.data![0] as List<Map<String, Object?>>;
          final ords = {for (final o in snap.data![1] as List<Map<String, Object?>>) '${o['table_id']}': o};
          final rents = {for (final r in snap.data![2] as List<Map<String, Object?>>) '${r['table_id']}': r};
          final sent = {for (final s in snap.data![3] as List<Map<String, Object?>>) '${s['table_id']}': int0(s['n'])};
          final open = tables.where((tb) => ords.containsKey('${tb['id']}') || rents.containsKey('${tb['id']}')).toList();
          final free = tables.where((tb) => !open.contains(tb)).toList();
          double all = 0;
          final cards = <Widget>[];
          for (var k = 0; k < open.length; k++) {
            final tb = open[k], id = '${tb['id']}';
            final o = ords[id], r = rents[id];
            var tot = num0(o?['t']).toDouble();
            String timer = '';
            var expired = false;
            if (r != null) {
              final sn = rentalSnap(r);
              tot += sn['amount'] as double;
              timer = sn['timer'] as String;
              expired = sn['expired'] == true;
            }
            all += tot;
            final cust = '${tb['customer_name'] ?? ''}';
            cards.add(FadeSlide(
              index: k,
              child: Material(
                color: Colors.transparent,
                child: Ink(
                  decoration: luxBox(glow: true),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => TableDetail(tableId: id, name: '${tb['name']}', isRental: tb['type'] == 'rental'))),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Icon(tb['type'] == 'rental' ? Icons.sports_esports : Icons.table_restaurant, color: gold, size: 22),
                          const SizedBox(width: 6),
                          Expanded(child: Text('${tb['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
                          if ((sent[id] ?? 0) > 0) const Icon(Icons.restaurant, color: Color(0xFF2E9E3E), size: 16),
                        ]),
                        if (cust.isNotEmpty) Text(cust, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white60, fontSize: 11)),
                        const Spacer(),
                        if (timer.isNotEmpty)
                          Text(expired ? 'انتهى الوقت' : timer, textDirection: TextDirection.ltr, style: TextStyle(color: expired ? Colors.redAccent : gold, fontWeight: FontWeight.bold, fontSize: 16)),
                        Text(o == null ? 'إيجار فقط' : '${int0(o['q'])} صنف', style: const TextStyle(color: Colors.white60, fontSize: 12)),
                        Text(money(tot), style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 18)),
                      ]),
                    ),
                  ),
                ),
              ),
            ));
          }
          return Column(children: [
            Container(
              padding: EdgeInsets.fromLTRB(16, 12 + MediaQuery.of(c).padding.top, 12, 14),
              decoration: const BoxDecoration(
                  gradient: LinearGradient(colors: [Color(0xFF4A3526), Color(0xFF1F140E)]),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
                  border: Border(bottom: BorderSide(color: gold, width: 1.5))),
              child: Row(children: [
                const Icon(Icons.point_of_sale, color: gold, size: 30),
                const SizedBox(width: 10),
                Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('نقاط البيع', style: TextStyle(color: gold, fontSize: 20, fontWeight: FontWeight.bold)),
                  Text('${open.length} طاولة مفتوحة  |  إجمالي ${money(all)}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ])),
                const SyncIcon(),
              ]),
            ),
            Expanded(
              child: Stack(children: [
                open.isEmpty
                    ? Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.table_restaurant, size: 70, color: Color(0x55D4AF37)),
                        const SizedBox(height: 10),
                        const Text('لا توجد طاولات مفتوحة', style: TextStyle(fontSize: 16, color: Colors.white70)),
                        const SizedBox(height: 14),
                        FilledButton.icon(onPressed: () => openNew(ctx, free), icon: const Icon(Icons.add), label: const Text('فتح طاولة')),
                      ]))
                    : GridView.count(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 90),
                        crossAxisCount: 2,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 1.25,
                        children: cards,
                      ),
                Positioned(
                  left: 16,
                  bottom: 16,
                  child: FloatingActionButton.extended(onPressed: () => openNew(ctx, free), icon: const Icon(Icons.add), label: const Text('فتح طاولة')),
                ),
              ]),
            ),
          ]);
        },
      ));
}
