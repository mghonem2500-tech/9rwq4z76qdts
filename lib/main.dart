import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:bcrypt/bcrypt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core.dart';
import 'tables.dart';
import 'pages.dart';
import 'extras.dart';
import 'pages2.dart';
import 'pages3.dart';
import 'home.dart';
import 'assistant.dart';
import 'assistant_ai.dart';
import 'updater.dart';
import 'native.dart';
import 'firstrun.dart';
import 'update_prompt.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The real installed build number comes from Android itself; the constant is only a fallback.
  currentBuild = await Native.versionCode() ?? kBuildNumber;
  ErrorWidget.builder = (d) => Container(
      color: const Color(0xFF3B0A0A),
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
          child: Text('خطأ: ${d.exceptionAsString()}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: Colors.white, fontSize: 11))));
  try {
    await Db.open();
  } catch (e, st) {
    runApp(MaterialApp(
        home: Scaffold(
            body: SafeArea(
                child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: SelectableText('فشل فتح قاعدة البيانات:\n$e\n$st',
                        textDirection: TextDirection.ltr))))));
    return;
  }
  await Sync.ensureDefaults();
  // The AI key must never travel to the server: older builds kept it in the synced
  // settings table. Move it to local storage and drop the synced rows.
  try {
    await AiConfig.moveOffSync();
  } catch (_) {}
  await Sync.loadAuth();
  await Sync.loadUploadNote();
  Widget home = const LoginPage();
  try {
    final nu = int0((await Db.one('SELECT COUNT(*) n FROM users'))?['n']);
    if (nu == 0 ||
        (await Db.kv('initial_download_in_progress') ?? '').isNotEmpty)
      home = const FirstRunPage();
  } catch (_) {}
  try {
    final sid = await Db.kv('session_user');
    if (home is! FirstRunPage && sid != null && sid.isNotEmpty) {
      final u = await Db.one(
          "SELECT * FROM users WHERE id=? AND COALESCE(status,'active')='active'",
          [sid]);
      if (u != null) {
        Session.user = u;
        await Session.loadShift();
        home = const Shell();
      }
    }
  } catch (_) {}
  if (home is! FirstRunPage) Sync.start();
  await Prefs.load();
  runApp(CafeApp(home: home));
  // Offline mode never checks for an update: it stays off until the mode is switched back.
  if (!Prefs.offline.value) Updater.silentCheck().then((_) => showUpdatePromptIfAvailable());
}

bool can(String key) {
  if (Session.role == 'admin') return true;
  try {
    final p = jsonDecode('${Session.user['permissions'] ?? '{}'}') as Map;
    return p['all'] == true || p[key] == true;
  } catch (_) {
    return false;
  }
}

// ---------------- Sync (Supabase REST, offline queue) ----------------
class _SyncReadError implements Exception {
  final String table;
  final Map<String, dynamic> response;
  const _SyncReadError(this.table, this.response);
  @override
  String toString() => "GET $table: ${response['code']} ${response['body']}";
}

class PullProgress {
  final String table;
  final int loaded;
  final int? expected;
  const PullProgress(this.table, this.loaded, this.expected);
  int? get remaining => expected == null ? null : (expected! - loaded).clamp(0, expected!);
}

const syncTableLabels = <String, String>{
  'items': 'المنتجات', 'inventory': 'المخزون', 'salary_employees': 'الموظفين',
  'sales': 'المبيعات', 'expenses': 'المصروفات', 'rental_tables': 'الطاولات المؤجرة',
  'employee_consumption': 'استهلاك الموظفين', 'raw_material_transactions': 'حركات المخزون',
  'customers': 'العملاء', 'categories': 'الأقسام', 'tables_config': 'إعدادات الطاولات',
  'suppliers': 'الموردين', 'supplier_invoices': 'فواتير الموردين', 'supplier_payments': 'مدفوعات الموردين',
  'shifts': 'الورديات', 'salaries': 'المرتبات', 'daily_consumption': 'الاستهلاك اليومي',
  'orders': 'الطلبات', 'sales_returns': 'مرتجعات المبيعات', 'units': 'الوحدات',
  'admin_expenses': 'مصروفات الإدارة', 'inventory_logs': 'سجل المخزون',
  'admin_received_days': 'استلام الخزنة', 'purchase_returns': 'مرتجعات المشتريات',
  'purchase_orders': 'أوامر الشراء', 'users': 'المستخدمين', 'settings': 'الإعدادات',
  'tombstones': 'مراجعة الحذف',
};
String syncTableLabel(String table) => syncTableLabels[table] ?? table;

class Sync {
  static final status = ValueNotifier<String>(
      'syncing'); // starts as "connecting"; offline, online, syncing, error, nosetup
  static final pending = ValueNotifier<int>(0);
  static final pullProgress = ValueNotifier<PullProgress?>(null);
  static String lastError = '';
  static Timer? _t;
  static bool _busy = false;
  static bool _pulling = false;
  static bool fg = true;

