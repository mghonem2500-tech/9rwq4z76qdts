import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/backup.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/home.dart';
import 'package:cafe_cashier/pages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// Export must produce a whole database file, and import must refuse anything that is
// not this app's database or that comes from a newer schema.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('export writes a whole file, import refuses newer or foreign files', () async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('cafe-backup');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    addTearDown(() async {
      try {
        await Db.d.close();
      } catch (_) {}
      dir.deleteSync(recursive: true);
    });
    await Db.insert('items', {'id': 'it1', 'name': 'قهوة', 'price': 25.0});

    final out = '${dir.path}/export.db';
    await DbBackup.copyLiveTo(out);
    expect(File(out).existsSync(), isTrue);
    expect(await DbBackup.validate(out), isNull, reason: 'a fresh export must be importable');

    // a file written by a newer app version is refused, not silently migrated down
    final newer = '${dir.path}/newer.db';
    File(out).copySync(newer);
    final probe = await databaseFactory.openDatabase(newer);
    await probe.execute('PRAGMA user_version = ${Db.schemaVersion + 1}');
    await probe.close();
    expect(await DbBackup.validate(newer), contains('أحدث'));

    // a random file is refused
    final junk = '${dir.path}/junk.db';
    File(junk).writeAsStringSync('definitely not a database');
    expect(await DbBackup.validate(junk), isNotNull);

    // importing the good copy over the live database works and keeps the row
    expect(await DbBackup.importFrom(out), isNull);
    expect((await Db.q('SELECT COUNT(*) n FROM items')).first['n'], 1);
    final backups = Directory('${dir.path}/backups');
    expect(backups.existsSync() && backups.listSync().isNotEmpty, isTrue,
        reason: 'a safety copy of the previous database is always left behind');
  });
  test('offline mode opens and closes a shift locally and queues it', () async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('cafe-offline');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    addTearDown(() async {
      await Prefs.setOffline(false);
      try {
        await Db.d.close();
      } catch (_) {}
      dir.deleteSync(recursive: true);
    });
    Session.user = {'id': 'u1', 'username': 'admin', 'display_name': 'أدمن', 'role': 'admin', 'permissions': '{"all":true}'};
    await Prefs.setOffline(true);
    expect(Prefs.offline.value, isTrue);

    final id = 'SH_OFF1';
    expect(
        await ShiftsPage.openShiftLocal({
          'shift_id': id,
          'cashier_name': 'أدمن',
          'start_time': ts(DateTime.now()),
          'status': 'open',
          'start_cash': 100.0,
          'shift_type': 'cashier',
          'business_date': bizDate(),
          'cashier_id': 'u1',
        }),
        isNull);
    expect(Session.shift, isNotNull, reason: 'the shift must be open with no network at all');
    expect('${Session.shift!['shift_id']}', id);
    expect((await Db.q("SELECT * FROM sync_queue WHERE tbl='shifts' AND done=0")), isNotEmpty,
        reason: 'the shift row is queued for the backup upload');

    // a second shift cannot be opened while one is open
    expect(
        await ShiftsPage.openShiftLocal({
          'shift_id': 'SH_OFF2',
          'cashier_name': 'أدمن',
          'start_time': ts(DateTime.now()),
          'status': 'open',
          'start_cash': 50.0,
          'shift_type': 'cashier',
          'business_date': bizDate(),
          'cashier_id': 'u1',
        }),
        isNotNull);

    expect(await ShiftsPage.closeShiftLocal({'status': 'closed', 'end_time': ts(DateTime.now()), 'end_cash_expected': 100.0}), isNull);
    expect(Session.shift, isNull, reason: 'closed locally, so no open shift is left');
    final row = await Db.one('SELECT * FROM shifts WHERE shift_id=?', [id]);
    expect('${row?['status']}', 'closed');
    expect('${row?['end_cash_expected']}', '100.0');
  });
}
