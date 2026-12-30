import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:typed_data';

import 'package:cafe_cashier/agent_inspector.dart';
import 'package:cafe_cashier/agent_tools.dart';
import 'package:cafe_cashier/assistant.dart';
import 'package:cafe_cashier/assistant_ai.dart' show Voice;
import 'package:cafe_cashier/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

/// Renders the real القهوجي widgets so the layout can be looked at without a phone.
/// This is the actual widget tree drawn by the Flutter engine with a real Arabic-capable
/// font loaded in place of the test font - it is a render, not a device screenshot, and it
/// is labelled that way wherever it is shared.
///
/// Run with: flutter test test/screenshots_test.dart --update-goldens
/// The PNGs land in test/goldens/.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  Future<void> loadIcons() async {
    final root = Platform.environment['FLUTTER_ROOT'] ?? '';
    final candidates = [
      if (root.isNotEmpty) '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      '/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    ];
    for (final p in candidates) {
      final f = File(p);
      if (!f.existsSync()) continue;
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(Uint8List.fromList(f.readAsBytesSync()))));
      await loader.load();
      return;
    }
  }

  Future<void> loadArabicFont() async {
    const candidates = [
      '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
      '/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf',
      '/usr/share/fonts/truetype/freefont/FreeSans.ttf',
    ];
    for (final p in candidates) {
      final f = File(p);
      if (!f.existsSync()) continue;
      final bytes = f.readAsBytesSync();
      final loader = FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(Uint8List.fromList(bytes))));
      await loader.load();
      return;
    }
  }

  setUpAll(() async {
    await loadArabicFont();
    await loadIcons();
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    Voice.disabled = true;
    dir = Directory.systemTemp.createTempSync('cafe-shots');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
    for (var i = 1; i <= 20; i++) {
      await Db.insert('tables_config', {
        'id': 'table$i',
        'name': 'ترابيزة $i',
        'type': 'regular',
        'status': 'active',
        'customer_name': '',
        'sort_order': '$i',
        'section': 'main',
        'capacity': 4,
        'is_active': 1,
      });
    }
    for (final it in [('قهوة', 25.0), ('شاي', 15.0), ('شيشة فواكه', 90.0)]) {
      await Db.insert('items', {'id': 'it_${it.$1}', 'name': it.$1, 'price': it.$2});
    }
    await Db.insert('shifts', {
      'shift_id': 'SH_SHOT',
      'cashier_name': 'محمد',
      'start_time': ts(DateTime.now()),
      'status': 'open',
      'start_cash': 500.0,
      'shift_type': 'cashier',
      'business_date': bizDate(),
      'cashier_id': 'u1',
    }, idCol: 'shift_id');
    await Session.loadShift();
    Session.user = {
      'id': 'u1',
      'username': 'mohamed',
      'display_name': 'محمد',
      'role': 'admin',
      'permissions': '{"all":true}',
    };
  });

  Widget frame(Widget child) => MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        theme: ThemeData.dark(useMaterial3: true),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(backgroundColor: const Color(0xFF120C08), body: child),
        ),
      );

  testWidgets('chat sheet', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(frame(AssistantSheet(demo: [
      {'text': 'افتح تربيزة ٣ وخلي اسمها الكابتن وضيف عليها ٢ قهوة', 'mine': true},
      {'text': 'هفتح ترابيزة ٣ باسم الكابتن وأحط ٢ قهوة بإجمالي 50 ج. أأكد؟', 'actions': true},
      {'text': 'تمام يا معلمي، ترابيزة ٣ بقت باسم الكابتن، الحساب 50 ج.', 'mine': false},
      {'text': 'شفت ٢ أداة', 'mine': false},
    ])));
    await t.pump(const Duration(milliseconds: 500));
    await t.pump(const Duration(milliseconds: 500));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/chat_sheet.png'));
  });

  testWidgets('inspector sheet', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final turn = AgentTurn('افتح تربيزة ٣ وخلي اسمها الكابتن وضيف عليها ٢ قهوة', 'طلب على ترابيزة ٣ باسم الكابتن');
    turn.steps.add(AgentStep(
      'set_customer',
      'اسم العميل',
      {'table': 'table3', 'name': 'الكابتن'},
      const AgentResult(true, 'ترابيزة 3 بقت باسم الكابتن.'),
      42,
      'view_pos',
      true,
    ));
    turn.steps.add(AgentStep(
      'add_items',
      'إضافة طلب',
      {
        'table': 'table3',
        'lines': [
          {'item': 'قهوة', 'qty': 2}
        ]
      },
      const AgentResult(true, 'اتضاف ٢ قهوة على ترابيزة 3 بإجمالي 50 ج.'),
      118,
      'view_pos',
      true,
    ));
    turn.steps.add(AgentStep(
      'pay_salary',
      'صرف راتب',
      {'employee': 'أحمد'},
      AgentResult.fail(AgentTools.denial(AgentTools.byName('pay_salary')!)),
      3,
      'add_salaries',
      false,
    ));
    await t.pumpWidget(frame(AgentInspectorSheet(turn: turn)));
    await t.pump(const Duration(milliseconds: 400));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/inspector_sheet.png'));
  });
}
