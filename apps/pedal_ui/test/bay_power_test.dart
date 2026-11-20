import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Future<List<bool>> pumpReverb(WidgetTester tester, List<String> changes,
    {bool on = false}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final toggles = <bool>[];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: EffectControlsSheet(
        effect: EffectKind.reverb,
        snapshot: EngineSnapshot.fromJson({'reverb_enabled': on}),
        onChanged: (key, value) async => changes.add(key),
        onToggle: (on) async => toggles.add(on),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return toggles;
}

void main() {
  testWidgets('a pedal can be switched on and off inside its panel',
      (tester) async {
    final toggles = await pumpReverb(tester, []);
    expect(find.text('BYPASS'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('effect-on-switch')));
    await tester.pumpAndSettle();
    expect(toggles, [true]);
    expect(find.text('ON'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('effect-on-switch')));
    await tester.pumpAndSettle();
    expect(toggles, [true, false]);
  });

  testWidgets('turning a knob on a bypassed pedal switches it on',
      (tester) async {
    final changes = <String>[];
    final toggles = await pumpReverb(tester, changes);
    Future<void> turn(double value) async {
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      slider.onChanged?.call(value);
      slider.onChangeEnd?.call(value);
      await tester.pump();
    }

    await turn(.4);
    expect(changes, isNotEmpty);
    expect(toggles, [true]);
    // Already on: further changes leave it alone.
    await turn(.6);
    expect(toggles, [true]);
  });

  testWidgets('without a toggle there is no switch', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: EffectControlsSheet(
          effect: EffectKind.reverb,
          snapshot: EngineSnapshot.fromJson({}),
          onChanged: (key, value) async {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('effect-on-switch')), findsNothing);
  });
}
