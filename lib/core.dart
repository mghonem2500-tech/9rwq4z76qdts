import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;

String two(int n) => n.toString().padLeft(2, '0');
String ymd(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';
String ts(DateTime d) => '${ymd(d)} ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
DateTime parseTs(String s) => DateTime.tryParse(s.replaceFirst(' ', 'T')) ?? DateTime.now();

/// Business day starts at 7 AM (same as PHP BusinessDate helper).
String bizDate([DateTime? t]) {
  final x = (t ?? DateTime.now());
  final b = x.hour < 7 ? x.subtract(const Duration(days: 1)) : x;
  return ymd(b);
}

String money(num v) {
  final d = v.toDouble();
  return '${d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toStringAsFixed(2)} ج';
}

int _seq = 0;
String newId([String pre = '']) => '$pre${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}${(_seq++).toRadixString(16)}';

double num0(dynamic v) => v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);
int int0(dynamic v) => v == null ? 0 : (v is num ? v.toInt() : int.tryParse('$v') ?? 0);

class Db {
  static late Database d;
  static final changes = ValueNotifier<int>(0);

  /// Bump when a migration is added. 0/1 = builds up to v20 (user_version was never set).
  static const schemaVersion = 3;

  static Future<void> open() async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, 'cafe.db');
    var seeded = false;
    if (!File(path).existsSync()) {
      final data = await rootBundle.load('assets/cafe.db');
      await Directory(dir).create(recursive: true);
      if (data.lengthInBytes < 4096) {
        // Public build: no seed. Create an EMPTY database from the schema (DDL only); the first-run screen downloads the data.
        final ddl = await rootBundle.loadString('assets/schema.sql');
        await createEmptyFromSchema(path, ddl);
      } else {
        await File(path).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
      seeded = true;
    }
    await openAt(path, freshSeed: seeded);
  }

  static Future<void> createEmptyFromSchema(String path, String ddl) async {
    final tmp = await openDatabase(path);
    try {
      for (final st in ddl.split(RegExp(r';\s*\n'))) {
        final x = st.replaceAll(RegExp(r'^--.*\n', multiLine: true), '').trim();
        if (x.isNotEmpty) await tmp.execute(x);
      }
    } finally {
      await tmp.close();
    }
  }

  /// Put a row in the sync queue (for edits done with raw SQL).
  static Future<void> queueRow(String table, Object? id) async {
    await d.insert('sync_queue', {'tbl': table, 'row_id': '$id', 'op': 'upsert', 'created_at': ts(DateTime.now())});
    changes.value++;
  }

  /// Copies the DB before a migration runs: checkpoints the WAL first so the single file holds everything.
  /// Throws if the copy fails (never migrate without a backup).
  static Future<String?> backupBeforeMigration(String path, {bool freshSeed = false}) async {
    final f = File(path);
    if (freshSeed || !f.existsSync() || f.lengthSync() < 4096) return null;
    final tmp = await openDatabase(path);
    int uv;
    try {
      uv = (await tmp.rawQuery('PRAGMA user_version')).first.values.first as int;
      if (uv >= schemaVersion) return null;
      await tmp.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await tmp.close();
    }
    final dir = Directory(p.join(p.dirname(path), 'backups'))..createSync(recursive: true);
    final name = 'cafe_before_v${schemaVersion}_from_v${uv}_${DateTime.now().millisecondsSinceEpoch}.db';
    final out = p.join(dir.path, name);
    f.copySync(out);
    if (File(out).lengthSync() != f.lengthSync()) throw 'فشل عمل نسخة احتياطية قبل التحديث، التحديث اتوقف عشان بياناتك تفضل سليمة.';
    final all = dir.listSync().whereType<File>().where((x) => p.basename(x.path).startsWith('cafe_before_') && x.path.endsWith('.db')).toList()
      ..sort((a, b) => a.statSync().modified.compareTo(b.statSync().modified));
    while (all.length > 5) {
      all.removeAt(0).deleteSync();
    }
    return out;
  }

  static Future<void> openAt(String path, {bool freshSeed = false}) async {
    await backupBeforeMigration(path, freshSeed: freshSeed);
    d = await openDatabase(path);
    await migrate(d);
  }

  /// Additive, non-destructive migrations only: CREATE IF NOT EXISTS and ADD COLUMN. Never DROP/DELETE/UPDATE existing data.
  static Future<void> migrate(Database d) async {
    await d.execute('CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    await d.execute("CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)");
    await d.execute('CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)');
    for (final ddl in [
      'ALTER TABLE purchase_orders ADD COLUMN items_json TEXT',
      'ALTER TABLE purchase_returns ADD COLUMN items_json TEXT',
    ]) {
      try {
        await d.execute(ddl);
      } catch (_) {}
    }
    // v3: the sync queue grew with duplicates. Keep ONE entry per table+row (latest wins), drop finished ones,
    // and make the database itself refuse duplicates from now on. Only the queue bookkeeping changes, no business row.
    await d.execute('DELETE FROM sync_queue WHERE done=1');
    await d.execute('DELETE FROM sync_queue WHERE done=0 AND id NOT IN (SELECT MAX(id) FROM sync_queue WHERE done=0 GROUP BY tbl, row_id)');
    await d.execute('CREATE INDEX IF NOT EXISTS sync_queue_ix ON sync_queue (tbl, row_id, done)');
    await d.execute('CREATE TRIGGER IF NOT EXISTS sync_queue_dedupe BEFORE INSERT ON sync_queue BEGIN DELETE FROM sync_queue WHERE done=0 AND tbl=NEW.tbl AND row_id IS NEW.row_id; END');
    final uv = (await d.rawQuery('PRAGMA user_version')).first.values.first as int;
    if (uv < schemaVersion) await d.execute('PRAGMA user_version = $schemaVersion');
  }

  static Future<List<Map<String, Object?>>> q(String sql, [List<Object?> a = const []]) => d.rawQuery(sql, a);
  static Future<Map<String, Object?>?> one(String sql, [List<Object?> a = const []]) async {
    final r = await d.rawQuery(sql, a);
    return r.isEmpty ? null : r.first;
  }

  static Future<void> exec(String sql, [List<Object?> a = const []]) async {
    await d.execute(sql, a);
    changes.value++;
  }

  /// Insert + record in sync queue.
  static Future<void> insert(String table, Map<String, Object?> row, {String idCol = 'id'}) async {
    await d.insert(table, row);
    await d.insert('sync_queue', {'tbl': table, 'row_id': '${row[idCol]}', 'op': 'upsert', 'created_at': ts(DateTime.now())});
    await _act(table, 'insert', '${row[idCol]}');
    changes.value++;
  }

  static const _logMap = {
    'sales': ('المبيعات', 'sales'), 'expenses': ('المصروفات', 'expenses'), 'salaries': ('الرواتب', 'salaries'), 'shifts': ('الورديات', 'shifts'),
    'inventory': ('المخزون', 'inventory'), 'items': ('المنتجات', 'products'), 'admin_expenses': ('الخزنة', 'treasury'), 'supplier_invoices': ('الموردين', 'suppliers'),
    'supplier_payments': ('الموردين', 'suppliers'), 'sales_returns': ('المبيعات', 'sales'), 'employee_consumption': ('استهلاك الموظفين', 'employee_consumption'),
    'admin_received_days': ('الخزنة', 'treasury'), 'tables_config': ('الطاولات', 'tables'), 'customers': ('العملاء', 'customers'), 'suppliers': ('الموردين', 'suppliers'),
  };

  static Future<void> _act(String table, String op, String id) async {
    final m = _logMap[table];
    if (m == null) return;
    final now = DateTime.now();
    try {
      await d.insert('activity_logs', {
        'module': m.$2, 'action_key': '$table.$op', 'title': '${m.$1}: ${op == 'delete' ? 'حذف' : 'إضافة/تعديل'}', 'description': '$table #$id',
        'entity_type': table, 'entity_id': id, 'user_id': '${Session.user['id'] ?? ''}', 'username': Session.name, 'business_date': bizDate(now), 'created_at': ts(now),
      });
    } catch (_) {}
  }

  static String pkCol(String t) => t == 'shifts' ? 'shift_id' : (t == 'admin_received_days' ? 'business_date' : 'id');

  /// Primary keys of the rows a WHERE clause touches (so the sync queue always holds real row ids).
  static Future<List<String>> _ids(String table, String where, List<Object?> args, String? rowId) async {
    if (rowId != null) return [rowId];
    try {
      final r = await d.rawQuery('SELECT "${pkCol(table)}" k FROM "$table" WHERE $where', args);
      return [for (final x in r) '${x['k']}'];
    } catch (_) {
      return [args.join(',')];
    }
  }

  static Future<void> update(String table, Map<String, Object?> vals, String where, List<Object?> args, {String? rowId}) async {
    final ids = await _ids(table, where, args, rowId);
    await d.update(table, vals, where: where, whereArgs: args);
    final now = ts(DateTime.now());
    for (final id in ids) {
      await d.insert('sync_queue', {'tbl': table, 'row_id': id, 'op': 'upsert', 'created_at': now});
    }
    changes.value++;
  }

  static Future<void> delete(String table, String where, List<Object?> args, {String? rowId}) async {
    final ids = await _ids(table, where, args, rowId);
    await d.delete(table, where: where, whereArgs: args);
    final now = ts(DateTime.now());
    for (final id in ids) {
      await d.insert('sync_queue', {'tbl': table, 'row_id': id, 'op': 'delete', 'created_at': now});
      await _act(table, 'delete', id);
    }
    changes.value++;
  }

  static Future<String?> kv(String k) async => (await one('SELECT v FROM app_kv WHERE k=?', [k]))?['v'] as String?;
  static Future<void> setKv(String k, String v) => d.insert('app_kv', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);
}