  /// Keeps the app alive in the background while there is data to upload (notification "جاري المزامنة").
  /// A service can only be started while the app is visible. If it cannot start, sync just works as before.
  static Future<void> _service() async {
    try {
      final need = pending.value > 0 &&
          status.value != 'error' &&
          status.value != 'nosetup';
      if (!need) {
        await Native.stopSync();
        return;
      }
      if (Native.serviceOn || !fg) return;
      if (pending.value > 300 &&
          !await Native.notifGranted() &&
          (await Db.kv('notif_asked')) != '1') {
        await Db.setKv('notif_asked', '1');
        final c = navKey.currentContext;
        if (c != null && c.mounted) {
          await showDialog<void>(animationStyle: AnimationStyle.noAnimation, 
              context: c,
              builder: (_) => Directionality(
                  textDirection: TextDirection.rtl,
                  child: AlertDialog(
                    title: const Text('السماح بالإشعارات'),
                    content: const Text(
                        'عشان الرفع الكبير يكمل وانت في تطبيق تاني، الكاشير بيظهر إشعار صغير «جاري المزامنة» وبيختفي أول ما يخلص. اضغط «تمام» وبعدين «سماح».'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.of(c).pop(),
                          child: const Text('تمام'))
                    ],
                  )));
          await Native.askNotif();
        }
      }
      await Native.startSync('جاري مزامنة ${pending.value} عملية');
    } catch (_) {}
  }

  static const pkOf = {
    'shifts': 'shift_id',
    'admin_received_days': 'business_date'
  };
  static const syncTables = Db.syncedTables;

  // Older schemas get a per-table full read, never disabling cursors for other tables.
  // These two legacy server columns are text, not timestamptz. Their
  // 30 rows use a full, primary-key-ordered read to avoid timestamp coercion.
  static final _unstamped = <String>{'categories', 'settings'};
  static const _pageSize = 500;
  // PostgreSQL now() is the transaction start. Re-read a small boundary window
  // so short in-flight transactions and equal timestamps cannot hide changes.
  static const _overlap = Duration(minutes: 2);

  /// Set when two open shifts exist after a pull: shown on the home screen, never silently ignored.
  static final conflict = ValueNotifier<String>('');

  /// Added after the first server setup: if the server table is missing these are skipped instead of failing the whole sync.
  static const optionalTables = {'users', 'settings'};

  static Timer? _debounce;
  static bool _again = false;
  static int _tick = 0;
  static bool _started = false;

  /// Push soon after a write: a burst of writes (every 1.5 s) makes ONE push.
  static void kick() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 1500), () => run());
  }

  static void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(_Life());
    // Only a write that queued a row schedules a push. Plenty of writes (session keys,
    // activity log, the assistant's stats) queue nothing, and pushing for those was a
    // full sync cycle for no reason.
    var lastQueued = Db.queuedV;
    Db.changes.addListener(() {
      if (_pulling) return;
      if (Db.queuedV == lastQueued) return;
      lastQueued = Db.queuedV;
      kick();
    });
    // Safety net / reconnect: every 10 s. Pending work and not stuck -> push (this is what resumes after the internet returns,
    // offline runs cost one quick DNS check). A stuck table or an idle queue is only touched every 60 s.
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 10), (_) {
      _tick++;
      final stuck = status.value == 'error';
      if ((pending.value > 0 && !stuck) || status.value == 'offline') {
        run();
      } else if (_tick % 6 == 0) {
        run();
      }
    });
    run();
  }

  /// Why the last connection check failed (shown to the user).
  static String netReason = '';

  /// Real check: one request to the Supabase address (any HTTP answer, even 401, means we are connected).
  /// Not DNS-only: private DNS, VPN or filtered DNS can block a lookup while the server is reachable.
  /// Retries for a few seconds because right after opening or resuming Android may need a moment to bring the network up.
  static Future<bool> hasNet() async {
    final conf = await cfg();
    final base = conf?.$1 ?? 'https://vtzwhrijmtbjapfcezny.supabase.co';
    for (var i = 0; i < 3; i++) {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final r = await c.openUrl('GET', Uri.parse('$base/rest/v1/'));
        if (conf != null) r.headers.set('apikey', conf.$2);
        final res = await r.close().timeout(const Duration(seconds: 5));
        await res.drain<void>();
        netReason = '';
        return true;
      } on SocketException catch (e) {
        final s =
            e.message.toLowerCase() + '${e.osError?.message}'.toLowerCase();
        netReason = s.contains('lookup') || s.contains('resolve')
            ? 'مفيش وصول للسيرفر (مشكلة DNS أو شبكة)'
            : 'مفيش اتصال بالإنترنت';
      } on HandshakeException {
        netReason =
            'الاتصال الآمن بالسيرفر فشل (تاريخ التليفون أو شبكة بتعترض)';
      } on TimeoutException {
        netReason = 'الشبكة بطيئة أوي والسيرفر مردش';
      } catch (_) {
        netReason = 'مفيش اتصال بالسيرفر';
      } finally {
        c.close(force: true);
      }
      if (i < 2) await Future.delayed(const Duration(milliseconds: 1500));
    }
    return false;
  }

  static Future<(String, String)?> cfg() async {
    final u = await Db.kv('supabase_url');
    final k = await Db.kv('supabase_key');
    if (u == null || k == null || u.isEmpty || k.isEmpty) return null;
    return (u.replaceAll(RegExp(r'/+$'), ''), k);
  }

  static Future<void> refreshPending() async {
    final skip = _missingTables.map((e) => "'$e'").join(',');
    final n = await Db.one(
        'SELECT COUNT(*) n FROM sync_queue WHERE done=0${skip.isEmpty ? '' : ' AND tbl NOT IN ($skip)'}');
    pending.value = int0(n?['n']);
  }

  static Future<Map<String, dynamic>> _req(
      String method, String url, String key,
      [Object? body, Map<String, String>? extra]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final r = await c.openUrl(method, Uri.parse(url));
      r.headers.set('apikey', key);
      // RLS is scoped to auth.uid(): the anon key alone is not allowed to read or write.
      final tok = _token;
      if (tok != null && tok.isNotEmpty) {
        r.headers.set('Authorization', 'Bearer $tok');
      } else if (key.startsWith('eyJ')) {
        r.headers.set('Authorization', 'Bearer $key');
      }
      r.headers.set('Content-Type', 'application/json');
      extra?.forEach(r.headers.set);
      if (body != null) r.add(utf8.encode(jsonEncode(body)));
      final res = await r.close().timeout(const Duration(seconds: 60));
      final txt = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      return {
        'code': res.statusCode,
        'body': txt,
        'date': res.headers.value('date')
      };
    } finally {
      c.close();
    }
  }

  /// Live connection test: returns a human readable result (also used by the settings page).
  static Future<String> test({bool checkNetwork = true}) async {
    final conf = await cfg();
    if (conf == null) return 'مفيش رابط أو مفتاح Supabase';
    if (checkNetwork && !await hasNet())
      return netReason.isEmpty ? 'مفيش إنترنت' : netReason;
    try {
      final r = await _req(
          'GET', '${conf.$1}/rest/v1/items?select=*&limit=1', conf.$2);
      final code = r['code'] as int;
      if (code < 300) return 'OK: متصل بـ Supabase والجداول موجودة';
      final body = '${r['body']}';
      if (body.contains('PGRST205') || code == 404)
        return 'متصل بـ Supabase بس الجداول لسه مش متظبطة على السيرفر. متعملش حاجة، بلّغني وأنا أظبطها';
      if (code == 401 || code == 403)
        return 'المفتاح مرفوض ($code) أو الصلاحيات (RLS) مقفولة: $body';
      return 'خطأ $code: $body';
    } catch (e) {
      return 'فشل الاتصال: $e';
    }
  }

  static final _missingTables = <String>{};
  static bool _tableMissing(Map<String, dynamic> r) =>
      (r['code'] as int) == 404 || '${r['body']}'.contains('PGRST205');
  static DateTime? _lastPull;
  static DateTime _bump = DateTime(2000);
  static Future<void> run({bool force = false}) async {
    if (_busy) {
      _again = true; // a write landed during a push: go once more right after
      return;
    }
    _busy = true;
    _again = false;
    try {
      await refreshPending();
      _service();
      final conf = await cfg();
      if (conf == null) {
        status.value = 'nosetup';
        return;
      }
      if (!await hasNet()) {
        status.value = 'offline';
        return;
      }
      // Nothing queued, nothing pending, already online: this tick is only the idle
      // reconnect check. Skip the upload/pull/repair cycle and its queries.
      if (!force && pending.value == 0 && status.value == 'online' && !_again) {
        lastSync = DateTime.now();
        return;
      }
      // Check the server is really reachable and the tables exist (never show "online" blindly).
      final t0 = await test(checkNetwork: false);
      if (!t0.startsWith('OK')) {
        lastError = t0;
        status.value = 'error';
        return;
      }
      // First connect: upload the existing local data once, by itself (only if the server has no business data yet,
      // so a second phone can never push old rows over newer server rows).
      await _autoInitialUpload();
      failedTables.clear();
      try {
        await _repairNullDaily(conf);
      } catch (err) {
        failedTables['daily_consumption'] = _why(err);
        lastError = 'daily_consumption: $err';
      }
      // Order he set on 2026-12-04: pull first, then push. A pull never overwrites a row that is still queued locally.
      // Offline mode is one device: the server is a backup target, so the app uploads
      // but never pulls. A pull is only for restoring after a reinstall or an import.
      if (!Prefs.offline.value &&
          (force ||
              _lastPull == null ||
              DateTime.now().difference(_lastPull!).inMinutes >= 3)) {
        _pulling = true;
        try {
          await _pull(conf);
        } finally {
          _pulling = false;
        }
        if (failedTables.isEmpty) _lastPull = DateTime.now();
      }
      await refreshPending();
      var madeProgress = false;
      for (var i = 0; i < 400 && pending.value > 0; i++) {
        status.value = 'syncing';
        final p = await _push(conf);
        await refreshPending();
        if (!p) break;
        madeProgress = true;
      }
      await Db.d.rawDelete('DELETE FROM sync_queue WHERE done=1');
      await refreshPending();
      final heldDaily = int0((await Db.one('SELECT COUNT(*) n FROM daily_consumption WHERE id IS NULL'))?['n']);
      if (heldDaily > 0) {
        failedTables.putIfAbsent('daily_consumption', () => 'فيه $heldDaily صف محتاجين مراجعة');
      }
      lastSync = DateTime.now();
      final transient = {'الاتصال ضعيف', 'السيرفر مشغول'};
      if (failedTables.isNotEmpty &&
          failedTables.values.every(transient.contains)) {
        // Network hiccup (e.g. Android paused the app): not a real error, not "no internet". Retry on the next tick.
        failedTables.clear();
        status.value = 'syncing';
      } else if (failedTables.isNotEmpty) {
        status.value = 'error';
      } else {
        lastError = '';
        status.value = pending.value > 0 ? 'syncing' : 'online';
        // Only come back quickly when something moved; never hammer the server on a stuck queue.
        if (pending.value > 0 && madeProgress)
          Future.delayed(const Duration(seconds: 1), run);
      }
    } catch (e) {
      lastError = '$e';
      final s = '$e';
      final net = e is SocketException ||
          e is TimeoutException ||
          e is HandshakeException ||
          e is HttpException ||
          s.contains('Connection') ||
          s.contains('Socket');
      status.value = net ? 'syncing' : 'error';
    } finally {
      _busy = false;
      _service();
      if (_again && status.value != 'error') kick();
    }
  }

  static DateTime? lastSync;

  // ---------------- Sync connection (key only, no sign-in) ----------------
  // No account and no sign-in: the app talks to the server with the key only.
  static const String? _token = null;

  /// Drops any old test sign-in kept by earlier builds, so requests use the key only.
  static Future<void> loadAuth() async {
    for (final k in [
      'sb_access_token',
      'sb_refresh_token',
      'sb_expiry',
      'sb_user_email'
    ]) {
      await Db.setKv(k, '');
    }
  }

  static Future<bool> _ensureToken() async => true;

  /// Tables that failed in the current run (table -> short reason). A failed table never blocks the others.
  static final failedTables = <String, String>{};

  /// A refusal the server will never change its mind about (permissions, a missing
  /// table, a missing column, a type mismatch). Retrying these forever is what left
  /// «بيانات مستنية الرفع» stuck on the phone.
  static bool _permanent(Object err) {
    final s = '$err';
    return s.contains('42501') ||
        s.contains(' 401') ||
        s.contains(' 403') ||
        s.contains('PGRST205') ||
        s.contains('PGRST204') ||
        s.contains(' 404') ||
        s.contains('42703') ||
        s.contains('22P02') ||
        s.contains('23502');
  }

  /// How many times a transient failure may be retried before its rows are dropped.
  static const _maxAttempts = 5;

  /// Drops the queued rows of one table and leaves one clear line in the activity log,
  /// so a stuck table can never wedge the queue (or the pending counter) for good.
  static Future<void> _dropQueued(String table, String reason) async {
    try {
      final n = int0((await Db.one('SELECT COUNT(*) n FROM sync_queue WHERE done=0 AND tbl=?', [table]))?['n']);
      if (n == 0) return;
      await Db.d.rawUpdate('UPDATE sync_queue SET done=1 WHERE done=0 AND tbl=?', [table]);
      try {
        await Db.d.insert('activity_logs', {
          'module': 'sync',
          'action_key': 'sync.dropped',
          'title': 'مزامنة: وقفت محاولة رفع $n صف',
          'description': '$table — $reason',
          'entity_type': table,
          'entity_id': '',
          'user_id': '',
          'username': 'sync',
          'business_date': bizDate(),
          'created_at': ts(DateTime.now()),
        });
      } catch (_) {}
      dropped.value = '$table: $reason';
    } catch (_) {}
  }

  /// The last table whose queued rows were dropped, so the sync screen can say so once.
  static final dropped = ValueNotifier<String>('');

  static String _why(Object err) {
    final s = '$err';
    if (s.contains('consumption') || s.contains('Consumption')) return 'استهلاك محتاج مراجعة عشان البيانات متتكررش';
    if (s.contains('22P02') || s.contains('invalid input syntax'))
      return 'نوع عمود مش متوافق على السيرفر';
    if (s.contains('42501') || s.contains(' 401') || s.contains(' 403'))
      return 'صلاحيات السيرفر مش مفتوحة';
    if (s.contains('23502') || s.contains('PGRST204') || s.contains('42703'))
      return 'عمود ناقص على السيرفر';
    if (s.contains('PGRST205') || s.contains(' 404'))
      return 'الجدول مش موجود على السيرفر';
    if (RegExp(r' 5\d\d').hasMatch(s)) return 'السيرفر مشغول';
    if (s.contains('Socket') || s.contains('Timeout')) return 'الاتصال ضعيف';
    return 'خطأ غير متوقع';
  }

  static Future<List> _dailyMatch((String, String) conf, Object date, Object material) async {
    final r = await _req('GET', _rest(conf, 'daily_consumption', {
      'select':'id,date,material,total,updated_at', 'date':'eq.$date', 'material':'eq.$material', 'limit':'2',
    }), conf.$2);
    if ((r['code'] as int) >= 300) throw _SyncReadError('daily_consumption', r);
    return jsonDecode(r['body'] as String) as List;
  }

  static Future<void> _repairNullDaily((String, String) conf) async {
    final rows = await Db.q('SELECT rowid,date,material FROM daily_consumption WHERE id IS NULL');
    var held = 0;
    for (final row in rows) {
      final date = row['date'];
      final material = row['material'];
      if (date is! String || DateTime.tryParse(date) == null || material is! String || material.trim().isEmpty ||
          (await _dailyMatch(conf, date, material)).isNotEmpty || !await Db.repairDailyRow(row['rowid'] as int, date, material)) {
        held++;
      }
    }
    if (held != 0) {
      // Do not block other already-repaired rows from uploading in this run.
      lastError = '$held local consumption rows need reconciliation';
    }
  }

  static Future<Object?> _pushDaily((String, String) conf, Map<String, Object?> row) async {
    final id = row['id']!;
    final matches = await _dailyMatch(conf, row['date']!, row['material']!);
    final base = await Db.one('SELECT server_stamp FROM daily_sync_baseline WHERE id=?', [id]);
    final baseline = base?['server_stamp'];
    final old = matches.length == 1 ? matches.single as Map : null;
    final currentStamp = _stamp(old?['updated_at']);
    // Identical rows are safe to acknowledge, including a retry after a lost response.
    if (old != null && '$id' == '${old['id']}' && row['total'] == old['total']) return old['updated_at'];
    final r = matches.isEmpty && baseline == null
        ? await _req('POST', _rest(conf, 'daily_consumption', {'select':'id,updated_at'}), conf.$2, [row], {'Prefer':'return=representation'})
        : old != null && '$id' == '${old['id']}' && _stamp(baseline) != null && _stamp(baseline) == currentStamp
            ? await _req('PATCH', _rest(conf, 'daily_consumption', {'select':'id,updated_at','id':'eq.$id','updated_at':'eq.${old['updated_at']}'}), conf.$2, row, {'Prefer':'return=representation'})
            : throw StateError('Daily consumption changed on another phone; local work is held for review');
    if ((r['code'] as int) >= 300) {
      throw StateError('Consumption write not accepted: ${r['code']} ${r['body']}');
    }
    final saved = jsonDecode(r['body'] as String) as List;
    if (saved.isEmpty) {
      throw StateError('Consumption write not accepted: ${r['code']} ${r['body']}');
    }
    return (saved.single as Map)['updated_at'];
  }

  /// Pushes each table on its own. Returns true if at least one table made progress.
  static Future<bool> _push((String, String) conf) async {
    var progress = false;
    final tabs = [
      for (final r
          in await Db.q('SELECT DISTINCT tbl FROM sync_queue WHERE done=0'))
        '${r['tbl']}'
    ];
    for (final tb in tabs) {
      if (failedTables.containsKey(tb)) continue;
      final rows = await Db.q(
          'SELECT * FROM sync_queue WHERE done=0 AND tbl=? ORDER BY id LIMIT 400',
          [tb]);
      final byTable = <String, List<Map<String, Object?>>>{tb: rows};
      for (final e in byTable.entries) {
        final t = e.key;
        try {
          if (!syncTables.contains(t)) {
            await Db.d
                .rawUpdate('UPDATE sync_queue SET done=1 WHERE tbl=?', [t]);
            continue;
          }
          if (optionalTables.contains(t) && _missingTables.contains(t)) {
            continue; // server table not created yet: keep rows queued
          }
          final pk = pkOf[t] ?? 'id';
          final ups = <String>{}, dels = <String>[];
          for (final q in e.value) {
            if (q['op'] == 'delete') {
              dels.add('${q['row_id']}');
            } else {
              ups.add('${q['row_id']}');
            }
          }
          for (final id in dels) {
            // Publish a tombstone only after the delete succeeds.
            final r = await _req(
                'DELETE',
                '${conf.$1}/rest/v1/$t?$pk=eq.${Uri.encodeComponent(id)}',
                conf.$2);
            if ((r['code'] as int) >= 300)
              throw 'DELETE $t: ${r['code']} ${r['body']}';
            // A failed tombstone write leaves this delete queued. Deleting a row
            // already gone is safe on retry. Use server time, never the phone clock.
            final at =
                HttpDate.parse(r['date'] as String).toUtc().toIso8601String();
            final tomb = await _req(
                'POST',
                '${conf.$1}/rest/v1/tombstones?on_conflict=tbl,row_id',
                conf.$2, [
              {'tbl': t, 'row_id': id, 'at': at}
            ], {
              'Prefer': 'resolution=merge-duplicates,return=minimal'
            });
            if ((tomb['code'] as int) >= 300)
              throw 'POST tombstones: ${tomb['code']} ${tomb['body']}';
          }
          final data = <Map<String, Object?>>[];
          for (final id in ups) {
            final row = await Db.one('SELECT * FROM "$t" WHERE "$pk"=?', [id]);
            if (row == null) {
              if (t == 'daily_consumption') throw StateError('Missing local consumption ID');
              continue;
            }
            final copy = Map<String, Object?>.of(row)..remove('kitchen_sent');
            copy.remove('updated_at'); // the server trigger owns this timestamp
            data.add(copy);
          }
          final confirmed = <String,Object?>{};
          if (t == 'daily_consumption') {
            for (final row in data) {
              confirmed['${row['id']}'] = await _pushDaily(conf, row);
            }
          } else for (var i = 0; i < data.length; i += 200) {
            final chunk =
                data.sublist(i, i + 200 > data.length ? data.length : i + 200);
            final r = await _req(
                'POST',
                '${conf.$1}/rest/v1/$t?on_conflict=$pk',
                conf.$2,
                chunk,
                {'Prefer': 'resolution=merge-duplicates,return=minimal'});
            if (optionalTables.contains(t) && _tableMissing(r)) {
              _missingTables.add(t);
              throw 'POST $t: ${r['code']} ${r['body']}'; // keep the queue intact
            }
            if ((r['code'] as int) >= 300)
              throw 'POST $t: ${r['code']} ${r['body']}';
          }
          await Db.d.transaction((tx) async {
            for (final q in e.value) {
              final n = await tx.rawUpdate('UPDATE sync_queue SET done=1 WHERE id=?', [q['id']]);
              if (t == 'daily_consumption' && q['op'] == 'upsert') {
                final id = '${q['row_id']}';
                final stamp = confirmed[id];
                if (n == 1) {
                  await tx.delete('daily_sync_baseline', where:'id=?', whereArgs:[id]);
                  if (stamp != null) await tx.update('daily_consumption', {'updated_at':stamp}, where:'id=?',whereArgs:[id]);
                } else if (stamp != null) {
                  await tx.update('daily_sync_baseline', {'server_stamp':stamp}, where:'id=?',whereArgs:[id]);
                }
              }
            }
          });
          progress = true;
        } catch (err) {
          failedTables[t] = _why(err);
          lastError = '$t: $err';
          // A queue entry must never be forever: a refusal the server will repeat is
          // dropped at once, anything else gets a bounded number of tries.
          if (_permanent(err)) {
            await _dropQueued(t, 'السيرفر رفض العملية (${_why(err)})');
          } else {
            await Db.d.rawUpdate('UPDATE sync_queue SET attempts=COALESCE(attempts,0)+1 WHERE done=0 AND tbl=?', [t]);
            final over = int0((await Db.one(
                'SELECT COUNT(*) n FROM sync_queue WHERE done=0 AND tbl=? AND COALESCE(attempts,0)>=?', [t, _maxAttempts]))?['n']);
            if (over > 0) await _dropQueued(t, 'فشلت $_maxAttempts مرات (${_why(err)})');
          }
        }
      }
    }
    return progress;
  }

  static final _timestamp = RegExp(
      r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$');
  static DateTime? _stamp(Object? value) {
    if (value is! String || !_timestamp.hasMatch(value)) return null;
    final time = DateTime.tryParse(value)?.toUtc();
    if (time == null || time.year < 1970) return null;
    return time;
  }

  // Version + project namespace discard unsafe cursors from older builds and
  // prevent switching projects from hiding rows on the new server.
  static String _cursorKey((String, String) conf, String t) =>
      'sync_v101:${conf.$1}:$t';
  static Future<(DateTime?, DateTime?)> _cursor((String, String) conf, String t) async {
    try {
      final encoded = await Db.kv(_cursorKey(conf, t));
      if (encoded == null) return (null, null);
      final data = jsonDecode(encoded) as Map;
      final seen = _stamp(data['seen']);
      final checked = _stamp(data['checked']);
      final now = DateTime.now().toUtc();
      if (checked == null || checked.isAfter(now) || checked.toIso8601String() != data['checked'] ||
          (data['seen'] != null && (seen == null || seen.isAfter(now) || seen.toIso8601String() != data['seen']))) return (null, null);
      return (seen, checked);
    } catch (_) {
      return (null, null);
    }
  }

  static Map<String, Object?> _rowOf(Map m, Set<String> cols) =>
      <String, Object?>{
        for (final e in m.entries)
          if (cols.contains('${e.key}'))
            '${e.key}': e.value is bool
                ? ((e.value as bool) ? 1 : 0)
                : (e.value is Map || e.value is List
                    ? jsonEncode(e.value)
                    : e.value)
      };

  static String _rest(
          (String, String) conf, String table, Map<String, String> params) =>
      Uri.parse('${conf.$1}/rest/v1/$table')
          .replace(queryParameters: params)
          .toString();

  // Quote scalar values inside PostgREST boolean expressions. Uri encodes the
  // resulting query parameter, including commas/parentheses in actual IDs.
  static String _literal(Object value) => jsonEncode('$value');

  static Future<int> _localSyncCount() async {
    var count = 0;
    for (final t in syncTables) {
      count += int0((await Db.one('SELECT COUNT(*) n FROM "$t"'))?['n']);
    }
    return count;
  }

  static Future<int> _pull((String, String) conf, {bool first = false, int? expected}) async {
    var loaded = first ? await _localSyncCount() : 0;
    var table = '';
    void report([int rows = 0]) {
      loaded += rows;
      pullProgress.value = PullProgress(table, loaded, expected);
    }
    try {
      for (final t in syncTables) {
        if (_missingTables.contains(t) && !first) continue;
        table = t;
        report();
        try {
          await _pullTable(conf, t, (applied, added) => report(first ? added : applied));
        } catch (err) {
          failedTables[t] = _why(err);
          lastError = '$t: $err';
        }
      }
      table = 'tombstones';
      report();
      try {
        await _pullFeed(conf, table, 'at', const ['tbl', 'row_id'], (applied, net) => report(first ? net : applied));
      } catch (err) {
        failedTables[table] = _why(err);
        lastError = '$table: $err';
      }
      if (first && failedTables.isNotEmpty) throw StateError(lastError);
      await _checkOpenShifts();
      _bump = DateTime.now();
      Db.changes.value++;
    DbChanges.bumpAll();
      return first ? await _localSyncCount() : loaded;
    } finally {
      pullProgress.value = null;
    }
  }

  static Future<void> _pullTable((String, String) conf, String t, void Function(int, int) onPage) async {
    final pk = pkOf[t] ?? 'id';
    if (_unstamped.contains(t)) {
      await _pullFeed(conf, t, null, [pk], onPage);
      return;
    }
    try {
      await _pullFeed(conf, t, 'updated_at', [pk], onPage);
    } on _SyncReadError catch (e) {
      if (optionalTables.contains(t) && _tableMissing(e.response)) {
        _missingTables.add(t);
        rethrow;
      }
      if (!e.toString().contains('42703') ||
          !e.toString().contains('updated_at')) rethrow;
      await _pullFeed(conf, t, null, [pk], onPage);
      _unstamped.add(t);
    }
  }

  static Future<void> _pullFeed((String, String) conf, String t,
      String? timeCol, List<String> keys, void Function(int, int) onPage) async {
    final isTomb = t == 'tombstones';
    final order = [if (timeCol != null) timeCol, ...keys];
    final cols = {
      for (final c in await Db.q('PRAGMA table_info("$t")')) '${c['name']}'
    };
    if (cols.isEmpty) throw StateError('Local table missing: $t');
    final (start, time) = timeCol == null ? (null, null) : await _cursor(conf, t);
    var newest = start;
    // A successful sweep also moves the safe replay window forward when
    // no rows changed. Use the first response's server time, not the phone time.
    final lowerBound = time?.subtract(_overlap);
    DateTime? checked;
    List<Object>? after;
    var deferred = false;
    while (true) {
      final filters = <String, String>{
        'select': isTomb ? 'tbl,row_id,at' : '*',
        'order': order.map((c) => '$c.asc').join(','),
        'limit': '$_pageSize',
        if (lowerBound != null && timeCol != null) timeCol: 'gte.${lowerBound.toIso8601String()}',
      };
      final position = after;
      if (position != null) {
        filters['or'] = '(${[
          for (var i = 0; i < order.length; i++)
            if (i == 0)
              '${order[i]}.gt.${_literal(position[i])}'
            else
              'and(${[
                for (var j = 0; j < i; j++)
                  '${order[j]}.eq.${_literal(position[j])}',
                '${order[i]}.gt.${_literal(position[i])}'
              ].join(',')})'
        ].join(',')})';
      }
      final r = await _req('GET', _rest(conf, t, filters), conf.$2);
      if ((r['code'] as int) >= 300) throw _SyncReadError(t, r);
      checked ??= r['date'] is String ? HttpDate.parse(r['date'] as String).toUtc() : null;
      final list = jsonDecode(r['body'] as String) as List;
      if (list.isEmpty) break;
      final values = <Map>[];
      for (final raw in list) {
        final m = raw as Map;
        if (order.any((k) => m[k] is! String && m[k] is! num))
          throw StateError('Missing sync position for $t');
        if (timeCol != null) {
          final stamp = _stamp(m[timeCol]);
          if (stamp == null) throw StateError('Invalid server timestamp in $t');
          if (newest == null || stamp.isAfter(newest)) newest = stamp;
        }
        if (isTomb) {
          final target = '${m['tbl']}';
          if (!syncTables.contains(target)) continue;
          final pk = pkOf[target] ?? 'id';
          final id = '${m['row_id']}';
          // An old delete must never remove a row that was recreated. There is
          // no atomic change feed, so confirm absence for a local candidate.
          if (await Db.one('SELECT 1 FROM "$target" WHERE "$pk"=?', [id]) ==
              null) continue;
          final exists = await _req(
              'GET',
              _rest(conf, target, {'select': pk, pk: 'eq.$id', 'limit': '1'}),
              conf.$2);
          if ((exists['code'] as int) >= 300)
            throw _SyncReadError(target, exists);
          if ((jsonDecode(exists['body'] as String) as List).isNotEmpty)
            continue;
        }
        values.add(m);
      }
      var rowsApplied = 0, net = 0;
      await Db.d.transaction((tx) async {
        for (final m in values) {
          final dest = isTomb ? '${m['tbl']}' : t;
          final pk = pkOf[dest] ?? 'id';
          final id = '${isTomb ? m['row_id'] : m[pk]}';
          final pending = await tx.rawQuery(
              'SELECT 1 FROM sync_queue WHERE tbl=? AND row_id=? AND done=0 LIMIT 1',
              [dest, id]);
          if (pending.isNotEmpty) {
            deferred = true;
            continue;
          }
          if (isTomb) {
            final removed = await tx.delete(dest, where: '"$pk"=?', whereArgs: [id]);
            rowsApplied += removed;
            net -= removed;
          } else {
            final row = _rowOf(m, cols);
            // Update in place: REPLACE can cascade deletes and drops fields
            // that exist only on the phone.
            row.remove('kitchen_sent');
            if (dest == 'daily_consumption') {
              final conflicts = await tx.rawQuery('SELECT id FROM daily_consumption WHERE (date=? AND material=? AND (id IS NULL OR id<>?)) OR (id=? AND (date IS NOT ? OR material IS NOT ?)) LIMIT 1', [row['date'], row['material'], id, id, row['date'], row['material']]);
              if (conflicts.isNotEmpty) {
                deferred = true;
                continue;
              }
            }
            if (dest == 'shifts') {
              final here = await tx.query(dest, columns: ['updated_at'], where: '"$pk"=?', whereArgs: [id]);
              final existing = here.isEmpty ? null : _stamp(here.single['updated_at']);
              final incoming = _stamp(row['updated_at']);
              if (existing != null && incoming != null && existing.isAfter(incoming)) continue;
            }
            final changed =
                await tx.update(dest, row, where: '"$pk"=?', whereArgs: [id]);
            if (changed == 0) { await tx.insert(dest, row); net++; }
            rowsApplied++;
          }
        }
      });
      if (rowsApplied != 0) onPage(rowsApplied, net);
      final next = [for (final k in order) (list.last as Map)[k] as Object];
      if (after != null &&
          order.asMap().keys.every((i) => next[i] == after![i])) {
        throw StateError('Server paging did not advance for $t');
      }
      after = next;
      // Ask until the server returns zero: its max-rows setting may be below _pageSize.
    }
    if (!deferred && checked != null && timeCol != null) {
      await Db.setKv(_cursorKey(conf, t), jsonEncode({'seen': newest?.toIso8601String(), 'checked': checked.toIso8601String()}));
    }
  }

  /// After a pull: more than one open shift means the phones disagreed (opened while offline). Never silent.
  static Future<void> _checkOpenShifts() async {
    try {
      final rows = await Db.q(
          "SELECT shift_id, cashier_name FROM shifts WHERE status='open' ORDER BY start_time DESC");
      if (rows.length > 1) {
        conflict.value =
            'فيه ${rows.length} ورديات مفتوحة: ${rows.map((e) => '${e['cashier_name']}').join(' و ')}. اقفل الزيادة.';
      } else {
        conflict.value = '';
      }
    } catch (_) {}
  }

  static bool _changingShift = false;

  static bool _shiftConflict(Map<String, dynamic> r) {
    try {
      final body = jsonDecode(r['body'] as String) as Map;
      return body['code'] == '23505' && '${body['message']}'.contains('shifts_one_open_idx');
    } catch (_) {
      return false;
    }
  }

  /// Make the authoritative change on the server first, without waiting for
  /// a pull/push of the other 26 tables. Never open locally while offline.
  static Future<String?> changeShift(Map<String, Object?> fields, {required bool opening}) async {
    if (_changingShift) return 'فيه طلب وردية شغال دلوقتي.';
    _changingShift = true;
    try {
      final conf = await cfg();
      if (conf == null) return 'اتصال المزامنة مش متظبط.';
      final id = '${fields['shift_id']}';
      final body = Map<String, Object?>.from(fields);
      if (!opening) body.remove('shift_id');
      final r = await _req(
        opening ? 'POST' : 'PATCH',
        _rest(conf, 'shifts', opening ? {'select': '*'} : {'shift_id': 'eq.$id', 'status': 'eq.open', 'select': '*'}),
        conf.$2, body, {'Prefer': 'return=representation'},
      );
      if (opening && _shiftConflict(r)) {
        final open = await _refreshOpenShift(conf);
        return open == null
            ? 'كانت فيه وردية مفتوحة على جهاز تاني. راجع حالة الوردية وحاول تاني.'
            : 'فيه وردية مفتوحة على جهاز تاني باسم ${open['cashier_name']}.';
      }
      if ((r['code'] as int) >= 300) return 'السيرفر ماقبلش طلب الوردية. حالة الوردية ماتغيرتش على التليفون.';
      final rows = jsonDecode(r['body'] as String) as List;
      if (rows.isEmpty) {
        final check = await _req('GET', _rest(conf, 'shifts', {'shift_id': 'eq.$id', 'select': '*', 'limit': '1'}), conf.$2);
        if ((check['code'] as int) < 300) {
          final current = jsonDecode(check['body'] as String) as List;
          if (current.isNotEmpty) await _saveShift(current.single as Map);
        }
        await _refreshOpenShift(conf);
        return 'الوردية اتغيرت على جهاز تاني. راجع حالتها الحالية.';
      }
      await _saveShift(rows.single as Map);
      return null;
    } catch (_) {
      // The server may have committed before the network dropped. Do not write
      // or claim success locally; the next targeted pull or sync confirms it.
      return 'مقدرناش نتأكد من نتيجة طلب الوردية. راجع حالة الوردية بعد رجوع الاتصال.';
    } finally {
      _changingShift = false;
      kick();
    }
  }

  static Future<Map?> _refreshOpenShift((String, String) conf) async {
    final r = await _req('GET', _rest(conf, 'shifts', {'select': '*', 'status': 'eq.open', 'limit': '1'}), conf.$2);
    if ((r['code'] as int) >= 300) return null;
    final list = jsonDecode(r['body'] as String) as List;
    if (list.isEmpty) return null;
    final row = list.single as Map;
    await _saveShift(row);
    return row;
  }

  static Future<void> _saveShift(Map raw) async {
    final cols = {for (final c in await Db.q('PRAGMA table_info(shifts)')) '${c['name']}'};
    final row = _rowOf(raw, cols);
    await Db.d.transaction((tx) async {
      final id = '${row['shift_id']}';
      final queued = await tx.rawQuery("SELECT 1 FROM sync_queue WHERE tbl='shifts' AND row_id=? AND done=0 LIMIT 1", [id]);
      if (queued.isNotEmpty) throw StateError('Shift has pending local work');
      final local = await tx.query('shifts', columns: ['updated_at'], where: 'shift_id=?', whereArgs: [id]);
      if (local.isNotEmpty) {
        final prev = _stamp(local.single['updated_at']);
        final next = _stamp(row['updated_at']);
        if (prev != null && next != null && prev.isAfter(next)) return;
        await tx.update('shifts', row, where: 'shift_id=?', whereArgs: [id]);
      } else {
        await tx.insert('shifts', row);
      }
    });
    await Session.loadShift();
    Db.changes.value++;
    DbChanges.bumpAll();
  }

  /// Queue every row of every sync table (first full upload of old data).
  /// Rows that a first full upload would send, per table. Shown before anything is queued.
  static Future<Map<String, int>> uploadPreview() async {
    final out = <String, int>{};
    for (final t in syncTables) {
      try {
        final r = await Db.one('SELECT COUNT(*) n FROM "$t"');
        final n = int0(r?['n']);
        if (n > 0) out[t] = n;
      } catch (_) {}
    }
    return out;
  }

  /// Rows that exist on this phone but not on the server, per table (compares primary keys with the server).
  static Future<Map<String, List<String>>> missingOnServer() async {
    final conf = await cfg();
    if (conf == null) throw 'حط رابط المشروع والمفتاح الأول';
    final out = <String, List<String>>{};
    for (final t in syncTables) {
      if (t == 'daily_consumption') {
        final remote = <(Object?,Object?), Object?>{};
        Object? after;
        while (true) {
          final r = await _req('GET', _rest(conf,t,{'select':'id,date,material','order':'id.asc','limit':'1000',if(after!=null)'id':'gt.$after'}), conf.$2);
          if ((r['code'] as int) >= 300) throw _SyncReadError(t,r);
          final page = jsonDecode(r['body'] as String) as List;
          if (page.isEmpty) break;
          for (final raw in page) {
            final row = raw as Map;
            final k = (row['date'], row['material']);
            if (remote.containsKey(k)) throw StateError('Ambiguous server consumption rows');
            remote[k] = row['id'];
          }
          final next = (page.last as Map)['id'];
          if (next == null || next == after) throw StateError('Daily consumption comparison did not advance');
          after = next;
        }
        final seen = <(Object?,Object?)>{};
        final miss = <String>[];
        for(final l in await Db.q('SELECT id,date,material FROM daily_consumption')) {
          final k = (l['date'],l['material']);
          if (k.$1 == null || k.$2 == null || !seen.add(k) || l['id'] == null) throw StateError('Unresolved local consumption rows; upload cancelled');
          if (!remote.containsKey(k)) miss.add('${l['id']}');
        }
        if (miss.isNotEmpty) out[t] = miss;
        continue;
      }
      final pk = pkOf[t] ?? 'id';
      List<Map<String, Object?>> local;
      try {
        local = await Db.q('SELECT "$pk" AS k FROM "$t"');
      } catch (_) {
        continue;
      }
      if (local.isEmpty) continue;
      final remote = <String>{};
      var off = 0;
      var skip = false;
      while (true) {
        final r = await _req(
            'GET',
            '${conf.$1}/rest/v1/$t?select=$pk&order=$pk.asc&limit=1000&offset=$off',
            conf.$2);
        if (optionalTables.contains(t) && _tableMissing(r)) {
          skip = true;
          break;
        }
        if ((r['code'] as int) >= 300)
          throw 'GET $t: ${r['code']} ${r['body']}';
        final list = jsonDecode('${r['body']}') as List;
        for (final e in list) {
          remote.add('${(e as Map)[pk]}');
        }
        if (list.length < 1000) break;
        off += 1000;
      }
      if (skip) continue;
      final miss = [
        for (final l in local)
          if (!remote.contains('${l['k']}')) '${l['k']}'
      ];
      if (miss.isNotEmpty) out[t] = miss;
    }
    return out;
  }

  /// Queues only the given rows (table -> primary keys).
  static Future<int> queueRows(Map<String, List<String>> rows) async {
    var n = 0;
    final now = ts(DateTime.now());
    for (final e in rows.entries) {
      for (final id in e.value) {
        await Db.d.insert('sync_queue', {
          'tbl': e.key,
          'row_id': id,
          'op': 'upsert',
          'created_at': now,
          'done': 0
        });
        n++;
      }
    }
    await refreshPending();
    run();
    return n;
  }

  static final uploadNote = ValueNotifier<String>('');

  static Future<void> loadUploadNote() async {
    final n = await Db.kv('initial_upload_rows');
    final st = await Db.kv('initial_upload_done') ?? '';
    if (st == '1' && n != null && n.isNotEmpty)
      uploadNote.value = 'اترفع $n صف';
    if (st == 'server_had_data')
      uploadNote.value =
          'السيرفر كان فيه بيانات، نزّلناها ومرفعناش حاجة قديمة فوقها';
  }

  static Future<void> _autoInitialUpload() async {
    if ((await Db.kv('initial_upload_done') ?? '').isNotEmpty) return;
    final prev = await uploadPreview();
    final total = prev.values.fold<int>(0, (a, b) => a + b);
    if (total == 0) {
      await Db.setKv('initial_upload_done', 'empty');
      return;
    }
    final remote = await remoteCounts();
    final remoteBusiness = ['items', 'sales', 'inventory', 'orders']
        .fold<int>(0, (a, t) => a + (remote[t] ?? 0));
    if (remoteBusiness > 0) {
      await Db.setKv('initial_upload_done', 'server_had_data');
      uploadNote.value =
          'السيرفر كان فيه بيانات، نزّلناها ومرفعناش حاجة قديمة فوقها';
      return;
    }
    await queueAll(run_: false);
    await Db.setKv('initial_upload_rows', '$total');
    await Db.setKv('initial_upload_done', '1');
    uploadNote.value = 'اترفع $total صف';
  }

  /// Plain Arabic for the last sync error (never a raw server message on the main line).
  static String plainError() {
    if (failedTables.isNotEmpty) {
      final parts = [
        for (final e in failedTables.entries.take(3)) '${e.key} (${e.value})'
      ];
      final more =
          failedTables.length > 3 ? ' و${failedTables.length - 3} كمان' : '';
      return 'فشلت مزامنة جدول: ${parts.join('، ')}$more. باقي الجداول بتكمل عادي.';
    }
    final e = lastError;
    if (e.contains('42501') || e.contains('401') || e.contains('403'))
      return 'السيرفر لسه مش جاهز لاستقبال البيانات (محتاج ملف الـ SQL)';
    if (e.contains('PGRST205') || e.contains('404'))
      return 'جداول السيرفر لسه ناقصة (محتاج ملف الـ SQL)';
    if (e.isEmpty) return 'بيحاول يتصل...';
    return 'في مشكلة في المزامنة، هيحاول تاني لوحده';
  }

  /// Fills the server address and key when missing (public build gets them at build time, not from source).
  static Future<void> ensureDefaults() async {
    const defUrl = 'https://vtzwhrijmtbjapfcezny.supabase.co';
    const defKey = String.fromEnvironment('SUPABASE_KEY');
    if ((await Db.kv('supabase_url') ?? '').isEmpty)
      await Db.setKv('supabase_url', defUrl);
    if ((await Db.kv('supabase_key') ?? '').isEmpty && defKey.isNotEmpty)
      await Db.setKv('supabase_key', defKey);
  }

  /// Exact number of rows on the server per table (for the first-download preview). Paged by primary key only.
  static Future<Map<String, int>> remoteCounts({void Function(String)? onTable}) async {
    final conf = await cfg();
    if (conf == null) throw 'حط رابط المشروع والمفتاح الأول';
    final out = <String, int>{};
    for (final t in syncTables) {
      onTable?.call(t);
      final pk = pkOf[t] ?? 'id';
      var n = 0, off = 0;
      while (true) {
        final r = await _req(
            'GET',
            '${conf.$1}/rest/v1/$t?select=$pk&order=$pk.asc&limit=1000&offset=$off',
            conf.$2);
        if (optionalTables.contains(t) && _tableMissing(r)) {
          _missingTables.add(t);
          break;
        }
        if ((r['code'] as int) >= 300)
          throw 'GET $t: ${r['code']} ${r['body']}';
        final len = (jsonDecode('${r['body']}') as List).length;
        n += len;
        if (len < 1000) break;
        off += 1000;
      }
      if (n > 0) out[t] = n;
    }
    return out;
  }

  /// True when this phone holds no business data at all (fresh public install).
  static Future<bool> localIsEmpty() async {
    for (final t in syncTables) {
      try {
        final r = await Db.one('SELECT COUNT(*) n FROM "$t"');
        if (int0(r?['n']) > 0) return false;
      } catch (_) {}
    }
    return true;
  }

  /// Confirmed first download. Refuses (returns an Arabic message) unless the local database is completely empty,
  /// so existing local data is never overwritten. Returns null on success.
  static Future<String?> firstDownload({int? expected, void Function(int)? onComplete}) async {
    if (_busy) return 'فيه مزامنة شغالة. جرب بعد ما تخلص.';
    final conf = await cfg();
    if (conf == null) return 'حط رابط المشروع والمفتاح الأول';
    if (!await localIsEmpty() &&
        await Db.kv('initial_download_in_progress') != conf.$1) {
      return 'التليفون ده فيه بيانات أصلاً. التحميل الأول بيشتغل على تليفون فاضي بس عشان ميمسحش حاجة.';
    }
    _busy = true;
    _pulling = true;
    failedTables.clear();
    try {
      await Db.setKv('initial_download_in_progress', conf.$1);
      final loaded = await _pull(conf, first: true, expected: expected);
      await Db.setKv('initial_download_done', ts(DateTime.now()));
      await Db.setKv('initial_upload_done', 'downloaded');
      await Db.setKv('initial_download_in_progress', '');
      await refreshPending();
      _lastPull = DateTime.now();
      status.value = 'online';
      onComplete?.call(loaded);
      return null;
    } catch (e) {
      return 'فشل التحميل: $e';
    } finally {
      _busy = false;
      _pulling = false;
    }
  }

  static Future<int> queueAll({bool run_ = true}) async {
    int n = 0;
    for (final t in syncTables) {
      final pk = pkOf[t] ?? 'id';
      try {
        await Db.d.execute(
            'INSERT INTO sync_queue (tbl,row_id,op,created_at,done) SELECT ?, "$pk", \'upsert\', ?, 0 FROM "$t"',
            [t, ts(DateTime.now())]);
        n++;
      } catch (_) {}
    }
    await refreshPending();
    if (run_) run();
    return n;
  }
}

