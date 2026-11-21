import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Widget _host(Widget child, {double w = 90, double h = 300}) => MaterialApp(
      home: Scaffold(
        body: Center(child: SizedBox(width: w, height: h, child: child)),
      ),
    );

Widget _fader(List<double> live, List<double> ended, {double value = -20}) =>
    debugDeckFader(
      key: 'gain',
      label: 'GAIN',
      min: -40,
      max: 12,
      divisions: 104,
      unit: 'dB',
      value: value,
      onChanged: live.add,
      onChangeEnd: ended.add,
    );

Widget _blend(String key, List<double> live, List<double> ended) =>
    debugDeckBlend(
      key: key,
      label: 'MIX',
      min: 0,
      max: 1,
      divisions: 100,
      unit: '%',
      percent: true,
      value: .5,
      onChanged: live.add,
      onChangeEnd: ended.add,
    );

void main() {
  testWidgets('fader drag up increases and ends once', (tester) async {
    final live = <double>[], ended = <double>[];
    await tester.pumpWidget(_host(_fader(live, ended)));
    final finder = find.byKey(const ValueKey('deck-fader-gain'));
    final top = tester.getTopLeft(finder);
    final size = tester.getSize(finder);
    // Cap for -20 dB sits ~62% down; start there and drag up.
    final start = top + Offset(size.width / 2, size.height * .6);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, -60));
    await gesture.moveBy(const Offset(0, -20));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(live, isNotEmpty);
    expect(live.last, greaterThan(-20));
    expect(ended.length, 1);
    expect(ended.single, live.last);
  });

  testWidgets('fader click jumps', (tester) async {
    final live = <double>[], ended = <double>[];
    await tester.pumpWidget(_host(_fader(live, ended)));
    final finder = find.byKey(const ValueKey('deck-fader-gain'));
    await tester.tapAt(tester.getTopLeft(finder) + const Offset(45, 2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(live.last, closeTo(12, .6));
    expect(ended.length, 1);
  });

  testWidgets('fader double-click resets to 0', (tester) async {
    final live = <double>[], ended = <double>[];
    await tester.pumpWidget(_host(_fader(live, ended)));
    final at = tester.getCenter(find.byKey(const ValueKey('deck-fader-gain')));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 500));
    expect(live.last, 0);
    expect(ended.last, 0);
  });

  for (final s in const [Size(60, 120), Size(90, 300)]) {
    testWidgets('fader fits ${s.width}x${s.height}', (tester) async {
      await tester.pumpWidget(_host(_fader([], []), w: s.width, h: s.height));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('blend drag right increases', (tester) async {
    final live = <double>[], ended = <double>[];
    await tester
        .pumpWidget(_host(_blend('reverb_mix', live, ended), w: 300, h: 80));
    final finder = find.byKey(const ValueKey('deck-blend-reverb_mix'));
    final gesture = await tester.startGesture(tester.getCenter(finder));
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(40, 0));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(live.last, greaterThan(.5));
    expect(ended.length, 1);
  });

  testWidgets('blend labels', (tester) async {
    await tester.pumpWidget(_host(_blend('delay_duck', [], []), w: 300, h: 80));
    expect(find.text('OFF'), findsOneWidget);
    expect(find.text('STRONG'), findsOneWidget);
    await tester.pumpWidget(_host(_blend('reverb_mix', [], []), w: 300, h: 80));
    expect(find.text('DRY'), findsOneWidget);
    expect(find.text('WET'), findsOneWidget);
  });

  testWidgets('blend stack of two fits 300x150', (tester) async {
    await tester.pumpWidget(_host(
        debugDeckBlendStack(['delay_duck', 'reverb_mix']),
        w: 300,
        h: 150));
    expect(tester.takeException(), isNull);
  });
}
