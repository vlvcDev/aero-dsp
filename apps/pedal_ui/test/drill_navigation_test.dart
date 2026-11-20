import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';
import 'widget_test.dart' show PedalAppTestShell;

void main() {
  final session = DailyLesson.dailySession(DateTime(2026, 1, 5));

  Future<List<bool>> pump(WidgetTester tester, List<DailyLesson> lessons,
      {bool custom = false}) async {
    final clicks = <bool>[];
    await tester.pumpWidget(PedalAppTestShell(
        child: DailyLessonSheet(
            // Never the real practice history.
            historyStore: PracticeHistoryStore(
                path: '${Directory.systemTemp.path}/drill-nav-test.json'),
            meters: const Stream.empty(),
            lessons: lessons,
            customPractice: custom,
            repeatCount: 1,
            now: () => DateTime(2026),
            onMetronomeChanged: (on, bpm) async => clicks.add(on))));
    return clicks;
  }

  testWidgets('chips jump, skip advances and disables on last', (tester) async {
    await pump(tester, session);
    for (var i = 0; i < 3; i++) {
      expect(find.byKey(ValueKey('drill-exercise-$i')), findsOneWidget);
    }
    expect(find.textContaining('•  EXERCISE 1/3'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('drill-skip')));
    await tester.tap(find.byKey(const ValueKey('drill-skip')));
    await tester.pump();
    expect(find.textContaining('•  EXERCISE 2/3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('drill-exercise-2')));
    await tester.pump();
    expect(find.textContaining('•  EXERCISE 3/3'), findsOneWidget);
    final skip =
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('drill-skip')));
    expect(skip.onPressed, isNull);
  });

  testWidgets('jumping while running stops the run', (tester) async {
    final clicks = await pump(tester, session);
    await tester.ensureVisible(find.text('START EXERCISE 1/3'));
    await tester.tap(find.text('START EXERCISE 1/3'));
    await tester.pump();
    expect(find.text('STOP PRACTICE'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('drill-skip')));
    await tester.tap(find.byKey(const ValueKey('drill-skip')));
    await tester.pump();
    expect(find.text('STOP PRACTICE'), findsNothing);
    expect(find.textContaining('•  EXERCISE 2/3'), findsOneWidget);
    expect(clicks.last, isFalse);
  });

  testWidgets('single custom lesson has no chips or skip', (tester) async {
    await pump(tester, [session.first], custom: true);
    expect(find.byKey(const ValueKey('drill-exercise-0')), findsNothing);
    expect(find.byKey(const ValueKey('drill-skip')), findsNothing);
  });

  testWidgets('next exercise starts in one click', (tester) async {
    var time = DateTime(2026);
    await tester.pumpWidget(PedalAppTestShell(
        child: DailyLessonSheet(
            // Never the real practice history.
            historyStore: PracticeHistoryStore(
                path: '${Directory.systemTemp.path}/drill-nav-test.json'),
            meters: const Stream.empty(),
            lessons: session,
            repeatCount: 1,
            now: () => time)));
    await tester.ensureVisible(find.text('START EXERCISE 1/3'));
    await tester.tap(find.text('START EXERCISE 1/3'));
    await tester.pump();
    time = time.add(
        Duration(milliseconds: session.first.durationMilliseconds + 10000));
    await tester.pump(const Duration(milliseconds: 33));
    expect(find.text('NEXT EXERCISE 2/3'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.ensureVisible(find.text('NEXT EXERCISE 2/3'));
    await tester.tap(find.text('NEXT EXERCISE 2/3'));
    await tester.pump();
    expect(find.textContaining('•  EXERCISE 2/3'), findsOneWidget);
    expect(find.text('STOP PRACTICE'), findsOneWidget);
    // Stop the run so its clock doesn't outlive the test.
    await tester.tap(find.text('STOP PRACTICE'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('STOP PRACTICE'), findsNothing);
  });
}