/// Back from the background (e.g. after WhatsApp): sync again right away, no tap needed.
class _Life with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    Sync.fg = s == AppLifecycleState.resumed;
    if (s == AppLifecycleState.resumed) {
      Sync.kick();
    }
  }
}

class SyncIcon extends StatelessWidget {
  const SyncIcon({super.key});
  @override
  Widget build(BuildContext c) => ValueListenableBuilder<PullProgress?>(
    valueListenable: Sync.pullProgress,
    builder: (c, pull, idle) {
      if (pull == null || pull.expected != null) return idle!;
      return IconButton(
        tooltip: 'بيزامن ${syncTableLabel(pull.table)} • ${pull.loaded} صف اتراجع',
        icon: const StaticSpinner(size: 20, color: gold),
        onPressed: () => toast(c, 'بيزامن ${syncTableLabel(pull.table)} • ${pull.loaded} صف اتراجع'),
      );
    },
    child: ValueListenableBuilder<String>(
        valueListenable: Sync.status,
        builder: (c, s, _) {
          final m = {
            'offline': (Icons.cloud_off, Colors.grey, 'أوفلاين'),
            'online': (Icons.cloud_done, Colors.green, 'أونلاين ومتزامن'),
            'syncing': (Icons.cloud_sync, Colors.orange, 'بيتزامن...'),
            'error': (Icons.cloud_off, Colors.red, 'خطأ في المزامنة'),
            'nosetup': (Icons.cloud_queue, Colors.blueGrey, 'المزامنة مش مظبوطة'),
          }[s]!;
          return ValueListenableBuilder<int>(
            valueListenable: Sync.pending,
            builder: (c, n, _) => IconButton(
              tooltip: m.$3,
              icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: Icon(m.$1, color: m.$2)),
              onPressed: () {
                toast(c, '${m.$3}${n > 0 ? ' - في انتظار الرفع: $n' : ''}${s == 'error' ? '\n${Sync.lastError}' : ''}');
                Sync.run(force: true);
              },
            ),
          );
        },
      ),
  );
}

