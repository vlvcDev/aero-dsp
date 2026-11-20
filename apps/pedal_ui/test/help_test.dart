import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('every pedal explains its controls behind ? at 480 by 320',
      (tester) async {
    tester.view.physicalSize = const Size(480, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final effect in EffectKind.values) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: EffectControlsSheet(
          key: ValueKey(effect),
          effect: effect,
          snapshot: EngineSnapshot.fromJson({}),
          onChanged: (key, value) async {},
        )),
      ));
      await tester.tap(find.byTooltip('What does this do?'));
      await tester.pumpAndSettle();
      final topic = effectHelp(effect, EngineSnapshot.fromJson({}));
      expect(
          find.descendant(
              of: find.byType(Dialog), matching: find.text(topic.title)),
          findsOneWidget,
          reason: '$effect');
      expect(topic.controls, isNotEmpty, reason: '$effect');
      expect(tester.takeException(), isNull, reason: '$effect');
      await tester.tap(find.byTooltip('Close help'));
      await tester.pumpAndSettle();
    }
  });
}