class Session {
  static Map<String, Object?> user = {};
  static String get name => '${user['display_name'] ?? user['username'] ?? ''}';
  static String get role => '${user['role'] ?? ''}';
  static bool get isManager => role == 'admin' || role == 'manager';
  static Map<String, Object?>? shift;

  static Future<Map<String, Object?>?> loadShift() async {
    shift = await Db.one("SELECT * FROM shifts WHERE status='open' ORDER BY start_time DESC LIMIT 1");
    return shift;
  }

  static String get shiftId => '${shift?['shift_id'] ?? ''}';
}

Future<String?> askText(BuildContext c, String title, {String hint = '', bool num = false, String init = ''}) {
  final t = TextEditingController(text: init);
  return showDialog<String>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
          controller: t,
          autofocus: true,
          keyboardType: num ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(labelText: hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(d, t.text.trim()), child: const Text('حفظ')),
      ],
    ),
  );
}

OverlayEntry? _luxEntry;
Timer? _luxTimer;

/// Luxurious mid-screen message (success / error / info). Replaces the old snackbar.
void toast(BuildContext c, String m, {bool ok = true}) {
  try {
    final ov = Overlay.of(c, rootOverlay: true);
    _luxTimer?.cancel();
    try {
      _luxEntry?.remove();
    } catch (_) {}
    late OverlayEntry e;
    e = OverlayEntry(builder: (_) => _LuxToast(msg: m, ok: ok));
    _luxEntry = e;
    ov.insert(e);
    _luxTimer = Timer(const Duration(milliseconds: 2300), () {
      try {
        e.remove();
      } catch (_) {}
      if (identical(_luxEntry, e)) _luxEntry = null;
    });
  } catch (_) {
    try {
      ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));
    } catch (_) {}
  }
}