// ---------------- App ----------------
final navKey = GlobalKey<NavigatorState>();

class CafeApp extends StatelessWidget {
  final Widget home;
  const CafeApp({super.key, this.home = const LoginPage()});
  @override
  Widget build(BuildContext c) => MaterialApp(
        title: 'الكاشير',
        navigatorKey: navKey,
        debugShowCheckedModeBanner: false,
        locale: const Locale('en'),
        builder: (ctx, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
        theme: luxTheme(),
        home: home,
      );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final u = TextEditingController(), p = TextEditingController();
  String err = '';
  bool busy = false;

  Future<void> login() async {
    setState(() {
      busy = true;
      err = '';
    });
    final row = await Db.one("SELECT * FROM users WHERE username=? AND COALESCE(status,'active')='active'", [u.text.trim()]);
    bool ok = false;
    if (row != null) {
      final h = '${row['password']}'.replaceFirst(r'$2y$', r'$2a$');
      try {
        ok = BCrypt.checkpw(p.text, h);
      } catch (_) {}
    }
    if (!ok) {
      setState(() {
        busy = false;
        err = 'اسم المستخدم أو كلمة المرور غلط';
      });
      return;
    }
    Session.user = row!;
    await Db.setKv('session_user', '${row['id']}');
    await Session.loadShift();
    if (!mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const Shell()));
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: Container(
          decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF4A3526), Color(0xFF241912)])),
          child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(children: [
                ClipRRect(borderRadius: BorderRadius.circular(28), child: Image.asset('assets/logo.png', width: 150, height: 150)),
                const SizedBox(height: 8),
                const Text('نظام الكافيه', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: gold)),
                const SizedBox(height: 24),
                TextField(controller: u, decoration: const InputDecoration(labelText: 'اسم المستخدم', border: OutlineInputBorder())),
                const SizedBox(height: 12),
                TextField(controller: p, obscureText: true, onSubmitted: (_) => login(), decoration: const InputDecoration(labelText: 'كلمة المرور', border: OutlineInputBorder())),
                if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(err, style: const TextStyle(color: Colors.red))),
                const SizedBox(height: 16),
                SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : login, child: const Text('دخول'))),
              ]),
            ),
          ),
        ),
        ),
      );
}

