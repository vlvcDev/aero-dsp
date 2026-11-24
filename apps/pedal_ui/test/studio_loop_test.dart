import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';
import 'widget_test.dart'
    show MemoryTrackStore, TimelineTestClient, PedalAppTestShell, FakeCatalogClient;

const _backing = TrackLane(
    id: 'b',
    name: 'Backing',
    input: TrackInput.backing,
    clips: [
      TimelineClip(
          id: 'c1',
          takePath: '/loop.wav',
          sourceDurationMilliseconds: 9800,
          timelineStartMilliseconds: 2000),
    ]);

void main() {
  test('a loop pass runs from the first clip to the last, rounded to the grid',
      () {
    // 100 BPM in 4/4: a bar is 2400 ms. 9.8 s rounds to 4 bars.
    expect(_backing.loopSpan(), (2000, 9800));
    expect(_backing.loopSpan(gridMilliseconds: 2400), (2000, 9600));
    expect(loopGridMilliseconds(TimelineSnap.bar, 100, 4), 2400);
    expect(loopGridMilliseconds(TimelineSnap.off, 100, 4), 0);
    expect(const TrackLane(id: 'x', name: 'x', input: TrackInput.guitar)
        .loopSpan(), isNull);
    // Survives saving.
    final saved = TrackLane.fromJson(_backing.copyWith(looping: true).toJson());
    expect(saved.looping, isTrue);
    expect(TrackLane.fromJson(_backing.toJson()).looping, isFalse);
  });

  testWidgets('a row set to loop plays as a looping backing with repeats shown',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = MemoryTrackStore();
    store.projects = [
      TrackProject(
          id: 'p',
          name: 'Practice',
          createdAt: DateTime(2026),
          bpm: 100,
          tracks: const [
            _backing,
            TrackLane(id: 'g', name: 'Guitar', input: TrackInput.guitar),
          ])
    ];
    final client = TimelineTestClient();
    await tester.pumpWidget(PedalAppTestShell(
        child: TrackManagerSheet(
            client: client,
            catalog: FakeCatalogClient(),
            toneSnapshot: 'Test rig',
            store: store)));
    await tester.pumpAndSettle();
    expect(find.text('LOOP'), findsNothing);
    expect(find.byKey(const ValueKey('loop-c1-1')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('loop-b')));
    await tester.pumpAndSettle();
    expect(store.projects.single.tracks.first.looping, isTrue);
    expect(find.text('LOOP'), findsOneWidget);
    // Faded repeats after the first pass.
    expect(find.byKey(const ValueKey('loop-c1-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('loop-c1-2')), findsOneWidget);

    await tester.tap(find.byTooltip('Play project (Space)'));
    await tester.pump();
    final tracks = client.started!['tracks'] as List;
    final backing = tracks.first as Map;
    // Snapped to bars by default.
    expect(backing['loop'], {'start_ms': 2000, 'length_ms': 9600});
    expect((tracks.last as Map).containsKey('loop'), isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
