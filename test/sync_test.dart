import 'dart:convert';
import 'dart:io';
import 'dart:ffi' show DynamicLibrary;
import 'package:sqlite3/open.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('sync push+pull against mock PostgREST', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)');
    final store = <String, Map<String, Map<String, dynamic>>>{};
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((req) async {
      final t = req.uri.pathSegments.last;
      final body = await utf8.decoder.bind(req).join();
      expect(req.headers.value('apikey'), 'sb_x');
      expect(req.headers.value('authorization'), isNull, reason: 'no sign-in: the key only');
      store.putIfAbsent(t, () => {});
      if (req.method == 'POST') {
        for (final r in jsonDecode(body) as List) {
          store[t]![(r['id'] ?? r['shift_id'] ?? r['business_date']).toString()] = r;
        }
        req.response.statusCode = 201;
      } else if (req.method == 'GET') {
        req.response.write(jsonEncode(req.uri.queryParameters['offset'] == '0' ? store[t]!.values.toList() : []));
      }
      await req.response.close();
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'sb_x');
    expect(await Sync.test(), startsWith('OK'));
    final before = (await Db.q('SELECT COUNT(*) n FROM items')).first['n'];
    // First successful connect on an empty server uploads the existing local data by itself.
    await Sync.run(force: true);
    expect(Sync.status.value, 'online', reason: Sync.lastError);
    expect(store['items']!.length, before, reason: 'auto first upload');
    expect(await Db.kv('initial_upload_done'), '1');
    expect(Sync.uploadNote.value, startsWith('اترفع'));
    final prev = await Sync.uploadPreview();
    expect(prev['items'], before);
    // remote-only row gets pulled
    store['items']!['remote1'] = {'id': 'remote1', 'name': 'من السحابة', 'price': 5};
    await Sync.run(force: true);
    final r = await Db.one("SELECT name FROM items WHERE id='remote1'");
    expect(r?['name'], 'من السحابة');
    // local change gets pushed
    await Db.insert('customers', {'id': 'c_t1', 'customer_name': 'x'});
    await Sync.run(force: true);
    expect(store['customers']!.containsKey('c_t1'), true);
    await srv.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
