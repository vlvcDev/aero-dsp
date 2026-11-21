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

  testWidgets('with live meters, fish frames wait for the meter frame',
      (tester) async {
    final events = <String>[];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    LagoonTestHarness.onRasterEvent = events.add;
    addTearDown(() => LagoonTestHarness.onRasterEvent = null);
    final meters = ValueNotifier(0);
    addTearDown(meters.dispose);
    int presents() => events.where((e) => e == 'present').length;
    Future<void> settle() async {
      await tester.pump(const Duration(milliseconds: 1));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 1));
    }

    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
            width: 240, height: 180, child: LagoonTestHarness(pace: meters)),
      ),
    ));
    // The first frame shows straight away.
    await settle();
    expect(presents(), 1);
    // Meters are live: the next fish frame is rendered but held back...
    meters.value++;
    await settle();
    await tester.pump(const Duration(milliseconds: 100));
    await settle();
    final held = presents();
    expect(events.where((e) => e == 'frame').length, greaterThan(1));
    // ...and appears in the frame the next meter reading causes.
    meters.value++;
    await tester.pump();
    expect(presents(), held + 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