Future<void> logout(BuildContext c) async {
  if (!await confirmDlg(c, 'تسجيل الخروج؟')) return;
  await Db.setKv('session_user', '');
  Session.user = {};
  Session.shift = null;
  if (c.mounted) Navigator.of(c).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginPage()), (r) => false);
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

List<(String, IconData, Widget)> menuEntries() => [
      ('لوحة التحكم', Icons.dashboard, const DashboardPage()),
      if (can('view_pos')) ('نقاط البيع', Icons.point_of_sale, const PosPage()),
      if (can('view_pos')) ('الطاولات', Icons.table_restaurant, const TablesPage()),
      if (can('view_pos') && Prefs.buffet.value) ('طلبات البوفيه', Icons.restaurant, const KitchenPage()),
      if (can('view_reports') || can('view_sales')) ('ملخص المبيعات', Icons.summarize, const SalesSummaryPage()),
      if (can('view_reports') || can('view_sales')) ('التقارير', Icons.bar_chart, const ReportsPage()),
      if (can('view_shift_reports') || can('view_pos')) ('الورديات', Icons.timer, const ShiftsPage()),
      if (can('view_products')) ('المنتجات', Icons.restaurant_menu, const ItemsPage()),
      if (can('view_inventory')) ('المخزون', Icons.inventory_2, const InventoryPage()),
      if (can('view_suppliers')) ('الموردين', Icons.local_shipping, const SuppliersPage()),
      if (can('view_suppliers')) ('المشتريات', Icons.shopping_cart, const PurchasesPage()),
      if (can('view_expenses')) ('المصروفات', Icons.money_off, const ExpensesPage()),
      if (can('view_salaries')) ('الرواتب', Icons.badge, const SalariesPage()),
      if (Session.isManager) ('الخزنة الرئيسية', Icons.account_balance, const TreasuryPage()),
      if (Session.isManager) ('السجلات', Icons.history, const ActivityLogsPage()),
      if (can('view_pos')) ('استهلاك الموظفين', Icons.free_breakfast, const EmpConsumptionPage()),
      if (can('view_pos')) ('المرتجعات', Icons.undo, const SalesReturnsPage()),
      if (can('view_pos')) ('العملاء', Icons.people, const CustomersPage()),
      ('الإعدادات', Icons.settings, const SettingsHub()),
    ];

