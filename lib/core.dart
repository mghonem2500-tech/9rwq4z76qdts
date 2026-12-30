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

/// A static stand-in for a spinner. A spinner is an endless ticker: on a weak phone it
/// keeps the GPU awake the whole time it is on screen. Same footprint, no motion.
class StaticSpinner extends StatelessWidget {
  final double size;
  final Color color;
  const StaticSpinner({super.key, this.size = 20, this.color = const Color(0x99FFFFFF)});
  @override
  Widget build(BuildContext c) => SizedBox(
      width: size,
      height: size,
      child: Center(child: Icon(Icons.hourglass_top_rounded, size: size * .85, color: color)));
}

/// A determinate bar drawn as plain boxes: no ticker, no transition.
class StaticBar extends StatelessWidget {
  final double value;
  final double height;
  final Color color;
  final Color background;
  const StaticBar(
      {super.key, required this.value, this.height = 5, this.color = const Color(0xFFD4AF37), this.background = const Color(0x1AFFFFFF)});
  @override
  Widget build(BuildContext c) => ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: Container(
          height: height,
          color: background,
          child: FractionallySizedBox(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: value.clamp(0.0, 1.0),
              child: Container(color: color))));
}

class Db {
  static late Database d;
  static final changes = ValueNotifier<int>(0);

  /// Bump when a migration is added. 0/1 = builds up to v20 (user_version was never set).
  static const schemaVersion = 6;

  /// Tables that sync to the server. Each one carries an updated_at stamp (set on every local write)
  /// so a pull can ask only for rows newer than the last cursor.
  static const syncedTables = [
    'items', 'inventory', 'salary_employees', 'sales', 'expenses', 'rental_tables', 'employee_consumption', 'raw_material_transactions',
    'customers', 'categories', 'tables_config', 'suppliers', 'supplier_invoices', 'supplier_payments', 'shifts', 'salaries',
    'daily_consumption', 'orders', 'sales_returns', 'units', 'admin_expenses', 'inventory_logs', 'admin_received_days', 'purchase_returns', 'purchase_orders',
    'users', 'settings'
  ];

  /// Bumped whenever a table the assistant parses changes (items, tables, learned
  /// aliases), so its in-memory cache knows to reload instead of scanning per sentence.
  static int catalogV = 0;

  /// Bumped whenever a row is actually queued for upload, so the sync tick can tell
  /// "a write happened" from "there is nothing to push".
  static int queuedV = 0;

  static bool _isCatalog(String t) => t == 'items' || t == 'tables_config' || t == 'assistant_aliases';

  /// Bumped when stock or sales move, so the assistant's opening warning does not re-run
  /// its queries every time the sheet opens.
  static int stockV = 0;
  static bool _isStock(String t) => t == 'sales' || t == 'inventory' || t == 'daily_consumption' || t == 'items';

  /// UTC ISO-8601 stamp with microseconds: the sync cursor unit.
  static String stamp() => DateTime.now().toUtc().toIso8601String();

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
    // v6: a queue entry that the server refuses must not sit there forever. Every failed
    // attempt is counted, so a stuck row can be dropped after a bounded number of tries.
    try {
      await d.execute('ALTER TABLE sync_queue ADD COLUMN attempts INTEGER DEFAULT 0');
    } catch (_) {}
    await d.execute('CREATE TRIGGER IF NOT EXISTS sync_queue_dedupe BEFORE INSERT ON sync_queue BEGIN DELETE FROM sync_queue WHERE done=0 AND tbl=NEW.tbl AND row_id IS NEW.row_id; END');
    // v4: incremental sync. Every synced row gets a modified stamp; deletes leave a tombstone so they can travel.
    await d.execute('CREATE TABLE IF NOT EXISTS tombstones (tbl TEXT NOT NULL, row_id TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY (tbl, row_id))');
    await d.execute('CREATE TABLE IF NOT EXISTS sync_state (k TEXT PRIMARY KEY, v TEXT)');
    await d.execute('CREATE TABLE IF NOT EXISTS daily_sync_baseline (id INTEGER PRIMARY KEY, server_stamp TEXT)');
    for (final t in syncedTables) {
      try {
        await d.execute('ALTER TABLE "$t" ADD COLUMN updated_at TEXT');
      } catch (_) {}
    }
    final uv = (await d.rawQuery('PRAGMA user_version')).first.values.first as int;
    // Preserve existing values on v4 phones; this backfill only belongs to the original migration.
    if (uv < 4) for (final t in syncedTables) {
      try {
        await d.execute("UPDATE \"$t\" SET updated_at='2026-01-01T00:00:00.000000Z' WHERE updated_at IS NULL OR updated_at=''");
      } catch (_) {}
    }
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
  static Future<void> insert(String table, Map<String, Object?> row, {String idCol = 'id', ConflictAlgorithm? conflictAlgorithm}) async {
    if (_isCatalog(table)) catalogV++;
    if (_isStock(table)) stockV++;
    final id = await d.transaction((tx) => insertIn(tx, table, row, idCol: idCol, conflictAlgorithm: conflictAlgorithm));
    await _act(table, 'insert', id);
    DbChanges.bump(table);
    changes.value++;
  }

