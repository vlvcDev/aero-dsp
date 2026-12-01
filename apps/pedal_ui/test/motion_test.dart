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

  testWidgets('a knob tracks a held drag exactly and glides otherwise',
      (tester) async {
    var position = .2;
    late StateSetter set;
    double drawn = -1;
    await tester.pumpWidget(_app(StatefulBuilder(builder: (context, setter) {
      set = setter;
      return AeroKnob(
          key: const ValueKey('k'),
          position: position,
          builder: (context, p, lift) {
            drawn = p;
            return const SizedBox.square(dimension: 60);
          });
    })));
    // Held: every change shows at once.
    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('k'))));
    set(() => position = .7);
    await tester.pump();
    expect(drawn, .7);
    await gesture.up();
    await tester.pumpAndSettle();
    // Not held (a preset loads): it glides there.
    set(() => position = .1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(drawn, inExclusiveRange(.1, .7));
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