void openPage(BuildContext c, String title, Widget page) =>
    Navigator.push(c, MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: Text(title), actions: const [SyncIcon()]), body: page)));

class _ShellState extends State<Shell> {
  int i = 0;
  late final List<(String, IconData, Widget)> pages;

  @override
  void initState() {
    super.initState();
    pages = [
      ('الرئيسية', Icons.home_rounded, const HomePage()),
      if (can('view_pos')) ('الطاولات', Icons.table_restaurant, const TablesPage()),
      if (can('view_pos')) ('نقاط البيع', Icons.point_of_sale, const PosPage()),
      ('المزيد', Icons.apps_rounded, const MorePage()),
    ];
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: (i == 0 || pages[i].$1 == 'نقاط البيع')
            ? null
            : AppBar(
                title: Text(pages[i].$1),
                actions: [
                  const SyncIcon(),
                  Center(child: Text(Session.name, style: const TextStyle(fontSize: 12))),
                  IconButton(icon: const Icon(Icons.logout), onPressed: () => logout(c)),
                ],
              ),
        body: Stack(children: [
          KeyedSubtree(key: ValueKey(i), child: pages[i].$3),
          const AssistantBubble(),
        ]),
        bottomNavigationBar: NavigationBar(
          animationDuration: Duration.zero,
          selectedIndex: i,
          onDestinationSelected: (v) => setState(() => i = v),
          destinations: [for (final p in pages) NavigationDestination(icon: Icon(p.$2), label: p.$1)],
        ),
      );
}

