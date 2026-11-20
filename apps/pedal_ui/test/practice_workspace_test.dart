import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  late StreamController<MeterSnapshot> meters;
  late List<bool> sent;

  setUp(() {
    meters = StreamController<MeterSnapshot>.broadcast();
    sent = [];
    PitchAnalyzer.instance.send = (on) async => sent.add(on);
  });
  tearDown(() {
    PitchAnalyzer.instance.send = null;
    meters.close();
  });

  Future<GlobalKey<TheoryWorkspaceState>> pump(WidgetTester tester,
      {bool active = true}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey<TheoryWorkspaceState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TheoryWorkspace(
          key: key,
          active: active,
          meters: meters.stream,
          onMetronomeChanged: null,
          drill: () => const Text('TODAY\'S DRILL'),
          chords: (active) => Text(active ? 'CHORDS LIVE' : 'CHORDS IDLE'),
        ),
      ),
    ));
    await tester.pump();
    return key;
  }

  testWidgets('five sections, each reachable in one click', (tester) async {
    await pump(tester);
    for (final label in ['DRILL', 'TABS', 'SCALES', 'CHORDS', 'TUNER']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text('DRILL'));
    await tester.pump();
    expect(find.text('TODAY\'S DRILL'), findsOneWidget);
    await tester.tap(find.text('CHORDS'));
    await tester.pump();
    expect(find.text('CHORDS LIVE'), findsOneWidget);
    expect(find.text('TODAY\'S DRILL'), findsNothing,
        reason: 'the drill is only built while shown');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the analyzer runs only while the tuner is on screen',
      (tester) async {
    final key = await pump(tester);
    key.currentState!.show(PracticeSection.chords);
    await tester.pump();
    expect(sent, isEmpty);
    await tester.tap(find.text('TUNER'));
    await tester.pump();
    expect(sent, [true]);
    await tester.tap(find.text('SCALES'));
    await tester.pump();
    expect(sent, [true, false]);
  });

  testWidgets('a hidden PRACTICE tab builds nothing that listens',
      (tester) async {
    final key = await pump(tester, active: false);
    key.currentState!.show(PracticeSection.tuner);
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('CHORDS IDLE', skipOffstage: false), findsOneWidget);
  });
}