class _LuxToast extends StatefulWidget {
  final String msg;
  final bool ok;
  const _LuxToast({required this.msg, this.ok = true});
  @override
  State<_LuxToast> createState() => _LuxToastState();
}

class _LuxToastState extends State<_LuxToast> {
  double v = 0;
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 20), () {
      if (mounted) setState(() => v = 1);
    });
  }

  @override
  Widget build(BuildContext c) => IgnorePointer(
        child: Center(
          child: AnimatedOpacity(
            opacity: v,
            duration: const Duration(milliseconds: 220),
            child: AnimatedScale(
              scale: 0.9 + 0.1 * v,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutBack,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 330),
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF4A3526), Color(0xFF241912)]),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: widget.ok ? const Color(0xFFD4AF37) : const Color(0xFFE05A4F), width: 1.4),
                    boxShadow: [BoxShadow(color: (widget.ok ? const Color(0xFFD4AF37) : const Color(0xFFE05A4F)).withOpacity(.28), blurRadius: 26, spreadRadius: 1)],
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(color: (widget.ok ? const Color(0xFFD4AF37) : const Color(0xFFE05A4F)).withOpacity(.16), shape: BoxShape.circle),
                      child: Icon(widget.ok ? Icons.check_rounded : Icons.error_outline_rounded, color: widget.ok ? const Color(0xFFD4AF37) : const Color(0xFFE05A4F), size: 22),
                    ),
                    const SizedBox(width: 12),
                    Flexible(child: Text(widget.msg, style: const TextStyle(color: Colors.white, fontSize: 14.5, height: 1.35, fontWeight: FontWeight.w600))),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}


