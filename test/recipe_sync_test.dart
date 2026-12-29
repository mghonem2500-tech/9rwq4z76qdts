import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/main.dart';
import 'package:cafe_cashier/tables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('checkout and in-place repair queue and deliver the right rows',
      () async {
    HttpOverrides.global = null;
    open.overrideFor(
        OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() async {
      await Db.d.close();
      dir.deleteSync(recursive: true);
    });
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(
        path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    final store = <String, List<Map<String, Object?>>>{};
    final sent = <String, int>{};
    final srv = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => srv.close(force: true));
    srv.listen((req) async {
      try {
        final t = req.uri.pathSegments.where((x) => x.isNotEmpty).last;
        final q = req.uri.queryParameters;
        final rows = store.putIfAbsent(t, () => []);
        final res = req.response;
        res.headers.set('date', HttpDate.format(DateTime.now()));
        final method = req.method;
        final text = await utf8.decoder.bind(req).join();
        bool match(Map r) =>
            q.entries.every((e) =>
                !e.value.startsWith('eq.') ||
                '${r[e.key]}' == e.value.substring(3)) &&
            (!q.containsKey('or')) &&
            (!q.containsKey('id') ||
                !q['id']!.startsWith('gt.') ||
                (r['id'] is int &&
                    (r['id'] as int) > int.parse(q['id']!.substring(3))));
        if (method == 'GET') {
          final out = rows.where(match).toList();
          if (q['order'] == 'id.asc' && t == 'daily_consumption')
            out.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
          res.write(jsonEncode(out));
        }
        if (method == 'DELETE') {
          rows.removeWhere(match);
          res.statusCode = 204;
        }
        if (method == 'POST' || method == 'PATCH') {
          final data = jsonDecode(text);
          final mods = <Map<String, Object?>>[];
          for (final raw in (data is List ? data : [data])) {
            final row = Map<String, Object?>.from(raw as Map);
            if (method == 'PATCH' && !rows.any(match)) continue;
            row['updated_at'] = DateTime.now().toUtc().toIso8601String();
            rows.removeWhere((r) => r['id'] == row['id']);
            rows.add(row);
            mods.add(row);
            sent[t] = (sent[t] ?? 0) + 1;
          }
          res.statusCode = method == 'POST' ? 201 : 200;
          res.write(jsonEncode(mods));
        }
        await res.close();
      } catch (_) {
        await req.response.close();
      }
    });
    await Db.setKv('supabase_url', 'http://127.0.0.1:${srv.port}');
    await Db.setKv('supabase_key', 'fake');
    await Db.setKv('initial_upload_done', 'downloaded');
    final day = bizDate();
    final legacyDay = '2026-12-01';
    await Db.d.insert('daily_consumption', {
      'date': legacyDay,
      'material': 'old ingredient',
      'total': 2.75,
      'month': 12,
      'year': 2026,
      'updated_at': 'old-stamp'
    });
    final before =
        await Db.one('SELECT rowid, * FROM daily_consumption WHERE id IS NULL');
    await Db.insert('items', {
      'id': 'drink',
      'name': 'Drink',
      'raw_materials': '[{"material":"Water","quantity":1.5}]'
    });
    await Db.d
        .insert('inventory', {'id': 'water', 'name': 'Water', 'stock': 10.0});
    await Db.d.insert('tables_config',
        {'id': 't1', 'name': 'Table', 'customer_name': 'Customer'});
    final order = <String, Object?>{
      'id': 'o1',
      'table_id': 't1',
      'item_name': 'Drink',
      'price': 4,
      'quantity': 2,
      'order_time': ts(DateTime.now())
    };
    await Db.d.insert('orders', order);
    expect(await closeTable('t1', 'Table', 'cash', [order], null), isNull);
    final daily =
        await Db.one('SELECT * FROM daily_consumption WHERE date=?', [day]);
    expect(daily?['id'], Db.dailyId(day, 'Water'));
    expect(daily?['total'], 3.0);
    expect(
        (await Db.one(
            "SELECT stock FROM inventory WHERE id='water'"))?['stock'],
        7.0);
    final queued = await Db.q('SELECT tbl,row_id FROM sync_queue WHERE done=0');
    expect(
        queued,
        contains(
            equals({'tbl': 'daily_consumption', 'row_id': '${daily?['id']}'})));
    expect(queued, contains(equals({'tbl': 'inventory', 'row_id': 'water'})));
    expect(queued, contains(equals({'tbl': 'tables_config', 'row_id': 't1'})));
    await Sync.run(force: true);
    expect(Sync.status.value, 'online', reason: Sync.lastError);
    expect(store['inventory']!.single['stock'], 7.0);
    expect(
        store['daily_consumption']!
            .singleWhere((r) => r['date'] == day)['total'],
        3.0);
    expect(
        store['daily_consumption']!
            .singleWhere((r) => r['date'] == legacyDay)['total'],
        2.75);
    final repaired = await Db.one(
        'SELECT rowid,* FROM daily_consumption WHERE date=?', [legacyDay]);
    expect(
        {...repaired!, 'id': null, 'updated_at': before?['updated_at']}, before,
        reason: 'in-place repair retained rowid, date, total and other fields');
    expect(repaired['id'], Db.dailyId(legacyDay, 'old ingredient'));
    final n = sent['daily_consumption'];
    await Sync.run(force: true);
    expect(sent['daily_consumption'], n,
        reason: 'no duplicate queue or push on second run');
    expect(
        (await Db.q(
                'SELECT * FROM daily_consumption WHERE date=?', [legacyDay]))
            .length,
        1);
    expect(await Sync.missingOnServer(), isEmpty);
    store['daily_consumption']!
        .add({...store['daily_consumption']!.first, 'id': 8888});
    await expectLater(Sync.missingOnServer(), throwsStateError);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
