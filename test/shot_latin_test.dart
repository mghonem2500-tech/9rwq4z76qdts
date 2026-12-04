import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:cafe_cashier/core.dart';
import 'package:cafe_cashier/extras.dart';
import 'package:cafe_cashier/main.dart';
import 'package:cafe_cashier/assistant_ai.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync();
    databaseFactoryFfi.setDatabasesPath(dir.path);
    File('${dir.path}/cafe.db').writeAsBytesSync(File('assets/cafe.db').readAsBytesSync());
    Db.d = await databaseFactoryFfi.openDatabase('${dir.path}/cafe.db');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS app_kv (k TEXT PRIMARY KEY, v TEXT)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS sync_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, tbl TEXT, row_id TEXT, op TEXT, created_at TEXT, done INTEGER DEFAULT 0)');
    await Db.d.execute('CREATE TABLE IF NOT EXISTS activity_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, module TEXT NOT NULL, action_key TEXT NOT NULL, title TEXT NOT NULL, description TEXT, entity_type TEXT, entity_id TEXT, user_id TEXT, username TEXT, business_date TEXT, extra_json TEXT, created_at TEXT NOT NULL)');
    final u = await Db.d.rawQuery("SELECT * FROM users WHERE role='admin' LIMIT 1");
    Session.user = Map<String, Object?>.of(u.first);
  });
  testWidgets('latin fallback', (t) async {
    final lat = FontLoader('Roboto');
    lat.addFont(Future.value(ByteData.view(File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf').readAsBytesSync().buffer)));
    await lat.load();
    final ar = FontLoader('Noto');
    for (final f in ['NotoKufiArabic-Regular', 'NotoKufiArabic-Bold']) {
      ar.addFont(Future.value(ByteData.view(File('/usr/share/fonts/truetype/noto/$f.ttf').readAsBytesSync().buffer)));
    }
    await ar.load();
    final key = GlobalKey();
    t.view.physicalSize = const Size(1080, 4200);
    t.view.devicePixelRatio = 2.75;
    final base = luxTheme();
    await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
        theme: base.copyWith(textTheme: base.textTheme.apply(fontFamily: 'Noto')),
        builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
        home: const Scaffold(body: AssistantSettings()))));
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await b.toImage(pixelRatio: 1.0);
      final d = await im.toByteData(format: ui.ImageByteFormat.png);
      Directory('/tmp/shots').createSync(recursive: true);
      File('/tmp/shots/ai_latin.png').writeAsBytesSync(d!.buffer.asUint8List());
    });
  });
}
