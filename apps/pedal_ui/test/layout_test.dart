import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';
import 'command_bar_test.dart' show BarClient;

void main() {
  testWidgets(
      'by default the board fits two rows of large pedals and the scope '
      'takes the rest; double-clicking the divider goes back to that',
      (tester) async {
    // The default window size.
    tester.view.physicalSize = const Size(1310, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = BarClient();
    await tester.pumpWidget(PedalApp(client: client));
    await tester.pump(const Duration(milliseconds: 100));
    client.ingestState({'connected': true, 'reverb_visible': true});
    await tester.pump(const Duration(milliseconds: 300));

    final bed = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_BoardBedPainter');
    double effects() => tester.getSize(bed.first).height;
    final large = pedalSizes[2];
    final fit = effects();
    expect(fit, greaterThanOrEqualTo(2 * large + 10));
    // Not much more than two rows: the scope gets the rest.
    expect(fit, lessThan(2 * large + 10 + 24));

    // Drag the divider down, then double-click it.
    final grab = find.byKey(const ValueKey('board-grab'));
    await tester.drag(grab, const Offset(0, 80));
    await tester.pump();
    expect(effects(), greaterThan(fit + 40));
    await tester.tap(grab);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(grab);
    await tester.pump(const Duration(milliseconds: 400));
    expect(effects(), closeTo(fit, 1));
    await tester.pumpWidget(const SizedBox());
  });
}
