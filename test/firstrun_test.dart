import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/main.dart' show Sync;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('empty install is built from schema.sql: all sync tables exist and are empty', () async {
    final dir = Directory.systemTemp.createTempSync('fr');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    for (final t in Sync.syncTables) {
      final r = await Db.d.rawQuery('SELECT COUNT(*) n FROM "$t"');
      expect(r.first['n'], 0, reason: t);
    }
    expect(await Sync.localIsEmpty(), true);
    expect(((await Db.d.rawQuery('PRAGMA user_version')).first.values.first), Db.schemaVersion);
  });

  test('first download refuses when the phone already has data (never overwrites)', () async {
    await Db.d.insert('expenses', {'id': 'x1', 'description': 'local', 'amount': 5});
    expect(await Sync.localIsEmpty(), false);
    final r = await Sync.firstDownload();
    expect(r, isNotNull);
    expect((await Db.d.rawQuery("SELECT description FROM expenses WHERE id='x1'")).first['description'], 'local');
  });

  test('schema.sql has no data statements', () {
    final s = File('assets/schema.sql').readAsStringSync().toUpperCase();
    expect(s.contains('INSERT INTO'), false);
  });
}
