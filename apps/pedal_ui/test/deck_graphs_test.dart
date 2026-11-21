import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Widget _host(Widget child, {double w = 300, double h = 150}) => MaterialApp(
      home: Scaffold(
        body: Center(child: SizedBox(width: w, height: h, child: child)),
      ),
    );

MeterSnapshot _meter(double db) => MeterSnapshot(
    inputDb: db,
    outputDb: -60,
    clipped: false,
    cpuPercent: 1,
    xruns: 0,
    tunerHz: 0,
    tunerConfidence: 0);

void main() {
  testWidgets('threshold drag raises value and ends once', (tester) async {
    final changed = <double>[];
    final ended = <double>[];
    await tester.pumpWidget(_host(debugDeckThreshold(
        value: -60, onChanged: changed.add, onChangeEnd: ended.add)));
    await tester.drag(find.byKey(const ValueKey('deck-threshold-threshold')),
        const Offset(0, -40));
    await tester.pump();
    expect(changed, isNotEmpty);
    expect(changed.last, greaterThan(-60));
    expect(ended, hasLength(1));
  });

  testWidgets('threshold tap jumps and meters update', (tester) async {
    final ctl = StreamController<MeterSnapshot>();
    addTearDown(ctl.close);
    final ended = <double>[];
    await tester.pumpWidget(_host(
        debugDeckThreshold(
            value: -60,
            onChanged: (_) {},
            onChangeEnd: ended.add,
            meters: ctl.stream,
            zoneLabel: 'GATED'),
        w: 200,
        h: 120));
    for (var i = 0; i < 80; i++) {
      ctl.add(_meter(-70 + i * .5));
    }
    ctl.add(_meter(double.negativeInfinity));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('deck-threshold-threshold')));
    await tester.pump();
    expect(ended, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('low cut handle drags right to raise Hz', (tester) async {
    final values = {
      'low_cut': 90.0,
      'high_cut': 8000.0,
      'dip_freq': 1000.0,
      'dip_depth': 6.0,
    };
    final ended = <String, double>{};
    await tester.pumpWidget(_host(debugDeckFilterCurve(
        values: values,
        onChanged: (k, v) => values[k] = v,
        onChangeEnd: (k, v) => ended[k] = v)));
    final box = tester.getRect(find.byKey(const ValueKey('deck-filter-curve')));
    // 90 Hz on a 20-20k log axis; HP handle sits at -3 dB (y ~ 9/30).
    final x = box.left + box.width * (2 / 3) * 0 + box.width * 0.2171;
    final y = box.top + box.height * (9 / 30);
    await tester.dragFrom(Offset(x, y), const Offset(60, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(ended['low_cut'], greaterThan(90));
    expect(ended.containsKey('high_cut'), isFalse);
  });

  testWidgets('dip drags down to deepen', (tester) async {
    final ended = <String, double>{};
    await tester.pumpWidget(_host(debugDeckFilterCurve(values: {
      'low_cut': 20.0,
      'high_cut': 20000.0,
      'dip_freq': 1000.0,
      'dip_depth': 6.0,
    }, onChanged: (_, __) {}, onChangeEnd: (k, v) => ended[k] = v)));
    final box = tester.getRect(find.byKey(const ValueKey('deck-filter-curve')));
    final x = box.left + box.width * (0.5 * 0 + 1.699 / 3);
    final y = box.top + box.height * (12 / 30);
    await tester.dragFrom(Offset(x, y), const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 500));
    expect(ended['dip_depth'], greaterThan(6));
  });

  testWidgets('double click toggles; fits small', (tester) async {
    final toggled = <String>[];
    await tester.pumpWidget(_host(
        debugDeckFilterCurve(
            values: {
              'low_cut': 0.0,
              'high_cut': 8000.0,
              'dip_freq': 1000.0,
              'dip_depth': 6.0,
            },
            onChanged: (_, __) {},
            onChangeEnd: (_, __) {},
            onToggle: toggled.add),
        w: 260,
        h: 120));
    final box = tester.getRect(find.byKey(const ValueKey('deck-filter-curve')));
    // off low cut sits at 20 Hz: left edge, 0 dB.
    final p = Offset(box.left + 2, box.top + box.height * (6 / 30));
    await tester.tapAt(p);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(p);
    await tester.pump(const Duration(milliseconds: 500));
    expect(toggled, ['low_cut']);
    expect(find.textContaining('OFF'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