  static Future<String> insertIn(DatabaseExecutor tx, String table, Map<String, Object?> row, {String idCol = 'id', ConflictAlgorithm? conflictAlgorithm}) async {
    final data = Map<String, Object?>.from(row);
    if (syncedTables.contains(table)) data['updated_at'] = stamp();
    final inserted = await tx.insert(table, data, conflictAlgorithm: conflictAlgorithm);
    final key = '${data[idCol] ?? inserted}';
    await _queue(tx, table, key, 'upsert');
    return key;
  }

  // A deterministic negative 52-bit key for a new day/material aggregate.
  // Existing server rows keep their legacy IDs. The caller checks for a local
  // collision, and the server write independently checks the logical key.
  static int dailyId(String date, String material) {
    var hash = BigInt.parse('14695981039346656037');
    final mask = (BigInt.one << 52) - BigInt.one;
    final prime = BigInt.parse('1099511628211');
    for (final byte in utf8.encode(jsonEncode([date, material]))) {
      hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
    }
    return -1 - hash.toInt();
  }

  static Future<void> rememberDailyBaseline(DatabaseExecutor tx, int id, Object? timestamp) async {
    await tx.insert('daily_sync_baseline', {'id':id, 'server_stamp':timestamp}, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// A checkout uses the same row+queue transaction as the normal insert path.
  static Future<void> recordDailyIn(DatabaseExecutor tx, String date, String material, num quantity) async {
    final rows = await tx.rawQuery('SELECT rowid, id, updated_at FROM daily_consumption WHERE date=? AND material=? LIMIT 2', [date, material]);
    if (rows.length > 1) throw StateError('Ambiguous daily consumption');
    if (rows.isEmpty) {
      final id = dailyId(date, material);
      if ((await tx.rawQuery('SELECT 1 FROM daily_consumption WHERE id=? LIMIT 1', [id])).isNotEmpty) throw StateError('Daily consumption key collision');
      final day = DateTime.parse(date);
      await rememberDailyBaseline(tx, id, null);
      await insertIn(tx, 'daily_consumption', {'id':id, 'date':date, 'material':material, 'total':quantity, 'month':day.month, 'year':day.year});
      return;
    }
    final row = rows.single;
    final oldId = row['id'];
    final id = oldId is int ? oldId : dailyId(date, material);
    if (oldId == null && (await tx.rawQuery('SELECT 1 FROM daily_consumption WHERE id=? LIMIT 1', [id])).isNotEmpty) {
      throw StateError('Daily consumption key collision');
    }
    await rememberDailyBaseline(tx, id, oldId is int ? row['updated_at'] : null);
    await tx.rawUpdate('UPDATE daily_consumption SET id=?, total=COALESCE(total,0)+?, updated_at=? WHERE rowid=?', [id, quantity, stamp(), row['rowid']]);
    await _queue(tx, 'daily_consumption', '$id', 'upsert');
  }

  static Future<bool> repairDailyRow(int rowid, String date, String material) => d.transaction((tx) async {
    final rows = await tx.rawQuery('SELECT rowid,id FROM daily_consumption WHERE date=? AND material=? LIMIT 2', [date, material]);
    if (rows.length != 1 || rows.single['rowid'] != rowid || rows.single['id'] != null) return false;
    final id = dailyId(date, material);
    if ((await tx.rawQuery('SELECT 1 FROM daily_consumption WHERE id=? LIMIT 1', [id])).isNotEmpty) return false;
    final n = await tx.rawUpdate('UPDATE daily_consumption SET id=? WHERE rowid=? AND id IS NULL', [id, rowid]);
    if (n != 1) return false;
    await rememberDailyBaseline(tx, id, null);
    await _queue(tx, 'daily_consumption', '$id', 'upsert');
    return true;
  });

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

  static Future<void> _queue(DatabaseExecutor tx, String table, String id, String op) async {
    if (!syncedTables.contains(table)) return;
    await tx.insert('sync_queue', {'tbl': table, 'row_id': id, 'op': op, 'created_at': ts(DateTime.now())});
    queuedV++;
  }

  static Future<List<String>> _ids(DatabaseExecutor tx, String table, String where, List<Object?> args, String? rowId) async {
    if (!syncedTables.contains(table)) return [];
    if (rowId != null) return [rowId];
    final r = await tx.rawQuery('SELECT "${pkCol(table)}" k FROM "$table" WHERE $where', args);
    return [for (final x in r) '${x['k']}'];
  }

  static Future<void> update(String table, Map<String, Object?> vals, String where, List<Object?> args, {String? rowId}) async {
    if (_isCatalog(table)) catalogV++;
    if (_isStock(table)) stockV++;
    await d.transaction((tx) => updateIn(tx, table, vals, where, args, rowId: rowId));
    DbChanges.bump(table);
    changes.value++;
  }

  static Future<void> updateIn(DatabaseExecutor tx, String table, Map<String, Object?> vals, String where, List<Object?> args, {String? rowId}) async {
    final data = Map<String, Object?>.from(vals);
    if (syncedTables.contains(table)) data['updated_at'] = stamp();
    final ids = await _ids(tx, table, where, args, rowId);
    final changed = await tx.update(table, data, where: where, whereArgs: args);
    if (changed != 0) {
      for (final id in ids) { await _queue(tx, table, id, 'upsert'); }
    }
  }

  static Future<void> updateStock(String id, num quantity) async {
    await d.transaction((tx) => changeStockIn(tx, id, quantity));
    changes.value++;
  }

  static Future<void> changeStockIn(DatabaseExecutor tx, String id, num quantity) async {
    final n = await tx.rawUpdate('UPDATE inventory SET stock=COALESCE(stock,0)+?, updated_at=? WHERE id=?', [quantity, stamp(), id]);
    if (n != 0) await _queue(tx, 'inventory', id, 'upsert');
  }

  static Future<void> deleteIn(DatabaseExecutor tx, String table, String where, List<Object?> args) async {
    final keys = await _ids(tx, table, where, args, null);
    if (await tx.delete(table, where: where, whereArgs: args) == 0) return;
    for (final id in keys) { await _queue(tx, table, id, 'delete'); }
  }

  static Future<void> delete(String table, String where, List<Object?> args, {String? rowId}) async {
    if (_isCatalog(table)) catalogV++;
    final ids = await d.transaction((tx) async {
      final keys = await _ids(tx, table, where, args, rowId);
      final n = await tx.delete(table, where: where, whereArgs: args);
      if (n == 0) return <String>[];
      for (final id in keys) { await _queue(tx, table, id, 'delete'); }
      return keys;
    });
    for (final id in ids) { await _act(table, 'delete', id); }
    DbChanges.bump(table);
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

/// Runs [fn] behind a small modal spinner so a short wait never looks like a frozen screen.
Future<T> withBusy<T>(BuildContext c, String msg, Future<T> Function() fn) async {
  final nav = Navigator.of(c, rootNavigator: true);
  var open = true;
  showDlg<void>(
    context: c,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const StaticSpinner(size: 22),
          const SizedBox(width: 14),
          Expanded(child: Text(msg)),
        ]),
      ),
    ),
  ).then((_) => open = false);
  try {
    return await fn();
  } finally {
    if (open) {
      try {
        nav.pop();
      } catch (_) {}
    }
  }
}

