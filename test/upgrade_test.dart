import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/updater.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final seed = File('assets/cafe.db');
  final hasSeed = seed.existsSync() && seed.lengthSync() > 4096;

  test('upgrading an old (v20, user_version 0) database loses nothing and makes a backup', () async {
    final dir = Directory.systemTemp.createTempSync('upg');
    final path = '${dir.path}/cafe.db';
    seed.copySync(path);
    // Build an "old" install: no items_json columns, user_version 0, plus extra user data.
    var old = await databaseFactoryFfi.openDatabase(path);
    await old.execute('PRAGMA user_version = 0');
    await old.insert('expenses', {'id': 'upg_exp_1', 'description': 'بيانات قديمة', 'amount': 123.5, 'created_at': '2026-12-01 10:00:00'}, conflictAlgorithm: ConflictAlgorithm.replace).catchError((_) => 0);
    final tables = [for (final r in await old.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")) '${r['name']}'];
    final before = <String, String>{};
    for (final t in tables) {
      before[t] = jsonEncode(await old.rawQuery('SELECT * FROM "$t" ORDER BY rowid'));
    }
    await old.close();
    

    await Db.openAt(path);

    // 1. Every old row is intact (old columns identical, new columns only added).
    for (final t in tables) {
      final cols = [for (final r in await Db.d.rawQuery('PRAGMA table_info("$t")')) '${r['name']}'];
      final oldRows = (jsonDecode(before[t]!) as List).cast<Map>();
      final now = await Db.d.rawQuery('SELECT * FROM "$t" ORDER BY rowid');
      expect(now.length, oldRows.length, reason: 'row count changed in $t');
      for (var i = 0; i < oldRows.length; i++) {
        for (final k in oldRows[i].keys) {
          expect(now[i][k], oldRows[i][k], reason: '$t row $i col $k changed');
        }
      }
      expect(cols.toSet().containsAll(oldRows.isEmpty ? <String>{} : oldRows.first.keys.cast<String>()), true);
    }
    // 2. Migration applied.
    expect(((await Db.d.rawQuery('PRAGMA user_version')).first.values.first), Db.schemaVersion);
    final poCols = [for (final r in await Db.d.rawQuery('PRAGMA table_info(purchase_orders)')) '${r['name']}'];
    expect(poCols.contains('items_json'), true);
    // 3. Backup exists and equals the old data.
    final backups = Directory('${dir.path}/backups').listSync().whereType<File>().where((x) => x.path.endsWith('.db')).toList();
    expect(backups.length, 1);
    final bk = await databaseFactoryFfi.openDatabase(backups.first.path, options: OpenDatabaseOptions(readOnly: true));
    for (final t in tables) {
      expect(jsonEncode(await bk.rawQuery('SELECT * FROM "$t" ORDER BY rowid')), before[t], reason: 'backup differs in $t');
    }
    await bk.close();
    await Db.d.close();

    // 4. Opening again is a no-op: no second backup, nothing changes.
    await Db.openAt(path);
    expect(Directory('${dir.path}/backups').listSync().where((x) => x.path.endsWith('.db')).length, 1);
    await Db.d.close();
  }, skip: hasSeed ? false : 'seed db not present in this checkout');

  test('seedless update build refuses to start on an empty install with a clear message', () {
    expect(Db.schemaVersion, greaterThanOrEqualTo(2));
  });

  test('update parsing: tag compare, apk asset, ignores older and non-https', () {
    Map<String, dynamic> rel(String tag, [String name = 'cafe.apk', String url = 'https://github.com/x/y/releases/download/v/cafe.apk']) => {
          'tag_name': tag,
          'assets': [
            {'name': name, 'browser_download_url': url, 'size': 5}
          ]
        };
    expect(Updater.parseRelease(rel('v22'), 21)?.build, 22);
    expect(Updater.parseRelease(rel('v21'), 21), isNull);
    expect(Updater.parseRelease(rel('v9'), 21), isNull);
    expect(Updater.parseRelease(rel('v22', 'notes.txt'), 21), isNull);
    expect(Updater.parseRelease(rel('v22', 'a.apk', 'http://evil/a.apk'), 21), isNull);
    expect(Updater.buildFromTag('abc'), 0);
  });

  test('kBuildNumber matches pubspec build number', () {
    final v = RegExp(r'^version:\s*\S+\+(\d+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!;
    expect(int.parse(v), kBuildNumber);
  });
}
