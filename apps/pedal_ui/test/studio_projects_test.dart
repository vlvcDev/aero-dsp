import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';
import 'widget_test.dart'
    show
        MemoryTrackStore,
        TimelineTestClient,
        PedalAppTestShell,
        FakeCatalogClient;

Future<void> pumpStudio(WidgetTester tester, MemoryTrackStore store) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(PedalAppTestShell(
      child: TrackManagerSheet(
          client: TimelineTestClient(),
          catalog: FakeCatalogClient(),
          toneSnapshot: 'Rig',
          store: store)));
  await tester.pumpAndSettle();
}

ChoiceChip chip(WidgetTester tester, String name) => tester.widget<ChoiceChip>(
    find.ancestor(of: find.text(name), matching: find.byType(ChoiceChip)));

void main() {
  test('the trim range starts on the most recent playing', () {
    // 180 points over 180 s: noodling at 10-20 s, the riff at 100-130 s
    // with a 2 s breath, then silence.
    final peaks = List.filled(180, .001);
    for (var i = 10; i < 20; i++) {
      peaks[i] = .5;
    }
    for (var i = 100; i < 130; i++) {
      if (i < 114 || i > 115) peaks[i] = .6;
    }
    final range = latestPlaying(peaks, 180)!;
    expect(range.start, closeTo(99.5, .01));
    expect(range.end, closeTo(130.5, .01));
    expect(latestPlaying(List.filled(50, .001), 50), isNull);
  });

  testWidgets('the Studio reopens the project used last, not the oldest',
      (tester) async {
    final store = MemoryTrackStore();
    final base = store.projects.single;
    store.projects = [
      TrackProject(
          id: 'old',
          name: 'Old song',
          createdAt: DateTime(2025),
          tracks: base.tracks),
      TrackProject(
          id: 'new',
          name: 'New song',
          createdAt: DateTime(2026),
          tracks: base.tracks),
    ];
    await pumpStudio(tester, store);
    expect(chip(tester, 'New song').selected, isTrue);

    await tester.tap(find.text('Old song'));
    await tester.pumpAndSettle();
    expect(store.projects.firstWhere((p) => p.id == 'old').openedAt, isNotNull);
    await tester.pumpWidget(const SizedBox());
    await pumpStudio(tester, store);
    expect(chip(tester, 'Old song').selected, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('duplicating a track copies its whole arrangement',
      (tester) async {
    final store = MemoryTrackStore();
    store.projects = [
      store.projects.single.copyWith(tracks: [
        const TrackLane(
            id: 'g',
            name: 'Guitar',
            input: TrackInput.guitar,
            takePath: '/take.wav',
            durationSeconds: 180,
            clips: [
              TimelineClip(
                  id: 'a',
                  takePath: '/take.wav',
                  sourceDurationMilliseconds: 180000,
                  sourceStartMilliseconds: 2000,
                  sourceEndMilliseconds: 6000),
              TimelineClip(
                  id: 'b',
                  takePath: '/take.wav',
                  sourceDurationMilliseconds: 180000,
                  timelineStartMilliseconds: 8000,
                  sourceStartMilliseconds: 10000,
                  sourceEndMilliseconds: 12000),
            ])
      ])
    ];
    await pumpStudio(tester, store);
    await tester.tap(find.byTooltip('Track menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate this track'));
    await tester.pumpAndSettle();
    final tracks = store.projects.single.tracks;
    expect(tracks, hasLength(2));
    final copy = tracks.last.timelineClips;
    expect(
        copy.map((c) => [
              c.timelineStartMilliseconds,
              c.sourceStartMilliseconds,
              c.sourceEndMilliseconds
            ]),
        [
          [0, 2000, 6000],
          [8000, 10000, 12000]
        ]);
    expect(copy.map((c) => c.id), isNot(contains('a')));
    await tester.pumpWidget(const SizedBox());
  });
}
