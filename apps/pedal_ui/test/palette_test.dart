import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  tearDown(() => Aero.palette.value = AeroPalette.deepBlue);

  test('palettes have unique ids and unknown ids fall back to Deep Blue', () {
    final ids = AeroPalette.all.map((p) => p.id).toSet();
    expect(ids, hasLength(AeroPalette.all.length));
    expect(AeroPalette.byId('liquid-chrome'), AeroPalette.liquidChrome);
    expect(AeroPalette.byId('nope'), AeroPalette.deepBlue);
    expect(AeroPalette.byId(null), AeroPalette.deepBlue);
  });

  test('light palettes get a metal sheen; dark ones keep their glow', () {
    expect(AeroPalette.liquidChrome.metalSheen, isNotNull);
    expect(AeroPalette.deepBlue.metalSheen, isNull);
  });

  test('backgrounds: unknown names fall back to the glow; panels open up', () {
    expect(AeroBackdrop.byName('liquid'), AeroBackdrop.liquid);
    expect(AeroBackdrop.byName('grain'), AeroBackdrop.glow);
    expect(AeroBackdrop.byName(null), AeroBackdrop.glow);
    Aero.backdrop.value = AeroBackdrop.glow;
    expect(Aero.panelOpacity, 1);
    Aero.backdrop.value = AeroBackdrop.bubbles;
    expect(Aero.panelOpacity, lessThan(1));
    Aero.backdrop.value = AeroBackdrop.glow;
  });

  test('text on the strongest fill reads in every palette', () {
    double luminance(Color c) => c.computeLuminance();
    for (final p in AeroPalette.all) {
      final fill = luminance(p.pop.last), text = luminance(p.onPop);
      final ratio = (math.max(fill, text) + .05) / (math.min(fill, text) + .05);
      expect(ratio, greaterThan(3), reason: p.name);
      // Light palettes never use a near-black pill.
      if (p.isLight) expect(fill, greaterThan(.1), reason: p.name);
    }
  });

  test('no colour is read from the palette once and kept', () {
    // A top-level or static `final x = Aero.c.y` freezes whichever palette
    // was active first, and stays wrong after switching (pale graphs on
    // Deep Blue). Use a getter instead.
    final frozen = RegExp(r'^(final|\s+static final|late final)\b.*Aero\.c\b',
        multiLine: true);
    final offenders = [
      for (final file in Directory('lib').listSync().whereType<File>())
        for (final m in frozen.allMatches(file.readAsStringSync()))
          '${file.path}: ${m.group(0)}',
    ];
    expect(offenders, isEmpty);
  });

  testWidgets('switching the palette repaints the app in the new colours',
      (tester) async {
    await tester.pumpWidget(const PedalApp());
    await tester.pump();
    BuildContext context() => tester.element(find.byType(Scaffold).first);
    expect(Theme.of(context()).brightness, Brightness.dark);
    expect(Theme.of(context()).scaffoldBackgroundColor,
        AeroPalette.deepBlue.canvas);

    Aero.use(AeroPalette.liquidChrome);
    await tester.pump();
    // The theme cross-fades for a moment.
    await tester.pump(const Duration(milliseconds: 400));
    expect(Aero.c, AeroPalette.liquidChrome);
    expect(Theme.of(context()).brightness, Brightness.light);
    expect(Theme.of(context()).scaffoldBackgroundColor,
        AeroPalette.liquidChrome.canvas);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