Future<String?> askText(BuildContext c, String title, {String hint = '', bool num = false, String init = ''}) {
  final t = TextEditingController(text: init);
  return showDlg<String>(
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
  @override
  Widget build(BuildContext c) => IgnorePointer(
        child: Center(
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
      );
}



/// A dialog with no animation at all: it is on screen in the same frame it is asked for.
/// Flutter's own showDialog fades and scales in, and on a weak phone that is a visible wait.
Future<T?> showDlg<T>({required BuildContext context,
        required WidgetBuilder builder, bool barrierDismissible = true, Color barrierColor = Colors.black54}) =>
    showGeneralDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierLabel: 'dialog',
      barrierColor: barrierColor,
      transitionDuration: Duration.zero,
      pageBuilder: (ctx, a1, a2) => builder(ctx),
    );

Future<bool> confirmDlg(BuildContext c, String msg) async =>
    (await showDlg<bool>(
        context: c,
        builder: (d) => AlertDialog(content: Text(msg), actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لا')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('نعم')),
            ]))) ??
    false;

Future<String?> pickOne(BuildContext c, String title, List<String> opts) => showDlg<String>(
    context: c,
    builder: (d) => SimpleDialog(title: Text(title), children: [
          for (final o in opts) SimpleDialogOption(onPressed: () => Navigator.pop(d, o), child: Text(o, style: const TextStyle(fontSize: 16))),
        ]));

