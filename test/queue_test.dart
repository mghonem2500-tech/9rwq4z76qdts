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
  test('queue dedupe, collapse of bloated queue, stuck table does not block others', () async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    // The public build ships no seed database, so the schema is built here and a few
    // rows are added: the test must not depend on assets/cafe.db having content.
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    for (var i = 0; i < 5; i++) {
      await Db.insert('items', {'id': 'it$i', 'name': 'Item $i', 'price': i});
    }
    // a shift row, so the server's refusal below is exercised on a real table
    await Db.insert('shifts', {
      'shift_id': 'SH_Q1',
      'cashier_name': 'test',
      'start_time': ts(DateTime.now()),
      'status': 'closed',
      'start_cash': 0.0,
      'shift_type': 'cashier',
      'business_date': bizDate(),
    }, idCol: 'shift_id');
    await Db.d.rawDelete('DELETE FROM sync_queue');
    await Db.d.execute('DROP TABLE IF EXISTS sync_queue');
    await Db.d.execute('CREATE TABLE sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    final items = (await Db.q('SELECT COUNT(*) n FROM items')).first['n'] as int;
    // old bloated queue: every item twice + 3 finished
    for (var k = 0; k < 2; k++) {
      await Db.d.execute("INSERT INTO sync_queue (tbl,row_id,op,created_at,done) SELECT 'items', id, 'upsert', 'x', 0 FROM items");
    }
    await Db.d.execute("INSERT INTO sync_queue (tbl,row_id,op,created_at,done) VALUES ('items','zz','upsert','x',1)");
    await Db.migrate(Db.d);
    expect((await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'], items);
    expect((await Db.q('SELECT COUNT(*) n FROM items')).first['n'], items, reason: 'no data lost');
    // re-queue everything again: no growth
    await Sync.queueAll(run_: false);
    await Sync.queueAll(run_: false);
    final n1 = (await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'] as int;
    await Sync.queueAll(run_: false);
    expect((await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'], n1);
    // server: shifts always 400, everything else ok
    final store = <String, int>{};
    var failExpenses = false;
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((req) async {
      final t = req.uri.pathSegments.last;
      final body = await utf8.decoder.bind(req).join();
      if (req.method == 'POST') {
        if (t == 'expenses' && failExpenses) {
          req.response.statusCode = 500;
          req.response.write('{"message":"boom"}');
        } else if (t == 'shifts') {
          req.response.statusCode = 400;
          req.response.write('{"code":"22P02","message":"invalid input syntax for type bigint"}');
        } else {
          store[t] = (store[t] ?? 0) + (jsonDecode(body) as List).length;
          req.response.statusCode = 201;
        }
      } else {
        req.response.write('[]');
      }
      await req.response.close();
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'sb_x');
    await Db.setKv('initial_upload_done', '1');
    final before = (await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'] as int;
    await Sync.run(force: true);
    expect(Sync.status.value, 'error');
    expect(Sync.failedTables.keys, contains('shifts'));
    expect(Sync.plainError(), contains('shifts'));
    expect(store['items'], items, reason: 'other tables still upload');
    // 22P02 is a refusal the server will repeat: the shifts rows are dropped instead of
    // sitting in the queue forever, so «بيانات مستنية الرفع» can never stay stuck.
    final left = (await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'] as int;
    expect(left, 0, reason: 'a refused table is dropped, not left queued forever');
    expect(left < before, true);
    expect(Sync.dropped.value, contains('shifts'));
    final log = await Db.q("SELECT * FROM activity_logs WHERE action_key='sync.dropped'");
    expect(log, isNotEmpty, reason: 'the drop leaves a line he can see');
    // a transient failure is retried a bounded number of times, then dropped too
    await Db.insert('expenses', {
      'id': 'exp_x1',
      'description': 'test',
      'amount': 5.0,
      'time': ts(DateTime.now()),
      'business_date': bizDate(),
      'cashier': 't',
      'month': 12,
      'year': '2026'
    });
    failExpenses = true;
    for (var i = 0; i < 7; i++) {
      await Sync.run(force: true);
    }
    expect((await Db.q("SELECT COUNT(*) n FROM sync_queue WHERE done=0 AND tbl='expenses'")).first['n'], 0,
        reason: 'a bounded number of retries, then the op is dropped');
    expect(Sync.dropped.value, contains('expenses'));
    await srv.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 120)));
}
