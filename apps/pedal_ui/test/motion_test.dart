import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

double _scaleOf(WidgetTester tester, Finder of) {
  final transforms = find.descendant(of: of, matching: find.byType(Transform));
  return tester.widget<Transform>(transforms.first).transform.entry(0, 0);
}

Widget _app(Widget child, {bool reduce = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  testWidgets('a press sinks on touch, springs back on release, then stops',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(AeroPress(
        key: const ValueKey('p'),
        child: TextButton(onPressed: () => taps++, child: const Text('GO')))));
    final press = find.byKey(const ValueKey('p'));
    final gesture = await tester.startGesture(tester.getCenter(press));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    // Down within a frame or two of the finger landing, not on release.
    expect(_scaleOf(tester, press), closeTo(.97, .005));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_scaleOf(tester, press), greaterThan(.97));
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, press), 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
    // It only listens: the tap still lands.
    expect(taps, 1);
  });

  testWidgets('a quick click still shows the whole press', (tester) async {
    await tester.pumpWidget(_app(const AeroPress(
        key: ValueKey('p'), child: SizedBox.square(dimension: 40))));
    final press = find.byKey(const ValueKey('p'));
    // Down and up inside one frame, like a fast mouse click.
    final gesture = await tester.startGesture(tester.getCenter(press));
    await gesture.up();
    await tester.pump();
    var deepest = 1.0;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      deepest = math.min(deepest, _scaleOf(tester, press));
    }
    expect(deepest, closeTo(.97, .003));
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, press), 1);
  });

  testWidgets('with reduce motion a press does not move', (tester) async {
    await tester.pumpWidget(_app(
        const AeroPress(key: ValueKey('p'), child: SizedBox.square(dimension: 40)),
        reduce: true));
    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('p'))));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_scaleOf(tester, find.byKey(const ValueKey('p'))), 1);
    await gesture.up();
  });

  testWidgets('a held control tracks drag steps exactly, chases jumps, '
      'and glides when untouched', (tester) async {
    var position = .2;
    late StateSetter set;
    double drawn = -1;
    await tester.pumpWidget(_app(StatefulBuilder(builder: (context, setter) {
      set = setter;
      return AeroGrip(
          key: const ValueKey('k'),
          position: position,
          builder: (context, p, lift) {
            drawn = p;
            return const SizedBox.square(dimension: 60);
          });
    })));
    final gesture = await tester
        .startGesture(tester.getCenter(find.byKey(const ValueKey('k'))));
    // Small drag steps: shown at once.
    set(() => position = .23);
    await tester.pump();
    expect(drawn, .23);
    set(() => position = .25);
    await tester.pump();
    expect(drawn, .25);
    // A jump (a click along a track): chases it quickly, then lands.
    set(() => position = .8);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(drawn, inExclusiveRange(.25, .8));
    await tester.pump(const Duration(milliseconds: 400));
    expect(drawn, closeTo(.8, .001));
    await gesture.up();
    await tester.pumpAndSettle();
    // Untouched (a preset loads): glides there.
    set(() => position = .1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(drawn, inExclusiveRange(.1, .8));
    await tester.pumpAndSettle();
    expect(drawn, closeTo(.1, .001));
  });

  testWidgets('an LED blooms when it lights, then holds steady', (tester) async {
    var on = false;
    late StateSetter set;
    await tester.pumpWidget(_app(StatefulBuilder(builder: (context, setter) {
      set = setter;
      return AeroLed(
          on: on, color: Colors.green, offColor: Colors.grey, size: 10);
    })));
    set(() => on = true);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
