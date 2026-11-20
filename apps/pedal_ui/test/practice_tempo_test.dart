import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('tempo and passes change inside the sheet and are reported',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final meters = StreamController<MeterSnapshot>.broadcast();
    addTearDown(meters.close);
    final tempos = <int>[];
    final repeats = <int>[];
    final clicks = <(bool, int)>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DailyLessonSheet(
          meters: meters.stream,
          lesson: DailyLesson.today(DateTime(2026, 1, 1)).withBpm(80),
          customPractice: true,
          onTempoChanged: tempos.add,
          onRepeatsChanged: repeats.add,
          onMetronomeChanged: (on, bpm) async => clicks.add((on, bpm)),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('80 BPM'), findsOneWidget);
    // The main button is on screen at 800x600 without scrolling.
    expect(find.text('START EXERCISE 1/1').hitTestable(), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tempo-5')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tempo--1')));
    await tester.pump();
    expect(find.text('84 BPM'), findsOneWidget);
    expect(tempos, [85, 84]);
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.pump();
    expect(find.text('79 BPM'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('practice-repeats')));
    await tester.pump();
    expect(find.text('×3 PASSES'), findsOneWidget);
    expect(repeats, [3]);

    // Space starts the run at the chosen tempo; tempo is locked while running.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(clicks.last, (true, 79));
    expect(find.text('STOP PRACTICE'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tempo-5')));
    await tester.pump();
    expect(find.text('79 BPM'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('START EXERCISE 1/1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('practice memory survives a restart and ignores bad files', () async {
    final dir = Directory.systemTemp.createTempSync('practice-memory');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/state.json';
    final first = PracticeMemory(path: path);
    await first.load();
    expect(first.intOr('bpm:tab:a', 80), 80);
    first.set('bpm:tab:a', 96);
    await first.flush();
    final second = PracticeMemory(path: path);
    await second.load();
    expect(second.intOr('bpm:tab:a', 80), 96);
    File(path).writeAsStringSync('not json');
    final third = PracticeMemory(path: path);
    await third.load();
    expect(third.intOr('bpm:tab:a', 80), 80);
  });
}
