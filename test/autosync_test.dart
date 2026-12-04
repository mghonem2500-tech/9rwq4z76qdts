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
  test('a write is pushed by itself, a burst makes few pushes, and it resumes after the server comes back', () async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.migrate(Db.d);
    var posts = 0;
    var up = true;
    final got = <String>{};
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((req) async {
      final t = req.uri.pathSegments.last;
      final body = await utf8.decoder.bind(req).join();
      if (!up) {
        req.response.statusCode = 503;
      } else if (req.method == 'POST') {
        posts++;
        for (final r in jsonDecode(body) as List) {
          got.add('$t/${r['id']}');
        }
        req.response.statusCode = 201;
      } else {
        req.response.write('[]');
      }
      await req.response.close();
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'sb_x');
    await Db.setKv('initial_upload_done', '1');
    await Db.d.execute('DELETE FROM sync_queue');
    Sync.start();
    await Future.delayed(const Duration(seconds: 3));
    for (var i = 0; i < 5; i++) {
      await Db.insert('customers', {'id': 'burst$i', 'customer_name': 'x'});
    }
    await Future.delayed(const Duration(seconds: 6));
    expect(got.where((e) => e.startsWith('customers/burst')).length, 5, reason: Sync.lastError);
    expect(posts <= 3, true, reason: 'burst of 5 writes should not make 5 pushes, got $posts');
    // server down: write stays queued, app keeps working
    up = false;
    await Db.insert('customers', {'id': 'off1', 'customer_name': 'y'});
    await Future.delayed(const Duration(seconds: 5));
    expect(got.contains('customers/off1'), false);
    expect((await Db.q("SELECT COUNT(*) n FROM sync_queue WHERE done=0 AND row_id='off1'")).first['n'], 1);
    // back up: resumes with no tap
    up = true;
    await Future.delayed(const Duration(seconds: 75));
    expect(got.contains('customers/off1'), true, reason: 'resumes automatically');
    await srv.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 150)));
}
