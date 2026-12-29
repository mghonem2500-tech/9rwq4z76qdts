import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'initial pull, incremental pagination, cursor fallback, tombstones and shift conflict',
      () async {
    HttpOverrides.global = null;
    open.overrideFor(
        OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('cafe-sync');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(
        path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    addTearDown(() async {
      await Db.d.close();
      dir.deleteSync(recursive: true);
    });
    final read = <(String, Map<String, String>)>[];
    final now = DateTime.now().toUtc();
    final old = now.subtract(const Duration(days: 4)).toIso8601String();
    final recent = now.subtract(const Duration(seconds: 1)).toIso8601String();
    final store = <String, List<Map<String, Object?>>>{
      'items': [
        for (var i = 0; i < 3; i++)
          {'id': 'item$i', 'name': 'Item $i', 'price': i, 'updated_at': old}
      ],
      'users': [
        {
          'id': 'u1',
          'username': 'admin',
          'password': 'fixture-only',
          'role': 'admin',
          'updated_at': old
        }
      ],
    };
    final requests = <String>[];
    var failTomb = false;
    var failFirstPull = true;
    final srv = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => srv.close(force: true));
    srv.listen((req) async {
      final table = req.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final q = req.uri.queryParameters;
      final payload = await utf8.decoder.bind(req).join();
      final res = req.response;
      requests.add('${req.method} $table');
      res.headers.set('date', HttpDate.format(now));
      final all = store.putIfAbsent(table, () => []);
      final pk = table == 'shifts' ? 'shift_id' : 'id';
      if (req.method == 'GET') {
        read.add((table, q));
        if (failFirstPull && table == 'units' && q.containsKey('order')) {
          res.statusCode = 503;
          res.write('{}');
          await res.close();
          return;
        }
        final order =
            q['order']?.split(',').map((v) => v.split('.').first).toList() ??
                [pk];
        bool matches(Map row) {
          for (final k in [pk, 'status']) {
            final f = q[k];
            if (f != null &&
                f.startsWith('eq.') &&
                '${row[k]}' != f.substring(3)) return false;
          }
          final lower = q[order.first];
          if (lower?.startsWith('gte.') ?? false) {
            if (DateTime.parse('${row[order.first]}')
                .isBefore(DateTime.parse(lower!.substring(4)))) return false;
          }
          final last = q['or'];
          if (last != null) {
            final vals = RegExp(r'\.gt\."([^\"]+)"')
                .allMatches(last)
                .map((m) => m.group(1)!)
                .toList();
            for (var i = 0; i < vals.length; i++) {
              final c = '${row[order[i]]}'.compareTo(vals[i]);
              if (c != 0) return c > 0;
            }
            return false;
          }
          return true;
        }

        final rows = all.where(matches).toList();
        rows.sort((a, b) {
          for (final k in order) {
            final c = '${a[k]}'.compareTo('${b[k]}');
            if (c != 0) return c;
          }
          return 0;
        });
        res.write(jsonEncode(rows
            .take(2)
            .toList())); // force pages the size of the mock server limit
      } else if (req.method == 'DELETE') {
        all.removeWhere((r) => 'eq.${r[pk]}' == q[pk]);
        res.statusCode = 204;
      } else if (table == 'tombstones' && failTomb) {
        res.statusCode = 500;
        res.write('{}');
      } else if (req.method == 'POST' &&
          table == 'shifts' &&
          all.any((r) => r['status'] == 'open')) {
        res.statusCode = 409;
        res.write(jsonEncode({
          'code': '23505',
          'message':
              'duplicate key value violates unique constraint "shifts_one_open_idx"'
        }));
      } else {
        final decoded = jsonDecode(payload);
        final rows = decoded is List ? decoded : [decoded];
        for (final row in rows) {
          final m = Map<String, Object?>.from(row as Map);
          if (table != 'tombstones') m['updated_at'] = recent;
          all.removeWhere((r) => table == 'tombstones'
              ? r['tbl'] == m['tbl'] && r['row_id'] == m['row_id']
              : r[pk] == m[pk]);
          all.add(m);
        }
        res.statusCode = 201;
      }
      await res.close();
    });
    final base = 'http://127.0.0.1:${srv.port}';
    await Db.setKv('supabase_url', base);
    await Db.setKv('supabase_key', 'mock_key');
    expect(await Sync.localIsEmpty(), isTrue);
    expect(await Sync.firstDownload(), isNotNull);
    expect(await Db.kv('initial_download_done'), isNull);
    failFirstPull = false;
    final progress = <PullProgress>[];
    void observe() {
      if (Sync.pullProgress.value case final p?) progress.add(p);
    }

    Sync.pullProgress.addListener(observe);
    int? finalRows;
    expect(
        await Sync.firstDownload(expected: 4, onComplete: (n) => finalRows = n),
        isNull);
    Sync.pullProgress.removeListener(observe);
    expect(finalRows, 4, reason: 'resumed rows count once');
    expect(progress.map((p) => p.expected), everyElement(4));
    expect(progress.first.loaded, 4, reason: 'resume from rows already stored');
    expect(progress.last.table, 'tombstones');
    expect(Sync.pullProgress.value, isNull);
    expect(const PullProgress('items', 11, 10).remaining, 0);

    expect((await Db.q('SELECT id FROM items')).length, 3);
    read.clear();
    store['items']!.last = {
      'id': 'item2',
      'name': 'Only changed item',
      'price': 8,
      'updated_at': recent
    };
    await Sync.run(force: true);
    expect((await Db.one("SELECT price FROM items WHERE id='item2'"))?['price'],
        8);
    expect(
        read
            .where((r) => r.$1 == 'items' && r.$2.containsKey('order'))
            .first
            .$2['updated_at'],
        startsWith('gte.'));
    await Db.setKv('sync_v101:$base:items', 'broken');
    read.clear();
    await Sync.run(force: true);
    expect(
        read
            .where((r) => r.$1 == 'items' && r.$2.containsKey('order'))
            .first
            .$2['updated_at'],
        isNull);
    await Db.update('items', {'name': 'Pending edit'}, 'id=?', ['item0']);
    store['items']!
        .removeWhere((r) => r['id'] == 'item0' || r['id'] == 'item1');
    store['tombstones'] = [
      for (final id in ['item0', 'item1', 'item2'])
        {'tbl': 'items', 'row_id': id, 'at': recent}
    ];
    await Sync.run(force: true);
    expect((await Db.one("SELECT name FROM items WHERE id='item0'"))?['name'],
        'Pending edit');
    expect(store['items']!.firstWhere((r) => r['id'] == 'item0')['name'],
        'Pending edit');
    expect(await Db.one("SELECT id FROM items WHERE id='item1'"), isNull);
    expect(await Db.one("SELECT id FROM items WHERE id='item2'"), isNotNull,
        reason: 'an old tombstone cannot delete a live row');
    await Db.delete('items', 'id=?', ['item2']);
    failTomb = true;
    await Sync.run(force: true);
    expect(
        await Db.one(
            "SELECT 1 FROM sync_queue WHERE tbl='items' AND row_id='item2' AND done=0"),
        isNotNull);
    failTomb = false;
    await Sync.run(force: true);
    expect(
        await Db.one(
            "SELECT 1 FROM sync_queue WHERE tbl='items' AND row_id='item2' AND done=0"),
        isNull);
    store['shifts'] = [
      {
        'shift_id': 'remote',
        'cashier_name': 'Other phone',
        'status': 'open',
        'updated_at': recent
      }
    ];
    final rejection = await Sync.changeShift(
        {'shift_id': 'ours', 'status': 'open'},
        opening: true);
    expect(rejection, contains('Other phone'));
    expect((await Session.loadShift())?['shift_id'], 'remote');
    expect(await Db.one("SELECT 1 FROM shifts WHERE shift_id='ours'"), isNull);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