class MorePage extends StatelessWidget {
  const MorePage({super.key});
  @override
  Widget build(BuildContext c) => ValueListenableBuilder<bool>(
      valueListenable: Prefs.buffet,
      builder: (c, _, __) => ValueListenableBuilder<bool>(
          valueListenable: Prefs.moreGrid,
          builder: (c, grid, ___) {
            final entries = menuEntries();
            return ListView(padding: const EdgeInsets.fromLTRB(10, 8, 10, 30), children: [
              Row(children: [
                const Expanded(child: Text('المزيد', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: gold))),
                SegmentedButton<bool>(
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: true, icon: Icon(Icons.grid_view_rounded, size: 18)),
                    ButtonSegment(value: false, icon: Icon(Icons.view_list_rounded, size: 18)),
                  ],
                  selected: {grid},
                  onSelectionChanged: (s) => Prefs.setMoreGrid(s.first),
                ),
              ]),
              const SizedBox(height: 6),
              if (grid)
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.95,
                  children: [
                    for (var k = 0; k < entries.length; k++)
                      FadeSlide(
                        index: k,
                        child: PressScale(
                          onTap: () => openPage(c, entries[k].$1, entries[k].$3),
                          child: Container(
                            decoration: luxGlass(r: 20),
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Container(padding: const EdgeInsets.all(11), decoration: BoxDecoration(color: gold.withOpacity(.14), shape: BoxShape.circle), child: Icon(entries[k].$2, color: gold, size: 24)),
                              const SizedBox(height: 7),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Text(entries[k].$1, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5)),
                              ),
                            ]),
                          ),
                        ),
                      ),
                  ],
                )
              else
                for (var k = 0; k < entries.length; k++)
                  FadeSlide(
                    index: k,
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                          gradient: const LinearGradient(colors: [Color(0xFF3A2A1F), Color(0xFF2B1E15)]),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0x33D4AF37))),
                      child: ListTile(
                        leading: Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: gold.withOpacity(.14), shape: BoxShape.circle), child: Icon(entries[k].$2, color: gold, size: 22)),
                        title: Text(entries[k].$1, style: const TextStyle(fontWeight: FontWeight.bold)),
                        trailing: const Icon(Icons.chevron_left, color: gold),
                        onTap: () => openPage(c, entries[k].$1, entries[k].$3),
                      ),
                    ),
                  ),
              const SizedBox(height: 14),
              OutlinedButton.icon(onPressed: () => logout(c), icon: const Icon(Icons.logout), label: const Text('تسجيل الخروج')),
            ]);
          }));
}

const permLabels = <String, String>{
  'view_pos': 'نقاط البيع والطاولات',
  'view_sales': 'ملخص المبيعات',
  'view_reports': 'التقارير',
  'view_shift_reports': 'الورديات',
  'view_products': 'المنتجات',
  'view_inventory': 'المخزون',
  'view_suppliers': 'الموردين والمشتريات',
  'view_expenses': 'المصروفات',
  'add_expenses': 'إضافة مصروف',
  'view_salaries': 'الرواتب',
  'add_salaries': 'صرف راتب',
  'manage_users': 'إدارة المستخدمين',
  'edit_purchases': 'تعديل فواتير المشتريات',
  'view_treasury': 'الخزنة الرئيسية',
};

Map<String, dynamic> permsOf(Map<String, Object?> u) {
  try {
    final p = jsonDecode('${u['permissions'] ?? '{}'}');
    if (p is Map) return p.cast<String, dynamic>();
  } catch (_) {}
  return {};
}

class UsersPage extends StatelessWidget {
  const UsersPage({super.key});

