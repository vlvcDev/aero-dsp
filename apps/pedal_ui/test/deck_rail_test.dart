import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  final snapshot = EngineSnapshot.fromJson({
    'model': '/amp.nam',
    'pre_model': '/drive.nam',
    'cabinet_ir': '/cab.wav',
    'cabinet_enabled': true,
  });

  Future<void> pump(WidgetTester tester, Widget child,
      {double height = 190}) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(width: 760, height: height, child: child)))));
    await tester.pump();
  }

  for (final height in [190.0, 150.0]) {
    testWidgets('slot sheets fit the deck rail at $height', (tester) async {
      var closed = 0;
      for (final slot in [ModelSlot.pre, ModelSlot.amp]) {
        await pump(
            tester,
            SlotControlsSheet(
              slot: slot,
              snapshot: snapshot,
              onChanged: (_, __) async {},
              onToggle: (_) async {},
              onChangeTone: () {},
              rail: (title: 'T', icon: Icons.bolt, onClose: () => closed++),
            ),
            height: height);
        expect(tester.takeException(), isNull);
        expect(find.text('CHANGE CAPTURE'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.close));
        expect(closed, slot == ModelSlot.pre ? 1 : 2);
      }
    });

    testWidgets('cabinet fits the deck rail at $height', (tester) async {
      var closed = 0;
      await pump(
          tester,
          CabinetControlsSheet(
            snapshot: snapshot,
            onChanged: (_, __) async {},
            onToggle: (_) async {},
            onChooseIr: () async {},
            onChooseFolder: () async {},
            onClear: () async {},
            rail: (title: 'CAB', icon: Icons.speaker, onClose: () => closed++),
          ),
          height: height);
      expect(tester.takeException(), isNull);
      expect(find.text('CHOOSE IR'), findsOneWidget);
      expect(find.text('CLEAR'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close));
      expect(closed, 1);
    });

    testWidgets('looper fits the deck rail at $height', (tester) async {
      var closed = 0;
      await pump(
          tester,
          LooperControlsSheet(
            inline: true,
            mode: 'idle',
            bpm: 120,
            bars: 4,
            onAction: (_, {bpm, bars}) async {},
            onRemove: () async => true,
            rail: (title: 'LOOPER', icon: Icons.loop, onClose: () => closed++),
          ),
          height: height);
      expect(tester.takeException(), isNull);
      expect(find.text('PLAY'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close));
      expect(closed, 1);
    });
  }

  testWidgets('amp 6-band EQ chip swaps the knobs', (tester) async {
    await pump(
        tester,
        SlotControlsSheet(
          slot: ModelSlot.amp,
          snapshot: snapshot,
          onChanged: (_, __) async {},
          onChangeTone: () {},
          rail: (title: 'AMP', icon: Icons.speaker, onClose: () {}),
        ));
    expect(find.text('BASS'), findsOneWidget);
    await tester.tap(find.text('6-BAND EQ'));
    await tester.pump();
    expect(find.text('FREQUENCY'), findsOneWidget);
    expect(find.text('GAIN'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('TONE'));
    await tester.pump();
    expect(find.text('BASS'), findsOneWidget);
  });
}