Future<bool> confirmDlg(BuildContext c, String msg) async =>
    (await showDialog<bool>(
        context: c,
        builder: (d) => AlertDialog(content: Text(msg), actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لا')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('نعم')),
            ]))) ??
    false;

Future<String?> pickOne(BuildContext c, String title, List<String> opts) => showDialog<String>(
    context: c,
    builder: (d) => SimpleDialog(title: Text(title), children: [
          for (final o in opts) SimpleDialogOption(onPressed: () => Navigator.pop(d, o), child: Text(o, style: const TextStyle(fontSize: 16))),
        ]));

/// Rebuilds when the database changes.
class DbBuilder extends StatelessWidget {
  final Widget Function(BuildContext) builder;
  const DbBuilder(this.builder, {super.key});
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<int>(valueListenable: Db.changes, builder: (c, _, __) => builder(c));
}

Widget statCard(String t, String v, {Color? color}) => Expanded(
      child: Card(
        color: color,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Text(t, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            Text(v, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ]),
        ),
      ),
    );

List<dynamic> parseJsonList(String? s) {
  if (s == null || s.isEmpty) return [];
  try {
    final j = jsonDecode(s);
    return j is List ? j : [];
  } catch (_) {
    return [];
  }
}

/// Same numbers as PHP Shift::getPosStats / getBusinessDayOpeningCash (business day based).
class Biz {
  static Future<double> openingCash(String bd) async {
    final a = await Db.one('SELECT start_cash FROM shifts WHERE business_date=? AND start_cash>0 ORDER BY start_time ASC LIMIT 1', [bd]);
    if (a != null) return num0(a['start_cash']);
    final b = await Db.one('SELECT start_cash FROM shifts WHERE business_date=? ORDER BY start_time ASC LIMIT 1', [bd]);
    return num0(b?['start_cash']);
  }

  static Future<Map<String, double>> stats(String bd) async {
    Future<double> sum(String sql) async => num0((await Db.one(sql, [bd]))?['t']);
    const nc = "(is_carried_forward=0 OR is_carried_forward IS NULL)";
    final total = await sum("SELECT COALESCE(SUM(price*quantity),0) t FROM sales WHERE business_date=? AND $nc");
    final card = await sum("SELECT COALESCE(SUM(price*quantity),0) t FROM sales WHERE business_date=? AND LOWER(TRIM(payment_method))='card' AND $nc");
    final tr = await sum("SELECT COALESCE(SUM(price*quantity),0) t FROM sales WHERE business_date=? AND LOWER(TRIM(payment_method))='transfer' AND $nc");
    final exp = await sum('SELECT COALESCE(SUM(amount),0) t FROM expenses WHERE business_date=?');
    final sal = await sum('SELECT COALESCE(SUM(paid_amount),0) t FROM salaries WHERE business_date=?');
    final start = await openingCash(bd);
    final cash = total - card - tr;
    final n = (await Db.one('SELECT COUNT(*) n FROM sales WHERE business_date=?', [bd]))?['n'];
    return {
      'total_sales': total, 'card': card, 'transfer': tr, 'cash': cash, 'expenses': exp, 'salaries': sal,
      'start_cash': start, 'net': start + total - exp - sal, 'expected': start + cash - exp - sal, 'count': int0(n).toDouble(),
    };
  }
}