/// Rebuilds when the database changes.
/// Table-scoped change signals. One write used to bump a single global notifier, so
/// every mounted screen rebuilt and re-ran its queries - including screens showing
/// nothing that changed. Screens that read a narrow set of tables listen to a group.
class DbChanges {
  static const groups = <String, Set<String>>{
    // anything that changes what a table looks like (order lines, rentals, closes)
    'orders': {'orders', 'tables_config', 'rental_tables', 'kitchen_order_states', 'sales', 'sales_returns'},
    // money screens: expenses, salaries, treasury, shifts
    'money': {'expenses', 'salaries', 'salary_employees', 'admin_expenses', 'admin_received_days', 'employee_consumption', 'shifts'},
    // stock, recipes and purchases
    'stock': {'inventory', 'items', 'inventory_logs', 'daily_consumption', 'raw_material_transactions', 'purchase_orders', 'purchase_returns', 'suppliers', 'supplier_invoices', 'supplier_payments'},
    // names and settings
    'catalog': {'items', 'tables_config', 'customers', 'categories', 'units', 'users', 'settings'},
  };

  static final _notifiers = <String, ValueNotifier<int>>{};

  static ValueNotifier<int> of(String group) =>
      _notifiers.putIfAbsent(group, () => ValueNotifier<int>(0));

  static void bump(String table) {
    for (final e in groups.entries) {
      if (e.value.contains(table)) of(e.key).value++;
    }
  }

  /// For the few paths that change rows inside a transaction and only signal once it
  /// commits, where the table is not one the caller passes down: tell every group.
  static void bumpAll() {
    for (final n in _notifiers.values) {
      n.value++;
    }
  }
}

class DbBuilder extends StatelessWidget {
  final Widget Function(BuildContext) builder;
  const DbBuilder(this.builder, {super.key});
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<int>(valueListenable: Db.changes, builder: (c, _, __) => builder(c));
}

/// Rebuilds only when a table in [groups] changes.
class DbGroupsBuilder extends StatelessWidget {
  final List<String> groups;
  final Widget Function(BuildContext) builder;
  const DbGroupsBuilder(this.groups, this.builder, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([for (final g in groups) DbChanges.of(g)]),
        builder: (c, _) => builder(c),
      );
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
