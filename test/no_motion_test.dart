import 'dart:io';

import 'package:cafe_cashier/core.dart' show StaticBar, StaticSpinner;
import 'package:cafe_cashier/extras.dart' show luxTheme;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// The app must not animate anything. On a weak phone every animated frame is time the
// cashier waits, and a repeating controller keeps the GPU awake for as long as the screen
// is open. The scan is source-level so a new animation cannot slip in unnoticed.
const _forbidden = <String>[
  'AnimationController(',
  '.repeat(',
  'AnimatedContainer(',
  'AnimatedOpacity(',
  'AnimatedSwitcher(',
  'AnimatedScale(',
  'AnimatedSlide(',
  'AnimatedSize(',
  'AnimatedAlign(',
  'AnimatedPadding(',
  'AnimatedPositioned(',
  'AnimatedCrossFade(',
  'AnimatedDefaultTextStyle(',
  'AnimatedBuilder(',
  'TweenAnimationBuilder<',
  'CircularProgressIndicator(',
  'LinearProgressIndicator(',
  'RefreshIndicator(',
  'AnimatedList(',
  'FadeTransition(',
  'SlideTransition(',
  'ScaleTransition(',
  'RotationTransition(',
  'PageRouteBuilder(',
  'showDialog(',
  'Lottie',
  'Shimmer',
  'Curves.',
  'Hero(',
];

void main() {
  test('no file in lib/ animates anything', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        for (final bad in _forbidden) {
          if (code.contains(bad)) hits.add('${f.path}:${i + 1}  $bad');
        }
      }
    }
    expect(hits, isEmpty, reason: 'animation found in the app:\n${hits.join('\n')}');
  });

  testWidgets('the static spinner and bar never ask for another frame', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: StaticSpinner(size: 22)))));
    await t.pump(const Duration(seconds: 1));
    expect(t.binding.hasScheduledFrame, isFalse, reason: 'a stand-in that ticks is the same problem as a spinner');
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: StaticBar(value: .5)))));
    await t.pump(const Duration(seconds: 1));
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  test('screens open with no transition and taps make no ripple', () {
    final th = luxTheme();
    expect(th.splashFactory, NoSplash.splashFactory);
    final b = th.pageTransitionsTheme.builders[TargetPlatform.android];
    expect(b, isNotNull, reason: 'every platform needs the instant builder');
    expect(b, isNot(isA<ZoomPageTransitionsBuilder>()));
    expect(b, isNot(isA<CupertinoPageTransitionsBuilder>()));
    expect(th.pageTransitionsTheme.builders[TargetPlatform.iOS], isNotNull);
  });
}
