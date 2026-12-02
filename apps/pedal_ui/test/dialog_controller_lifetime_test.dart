// Dialogs with text fields must keep their TextEditingController alive until
// the route is gone: the exit animation still builds the TextField, so a
// controller disposed as soon as showDialog returns trips "A
// TextEditingController was used after being disposed."
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

import 'widget_test.dart'
    show
        MemoryTrackStore,
        TimelineTestClient,
        PedalAppTestShell,
        FakeCatalogClient;

Future<MemoryTrackStore> _studio(WidgetTester tester,
    {List<TrackProject>? projects}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = MemoryTrackStore();
  if (projects != null) store.projects = projects;
  await tester.pumpWidget(PedalAppTestShell(
    child: TrackManagerSheet(
      client: TimelineTestClient(),
      catalog: FakeCatalogClient(),
      toneSnapshot: 'Test rig',
      store: store,
    ),
  ));
  await tester.pumpAndSettle();
  return store;
}

/// Pumps the dialog's exit animation frame by frame, so a disposed
/// controller is caught while the route still builds.
Future<void> _close(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('NEW PROJECT: typing a name and pressing CREATE closes cleanly',
      (tester) async {
    final store = await _studio(tester, projects: const []);
    await tester.tap(find.text('NEW PROJECT'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'Demo Song');
    await tester.tap(find.text('CREATE'));
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.projects.map((p) => p.name), contains('Demo Song'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('NEW PROJECT: Enter in the name field creates cleanly',
      (tester) async {
    final store = await _studio(tester, projects: const []);
    await tester.tap(find.text('NEW PROJECT'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'Typed Song');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(store.projects.map((p) => p.name), contains('Typed Song'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('NEW PROJECT: CANCEL and Escape close cleanly, nothing created',
      (tester) async {
    // With a project open, NEW PROJECT is the header's folder button.
    final store = await _studio(tester);
    final before = store.projects.length;

    await tester.tap(find.byTooltip('New project'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CANCEL'));
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.byTooltip('New project'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.projects.length, before);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('CLIP TIMING: APPLY and CANCEL close cleanly', (tester) async {
    final store = await _studio(tester, projects: [
      TrackProject(
          id: 'p',
          name: 'Session',
          createdAt: DateTime(2026),
          tracks: [
            TrackLane(
                id: 'g',
                name: 'Guitar',
                input: TrackInput.guitar,
                clips: const [
                  TimelineClip(
                      id: 'c',
                      takePath: '/nonexistent/take.wav',
                      sourceDurationMilliseconds: 4000),
                ]),
          ]),
    ]);
    await tester.tap(find.byKey(const ValueKey('c')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('TIMING'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CANCEL'));
    await _close(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('TIMING'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Timeline position (sec)'), '1.250');
    await tester.tap(find.text('APPLY'));
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
        store.projects.single.tracks.single.timelineClips.single
            .timelineStartMilliseconds,
        1250);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Patch Lab Import JSON: Close lets the exit animation finish',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PatchEditor(document: PatchDocument()))));
    await tester.pump();
    await tester.tap(find.byTooltip('Import JSON'));
    await tester.pumpAndSettle();
    // Guard only: the old one-frame-later disposal did not trip here, but
    // the controller must still outlive the exit animation.
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        '{}');
    await tester.tap(find.text('Close'));
    await _close(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
