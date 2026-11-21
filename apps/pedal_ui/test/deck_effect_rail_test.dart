import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  Future<({List<String> changed, List<String> calls})> pump(
      WidgetTester tester, EffectKind effect,
      {double height = 190}) async {
    tester.view.physicalSize = const Size(900, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final changed = <String>[];
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 760,
            height: height,
            child: EffectControlsSheet(
              effect: effect,
              snapshot: EngineSnapshot.fromJson(const {}),
              onChanged: (key, value) async => changed.add(key),
              onToggle: (on) async => calls.add('on:$on'),
              onRemove: () async {
                calls.add('remove');
                return true;
              },
              onRemoved: () => calls.add('removed'),
              rail: (
                title: effect.label,
                icon: effect.icon,
                onClose: () => calls.add('close'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return (changed: changed, calls: calls);
  }

  for (final effect in EffectKind.values) {
    for (final height in [150.0, 190.0, 300.0]) {
      testWidgets('${effect.name} rail fits a $height px deck', (tester) async {
        await pump(tester, effect, height: height);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('deck-controls')), findsOneWidget);
      });
    }
  }

  testWidgets('a knob drag commits and close/remove work', (tester) async {
    final r = await pump(tester, EffectKind.reverb);
    // MIX is a dry/wet slider in the deck; DECAY stays a knob.
    final mix = find.byKey(const ValueKey('deck-blend-reverb_mix'));
    expect(mix, findsOneWidget);
    await tester.drag(mix, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(r.changed, contains('reverb_mix'));
    expect(find.byTooltip('DECAY: drag up or down'), findsOneWidget);
    // Turning a knob on a bypassed pedal switches it on.
    await tester.tap(find.byTooltip('Close (show the input scope)'));
    await tester.tap(find.text('REMOVE'));
    await tester.pumpAndSettle();
    expect(r.calls, containsAllInOrder(['close', 'remove', 'removed']));
  });
}
