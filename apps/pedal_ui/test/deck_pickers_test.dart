import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Future<void> host(WidgetTester t, Widget child, double w, double h) async {
  await t.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Center(child: SizedBox(width: w, height: h, child: child)))));
  await t.pump();
}

void main() {
  testWidgets('xy pad drag raises rate and depth', (t) async {
    final live = <String, double>{};
    final end = <String, double>{};
    await host(
        t,
        debugDeckXYPad(
            values: const {'rate': 0.5, 'depth': 0.2},
            onChanged: (k, v) => live[k] = v,
            onChangeEnd: (k, v) => end[k] = v),
        300,
        150);
    final pad = find.byKey(const ValueKey('deck-xy-rate'));
    final c = t.getCenter(pad);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(20, -20));
    await g.moveBy(const Offset(10, -10));
    await g.up();
    await t.pump();
    expect(end.keys, containsAll(['rate', 'depth']));
    expect(end['rate']!, greaterThan(0.5));
    expect(end['depth']!, greaterThan(0.5));
    expect(live['rate'], isNotNull);
  });

  for (final s in [const Size(200, 120), const Size(120, 200)]) {
    testWidgets('xy pad fits $s', (t) async {
      await host(
          t,
          debugDeckXYPad(
              values: const {'rate': 1, 'depth': 0.5},
              onChanged: (_, __) {},
              onChangeEnd: (_, __) {}),
          s.width,
          s.height);
      expect(t.takeException(), isNull);
    });
  }

  group('tap time', () {
    testWidgets('note values, bpm and taps', (t) async {
      final ends = <double>[];
      var clock = DateTime(2026);
      await host(
          t,
          debugDeckTapTime(
              value: 500,
              onChanged: (_) {},
              onChangeEnd: ends.add,
              now: () => clock),
          260,
          140);
      expect(t.takeException(), isNull);
      await t.tap(find.byKey(const ValueKey('deck-note-eighth')));
      expect(ends.last, 250);
      await t.tap(find.byKey(const ValueKey('deck-tap-bpm-plus')));
      expect(ends.last, closeTo(60000 / 121 / 2, .01));
      await t.tap(find.byKey(const ValueKey('deck-tap-bpm-minus')));
      await t.tap(find.byKey(const ValueKey('deck-note-quarter')));
      expect(ends.last, 500);
      await t.tap(find.byKey(const ValueKey('deck-tap-bpm-plus')));
      await t.tap(find.byKey(const ValueKey('deck-tap-bpm-minus')));
      await t.tap(find.byKey(const ValueKey('deck-tap')));
      clock = clock.add(const Duration(milliseconds: 500));
      await t.tap(find.byKey(const ValueKey('deck-tap')));
      await t.pump();
      expect(ends.last, closeTo(500, .01));
      expect(find.text('120 BPM'), findsOneWidget);
    });

    testWidgets('free drag adjusts ms', (t) async {
      final ends = <double>[];
      await host(
          t,
          debugDeckTapTime(
              value: 400, onChanged: (_) {}, onChangeEnd: ends.add),
          260,
          140);
      await t.tap(find.byKey(const ValueKey('deck-note-free')));
      await t.drag(
          find.byKey(const ValueKey('deck-tap-time')), const Offset(0, -20));
      expect(ends.last, greaterThan(400));
    });
  });

  testWidgets('piano key and chips commit', (t) async {
    final ends = <double>[];
    await host(
        t,
        debugDeckChoice(
            keyName: 'key',
            labels: const [
              'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B' //
            ],
            value: 0,
            onChangeEnd: ends.add),
        220,
        90);
    await t.tap(find.byKey(const ValueKey('deck-choice-key-3')));
    expect(ends.last, 3);
    await t.tap(find.byKey(const ValueKey('deck-choice-key-7')));
    expect(ends.last, 7);
    await host(
        t,
        debugDeckChoice(
            keyName: 'scale',
            labels: const ['MINOR', 'MAJOR', 'DORIAN'],
            value: 0,
            onChangeEnd: ends.add),
        220,
        90);
    await t.tap(find.byKey(const ValueKey('deck-choice-scale-2')));
    expect(ends.last, 2);
    expect(t.takeException(), isNull);
  });
}
