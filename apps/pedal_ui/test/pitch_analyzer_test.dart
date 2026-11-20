import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  test('the analyzer stays on until the last holder releases it', () async {
    final sent = <bool>[];
    final analyzer = PitchAnalyzer.instance..send = (on) async => sent.add(on);
    addTearDown(() => analyzer.send = null);
    await analyzer.hold(); // Daily Drill
    await analyzer.hold(); // a practice tab opened from inside it
    await analyzer.release();
    expect(sent, [true], reason: 'the drill is still open');
    await analyzer.release();
    expect(sent, [true, false]);
    await analyzer.release(); // an extra release is harmless
    expect(sent, [true, false]);
  });

  testWidgets('every scored practice sheet switches the analyzer on',
      (tester) async {
    final sent = <bool>[];
    PitchAnalyzer.instance.send = (on) async => sent.add(on);
    addTearDown(() => PitchAnalyzer.instance.send = null);
    final meters = StreamController<MeterSnapshot>.broadcast();
    addTearDown(meters.close);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DailyLessonSheet(
          meters: meters.stream,
          lesson: DailyLesson.dailySession(DateTime(2026, 11, 19)).first,
          customPractice: true,
        ),
      ),
    ));
    await tester.pump();
    expect(sent, [true]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(sent, [true, false]);
  });
}
