import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  testWidgets('transparent route pauses updates and restores latest value',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final value = ValueNotifier<int>(0);
    addTearDown(value.dispose);
    final navigator = GlobalKey<NavigatorState>();
    final builds = <int>[];
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      navigatorObservers: [aeroVisualRoutes],
      home: VisualActivity(
        child: VisualValueListenableBuilder<int>(
          valueListenable: value,
          builder: (context, current, _) {
            builds.add(current);
            return Text('$current', textDirection: TextDirection.ltr);
          },
        ),
      ),
    ));
    value.value = 1;
    await tester.pump();
    expect(builds.last, 1);

    navigator.currentState!.push(PageRouteBuilder<void>(
      opaque: false,
      pageBuilder: (_, __, ___) => const SizedBox(),
    ));
    await tester.pumpAndSettle();
    final coveredBuilds = builds.length;
    value.value = 2;
    value.value = 3;
    await tester.pump();
    expect(builds.length, coveredBuilds);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(builds.last, 3);
    value.value = 4;
    await tester.pump();
    expect(builds.last, 4);
  });

  testWidgets('nested disabled ticker and inactive window pause updates',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final value = ValueNotifier<int>(0);
    addTearDown(value.dispose);
    final builds = <int>[];
    Widget app(bool enabled) => MaterialApp(
          navigatorObservers: [aeroVisualRoutes],
          home: VisualActivity(
            child: TickerMode(
              enabled: enabled,
              child: VisualValueListenableBuilder<int>(
                valueListenable: value,
                builder: (_, current, __) {
                  builds.add(current);
                  return Text('$current', textDirection: TextDirection.ltr);
                },
              ),
            ),
          ),
        );

    await tester.pumpWidget(app(false));
    final disabledBuilds = builds.length;
    value.value = 1;
    await tester.pump();
    expect(builds.length, disabledBuilds);
    await tester.pumpWidget(app(true));
    expect(builds.last, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final inactiveBuilds = builds.length;
    value.value = 2;
    await tester.pump();
    expect(builds.length, inactiveBuilds);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(builds.last, 2);
  });
}
