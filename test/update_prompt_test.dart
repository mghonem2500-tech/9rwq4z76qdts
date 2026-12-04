import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cafe_cashier/update_prompt.dart';
import 'package:cafe_cashier/updater.dart';

void main() {
  testWidgets('update card is centered with the تحديث الآن button', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: UpdateNowCard(info: UpdateInfo(22, 'v22', 'https://x/a.apk', 5, '')))));
    expect(find.text('تحديث الآن'), findsOneWidget);
    final c = t.getCenter(find.byKey(const Key('update_now_button')));
    final s = t.getSize(find.byType(Scaffold));
    expect((c.dx - s.width / 2).abs() < 2, true);
    expect((c.dy - s.height / 2).abs() < s.height * 0.25, true);
    expect(find.text('بعدين'), findsOneWidget);
  });
}
