import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('a bay shows its own snackbars and closes on an outside tap',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAeroControlBay<void>(
              context,
              title: 'Test bay',
              icon: Icons.science_outlined,
              heightFactor: .5,
              child: Builder(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Applied: MID -3 dB'))),
                    child: const Text('APPLY'),
                  ),
                ),
              ),
            ),
            child: const Text('OPEN'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('APPLY'));
    await tester.pumpAndSettle();
    // The snackbar belongs to the bay's own scaffold, above the backdrop.
    expect(
        find.ancestor(
            of: find.text('Applied: MID -3 dB'),
            matching: find.byWidgetPredicate((w) =>
                w is Scaffold && w.backgroundColor == Colors.transparent)),
        findsWidgets);
    // A tap inside the bay keeps it open; a tap outside closes it.
    await tester.tapAt(tester.getCenter(find.byIcon(Icons.science_outlined)));
    await tester.pumpAndSettle();
    expect(find.text('APPLY'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.text('APPLY'), findsNothing);
  });
}
