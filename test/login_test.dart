import 'package:flutter_test/flutter_test.dart';
import 'package:cafe_cashier/main.dart';
void main() {
  testWidgets('login renders', (t) async {
    await t.pumpWidget(const CafeApp());
    await t.pump();
    expect(find.text('دخول'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
