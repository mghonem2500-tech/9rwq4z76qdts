import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/assistant_ai.dart';
import 'package:cafe_cashier/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// The AI key must leave the synced settings table without ever queuing a DELETE:
// the server's key may update settings but not delete rows, and a DELETE that is
// refused on every try is what wedged the sync queue and showed
// «بيانات مستنية الرفع: 5» on his phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the AI key leaves settings without a DELETE op', () async {
    HttpOverrides.global = null;
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('cafe-key');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    addTearDown(() async {
      await Db.d.close();
      dir.deleteSync(recursive: true);
    });
    final now = ts(DateTime.now());
    await Db.insert('settings', {'key': 'ai_key', 'value': 'AIza-legacy', 'created_at': now, 'updated_at': now});
    await Db.insert('settings', {'key': 'ai_model_id', 'value': 'gemini-3.5-flash', 'created_at': now, 'updated_at': now});
    await Db.d.rawDelete('DELETE FROM sync_queue');

    expect(await AiConfig.moveOffSync(), isTrue);
    expect('${(await Db.one("SELECT value FROM settings WHERE `key`='ai_key'"))?['value']}', '',
        reason: 'the synced row is blanked, not deleted');
    expect(await Db.kv('ai_key'), 'AIza-legacy', reason: 'the key keeps working from local storage');
    expect(await Db.kv('ai_model_id'), 'gemini-3.5-flash');

    final ops = await Db.q('SELECT tbl, op FROM sync_queue WHERE done=0');
    expect(ops.where((o) => o['tbl'] == 'settings' && o['op'] == 'delete'), isEmpty,
        reason: 'a DELETE on settings is refused by the server and must never be queued');
    expect(ops.where((o) => o['tbl'] == 'settings' && o['op'] == 'upsert'), isNotEmpty,
        reason: 'the blank value travels as a normal update');

    // running again is a no-op: nothing new is queued
    await Db.d.rawDelete('DELETE FROM sync_queue');
    expect(await AiConfig.moveOffSync(), isFalse);
    expect(await Db.q('SELECT * FROM sync_queue WHERE done=0'), isEmpty);
  });
}
