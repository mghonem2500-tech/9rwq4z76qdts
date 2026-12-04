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
  test('compare with server: matching -> nothing; missing rows -> only those queued', () async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.migrate(Db.d);
    await Db.d.execute('DELETE FROM sync_queue');
    final skip = <String>{};
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((req) async {
      final t = req.uri.pathSegments.last;
      final pk = req.uri.queryParameters['select'] ?? 'id';
      final off = int.parse(req.uri.queryParameters['offset'] ?? '0');
      final rows = await Db.q('SELECT "$pk" AS k FROM "$t"');
      var ids = [for (final r in rows) r['k']];
      if (t == 'items') ids = ids.where((e) => !skip.contains('$e')).toList();
      final page = ids.skip(off).take(1000).map((e) => {pk: e}).toList();
      req.response.write(jsonEncode(page));
      await req.response.close();
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'sb_x');
    expect(await Sync.missingOnServer(), isEmpty);
    final two = [for (final r in await Db.q('SELECT id FROM items LIMIT 2')) '${r['id']}'];
    skip.addAll(two);
    final miss = await Sync.missingOnServer();
    expect(miss.keys.toList(), ['items']);
    expect(miss['items']!.toSet(), two.toSet());
    expect(await Sync.queueRows(miss), 2);
    expect((await Db.q('SELECT COUNT(*) n FROM sync_queue WHERE done=0')).first['n'], 2);
    await srv.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
