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
  test('server already has business data: no old rows are pushed over it', () async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.migrate(Db.d);
    var posts = 0;
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((req) async {
      await utf8.decoder.bind(req).join();
      if (req.method == 'POST') {
        posts++;
        req.response.statusCode = 201;
      } else {
        final t = req.uri.pathSegments.last;
        req.response.write(jsonEncode(req.uri.queryParameters['offset'] == '0' && t == 'items' ? [{'id': 'r1', 'name': 'server'}] : []));
      }
      await req.response.close();
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'sb_x');
    await Sync.run(force: true);
    expect(await Db.kv('initial_upload_done'), 'server_had_data');
    expect(posts, 0);
    await srv.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