  Future<void> editUser(BuildContext ctx, Map<String, Object?> u) async {
    final perms = permsOf(u);
    var role = '${u['role'] ?? 'cashier'}';
    final sel = <String>{for (final k in permLabels.keys) if (perms[k] == true) k};
    var all = perms['all'] == true || role == 'admin';
    await showDialog(animationStyle: AnimationStyle.noAnimation, 
      context: ctx,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: Text('صلاحيات ${u['display_name']}'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<String>(
                  value: role,
                  decoration: const InputDecoration(labelText: 'الدور'),
                  items: const [
                    DropdownMenuItem(value: 'cashier', child: Text('كاشير')),
                    DropdownMenuItem(value: 'manager', child: Text('مدير')),
                    DropdownMenuItem(value: 'admin', child: Text('أدمن')),
                  ],
                  onChanged: (v) => setD(() => role = v ?? 'cashier'),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: all || role == 'admin',
                  onChanged: role == 'admin' ? null : (v) => setD(() => all = v ?? false),
                  title: const Text('كل الصلاحيات', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                const Divider(),
                for (final e in permLabels.entries)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: role == 'admin' || all || sel.contains(e.key),
                    onChanged: role == 'admin' || all ? null : (v) => setD(() => v == true ? sel.add(e.key) : sel.remove(e.key)),
                    title: Text(e.value, style: const TextStyle(fontSize: 13)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
            FilledButton(
              onPressed: () async {
                final map = <String, dynamic>{'all': role == 'admin' || all};
                for (final k in sel) {
                  map[k] = true;
                }
                await Db.update('users', {'role': role, 'permissions': jsonEncode(map)}, 'id=?', [u['id']]);
                Navigator.pop(d);
                if (ctx.mounted) toast(ctx, 'تم حفظ صلاحيات ${u['display_name']}');
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) => DbBuilder((ctx) => FutureBuilder(
        future: Db.q('SELECT id, username, display_name, role, status, permissions FROM users ORDER BY username'),
        builder: (ctx, snap) => Scaffold(
          backgroundColor: Colors.transparent,
          floatingActionButton: FloatingActionButton(
              child: const Icon(Icons.person_add),
              onPressed: () async {
                final un = await askText(ctx, 'اسم المستخدم');
                if (un == null || un.isEmpty || !ctx.mounted) return;
                final dn = await askText(ctx, 'الاسم الظاهر', init: un) ?? un;
                if (!ctx.mounted) return;
                final pw = await askText(ctx, 'كلمة المرور');
                if (pw == null || pw.length < 4 || !ctx.mounted) return;
                final role = await pickOne(ctx, 'الدور', ['cashier', 'manager', 'admin']);
                if (role == null) return;
                final perm = role == 'admin'
                    ? '{"all":true}'
                    : role == 'manager'
                        ? '{"view_reports":true,"view_shift_reports":true,"view_expenses":true,"view_salaries":true,"view_suppliers":true,"view_inventory":true,"view_products":true,"view_pos":true,"all":false}'
                        : '{"view_pos":true,"view_sales":true,"view_shift_reports":true,"view_products":true,"view_inventory":true,"view_expenses":true,"add_expenses":true,"view_salaries":true,"add_salaries":true,"all":false}';
                final nid = newId('u_');
                await Db.insert('users', {'id':nid, 'username':un, 'display_name':dn, 'password':BCrypt.hashpw(pw, BCrypt.gensalt()), 'role':role, 'permissions':perm, 'created_at':ts(DateTime.now()), 'status':'active'});
                if (ctx.mounted) toast(ctx, 'تم إنشاء المستخدم $dn');
              }),
          body: ListView(children: [
            for (final u in snap.data ?? [])
              ListTile(
                leading: CircleAvatar(backgroundColor: gold.withOpacity(.15), child: Icon(u['role'] == 'admin' ? Icons.shield : Icons.person, color: gold)),
                title: Text('${u['display_name']} (${u['username']})'),
                subtitle: Text('${u['role'] == 'admin' ? 'أدمن' : (u['role'] == 'manager' ? 'مدير' : 'كاشير')}  •  ${permsOf(u)['all'] == true ? 'كل الصلاحيات' : '${permLabels.keys.where((k) => permsOf(u)[k] == true).length} صلاحية'}  •  ${u['status'] == 'active' ? 'مفعل' : 'موقوف'}'),
                onTap: () => editUser(ctx, u),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      icon: const Icon(Icons.key),
                      tooltip: 'تغيير الباسورد',
                      onPressed: () async {
                        final pw = await askText(ctx, 'باسورد جديد لـ ${u['username']}');
                        if (pw == null || pw.length < 4) return;
                        await Db.update('users', {'password': BCrypt.hashpw(pw, BCrypt.gensalt())}, 'id=?', [u['id']]);
                        if (ctx.mounted) toast(ctx, 'تم تغيير الباسورد');
                      }),
                  IconButton(
                      icon: Icon(u['status'] == 'active' ? Icons.block : Icons.check_circle),
                      onPressed: () async {
                        await Db.update('users', {'status': u['status'] == 'active' ? 'inactive' : 'active'}, 'id=?', [u['id']]);
                      }),
                ]),
              ),
          ]),
        ),
      ));
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final url = TextEditingController(), key = TextEditingController();
  bool busy = false;
  @override
  void initState() {
    super.initState();
    Db.kv('supabase_url').then((v) => url.text = v ?? '');
    Db.kv('supabase_key').then((v) => key.text = v ?? '');
  }

  @override
  bool adv = false;
  double? prog;
  String upMsg = '';
  Future<void> _checkUpdate(BuildContext c) async {
    setState(() {
      busy = true;
      upMsg = 'بيدور على تحديث...';
    });
    final r = await Updater.check();
    Updater.available.value = r.update;
    upMsg = r.error ?? (r.update == null ? 'أنت على آخر نسخة (رقم $currentBuild).' : 'فيه تحديث جديد: نسخة ${r.update!.build}');
    if (mounted) setState(() => busy = false);
  }

  Future<void> _install(BuildContext c, UpdateInfo u) async {
    final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
        context: c,
        builder: (_) => AlertDialog(
              title: Text('تحديث إلى نسخة ${u.build}'),
              content: const Text('هيتحمل التحديث وتفتح شاشة التثبيت. بياناتك هتفضل زي ما هي، وبناخد نسخة احتياطية منها قبل ما التحديث يشتغل.'),
              actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('حمّل وثبّت'))],
            ));
    if (ok != true) return;
    setState(() {
      busy = true;
      prog = 0;
      upMsg = 'بيحمّل التحديث...';
    });
    final err = await Updater.downloadAndInstall(u, (p) {
      if (mounted) setState(() => prog = p);
    });
    upMsg = err ?? 'اتفتحت شاشة التثبيت. اضغط "تثبيت".';
    if (mounted) setState(() {
      busy = false;
      prog = null;
    });
  }

  Widget _updateCard(BuildContext c) => ValueListenableBuilder<UpdateInfo?>(
      valueListenable: Updater.available,
      builder: (_, u, __) => Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x33D4AF37))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('تحديث التطبيق (النسخة الحالية $currentBuild)', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: gold)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton(onPressed: busy ? null : () => _checkUpdate(c), child: const Text('فيه تحديث؟')),
                if (u != null) FilledButton.tonal(onPressed: busy ? null : () => _install(c, u), child: Text('حمّل نسخة ${u.build}')),
              ]),
              if (prog != null) Padding(padding: const EdgeInsets.only(top: 8), child: StaticBar(value: prog)),
              if (upMsg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(upMsg, style: const TextStyle(fontSize: 13))),
              if (u != null && upMsg.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('فيه تحديث جديد جاهز.', style: TextStyle(fontSize: 13))),
            ]),
          ));

  Widget build(BuildContext c) => ListView(padding: const EdgeInsets.all(14), children: [
        _updateCard(c),
        const Text('مزامنة Supabase', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Align(alignment: AlignmentDirectional.centerStart, child: TextButton(onPressed: () => setState(() => adv = !adv), child: Text(adv ? 'إخفاء الإعدادات المتقدمة' : 'إعدادات متقدمة'))),
        if (adv) ...[
          TextField(controller: url, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'Project URL', hintText: 'https://xxxx.supabase.co', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: key, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'anon public key', border: OutlineInputBorder())),
          const SizedBox(height: 10),
        ],
        ValueListenableBuilder<String>(
          valueListenable: Sync.status,
          builder: (_, s, __) => ValueListenableBuilder<int>(
            valueListenable: Sync.pending,
            builder: (_, pend, __) {
              final ok = s == 'online';
              final txt = ok
                  ? 'متصل ومتزامن'
                  : s == 'syncing'
                      ? (pend == 0 ? 'بيتصل بالسيرفر...' : 'بيتزامن... (فاضل $pend)')
                      : s == 'offline'
                          ? 'مش متصل دلوقتي: ${Sync.netReason.isEmpty ? 'مفيش إنترنت' : Sync.netReason}. هيكمل لوحده أول ما يرجع.'
                          : s == 'nosetup'
                              ? 'الاتصال لسه مش متظبط'
                              : Sync.plainError();
              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(14), border: Border.all(color: ok ? Colors.greenAccent : const Color(0x33D4AF37))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(txt, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: ok ? Colors.greenAccent : gold)),
                  const SizedBox(height: 6),
                  ValueListenableBuilder<String>(valueListenable: Sync.uploadNote, builder: (_, n, __) => n.isEmpty ? const SizedBox() : Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(n, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)))),
                  Text('بيانات مستنية الرفع: $pend', style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
                  const SizedBox(height: 8),
                  FilledButton.tonal(onPressed: () => Sync.run(force: true), child: const Text('زامن دلوقتي')),
                ]),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: const Color(0x0FFFFFFF), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x33FFFFFF))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
            Text('إزاي بتشتغل', style: TextStyle(fontWeight: FontWeight.bold, color: gold)),
            SizedBox(height: 6),
            Text('التطبيق بيتصل لوحده من غير أي تسجيل، وأي تعديل بيترفع تلقائي.', style: TextStyle(fontSize: 12.5, height: 1.5)),
            Text('على التليفون اللي فيه البيانات القديمة: اضغط "مقارنة ورفع الناقص": بيقارن بالسيرفر وبيرفع الصفوف الناقصة بس.', style: TextStyle(fontSize: 12.5, height: 1.5)),
            Text('على أي تليفون جديد: بيحمّل البيانات أول ما تفتحه، بعد ما توافق على العدد.', style: TextStyle(fontSize: 12.5, height: 1.5)),
          ]),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (adv) FilledButton(
              onPressed: () async {
                await Db.setKv('supabase_url', url.text.trim());
                await Db.setKv('supabase_key', key.text.trim());
                if (c.mounted) toast(c, 'اتحفظ');
                Sync.run();
              },
              child: const Text('حفظ')),
          if (adv) FilledButton.tonal(
              onPressed: () async {
                if (c.mounted) toast(c, 'بيختبر الاتصال...');
                final r = await Sync.test();
                if (c.mounted) showDialog(animationStyle: AnimationStyle.noAnimation, context: c, builder: (_) => AlertDialog(title: const Text('نتيجة اختبار الاتصال'), content: Text(r), actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))]));
              },
              child: const Text('اختبار الاتصال')),
          OutlinedButton(
              onPressed: () async {
                if (c.mounted) toast(c, 'بيقارن بياناتك بالسيرفر...');
                Map<String, List<String>> miss;
                try {
                  miss = await Sync.missingOnServer();
                } catch (e) {
                  if (c.mounted) toast(c, 'مقدرتش أقارن مع السيرفر دلوقتي: ${Sync.netReason.isEmpty ? 'جرّب تاني بعد شوية' : Sync.netReason}');
                  return;
                }
                if (!c.mounted) return;
                final total = miss.values.fold<int>(0, (a, b) => a + b.length);
                if (total == 0) {
                  await showDialog<void>(animationStyle: AnimationStyle.noAnimation, 
                      context: c,
                      builder: (_) => AlertDialog(
                            title: const Text('البيانات'),
                            content: const Text('كل بياناتك مرفوعة بالفعل (متطابق مع السيرفر). مفيش حاجة تترفع.'),
                            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
                          ));
                  return;
                }
                final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
                    context: c,
                    builder: (_) => AlertDialog(
                          title: const Text('فيه بيانات ناقصة على السيرفر'),
                          content: SingleChildScrollView(
                            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('فيه $total صف على التليفون مش موجود على السيرفر، هيترفعوا هما بس. متأكد؟'),
                              const SizedBox(height: 8),
                              for (final e in miss.entries.take(8)) Text('• ${e.key}: ${e.value.length}', style: const TextStyle(fontSize: 12)),
                              if (miss.length > 8) Text('• و${miss.length - 8} جدول كمان', style: const TextStyle(fontSize: 12)),
                            ]),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('ارفع الناقص')),
                          ],
                        ));
                if (ok != true) return;
                final n = await Sync.queueRows(miss);
                await Db.setKv('initial_upload_done', '1');
                if (c.mounted) toast(c, 'اتجهز رفع $n صف');
              },
              child: const Text('مقارنة ورفع الناقص')),
        ]),
        const SizedBox(height: 10),
        ValueListenableBuilder<String>(valueListenable: Sync.status, builder: (c, s, _) => Text('الحالة: $s  ${Sync.lastError.isEmpty ? '' : '\n${Sync.lastError}'}')),
        ValueListenableBuilder<int>(valueListenable: Sync.pending, builder: (c, n, _) => Text('في انتظار الرفع: $n')),
        const Divider(height: 30),
      ]);
}
