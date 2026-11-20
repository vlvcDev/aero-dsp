import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('tank stops raster requests while hidden and reuses background',
      (tester) async {
    final events = <String>[];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    LagoonTestHarness.onRasterEvent = events.add;
    addTearDown(() => LagoonTestHarness.onRasterEvent = null);

    Widget tank({required bool enabled, double width = 240}) => MaterialApp(
          home: TickerMode(
            enabled: enabled,
            child: Center(
              child: SizedBox(
                width: width,
                height: 180,
                child: const LagoonTestHarness(),
              ),
            ),
          ),
        );

    await tester.pumpWidget(tank(enabled: true));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump(const Duration(milliseconds: 1));
    expect(events.where((event) => event == 'frame').length, greaterThan(0));
    expect(events.where((event) => event == 'background').length, 1);

    await tester.pumpWidget(tank(enabled: false));
    final stopped = events.length;
    await tester.pump(const Duration(seconds: 1));
    expect(events.length, stopped);

    await tester.pumpWidget(tank(enabled: true));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump(const Duration(milliseconds: 1));
    expect(events.where((event) => event == 'frame').length, greaterThan(1));
    expect(events.where((event) => event == 'background').length, 1);

    await tester.pumpWidget(tank(enabled: true, width: 300));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(events.where((event) => event == 'background').length, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final inactive = events.length;
    await tester.pump(const Duration(seconds: 1));
    expect(events.length, inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 1));
    expect(events.where((event) => event == 'frame').length, greaterThan(2));
    await tester.pumpWidget(const SizedBox());
  });
}
