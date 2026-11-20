import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

import 'widget_test.dart'
    show
        MemoryTrackStore,
        TimelineTestClient,
        PedalAppTestShell,
        FakeCatalogClient;

class CompletingClient extends TimelineTestClient {
  bool completeOnStatus = false;
  int statusCalls = 0;

  @override
  Future<Map<String, dynamic>> timelineCommand(
      String command, Map<String, Object?> payload) async {
    final result = await super.timelineCommand(command, payload);
    if (command == 'timeline_status') {
      statusCalls++;
      if (completeOnStatus) result['playing'] = false;
    }
    return result;
  }
}

class MeterClient extends TimelineTestClient {
  final source = StreamController<MeterSnapshot>.broadcast();
  @override
  Stream<MeterSnapshot> get meters => source.stream;
}

void main() {
  testWidgets('meter readings rebuild the guitar lane, not Studio controls',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = MeterClient();
    addTearDown(client.source.close);
    await tester.pumpWidget(PedalAppTestShell(
      child: TrackManagerSheet(
        client: client,
        catalog: FakeCatalogClient(),
        toneSnapshot: 'Test rig',
        store: MemoryTrackStore(),
      ),
    ));
    await tester.pumpAndSettle();
    final addButton = find.ancestor(
        of: find.text('ADD TRACK'), matching: find.byType(OutlinedButton));
    final lane = find.byKey(const ValueKey('g')).last;
    final oldButton = tester.widget(addButton);
    final oldLane = tester.widget(lane);
    client.source.add(MeterSnapshot.fromJson({'input_db': -12}));
    await tester.pump();
    await tester.pump();
    expect(tester.widget(addButton), same(oldButton));
    expect(tester.widget(lane), isNot(same(oldLane)));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hidden recording continues polling and saves completed take',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryTrackStore();
    final client = CompletingClient();
    Widget studio(bool visible) => PedalAppTestShell(
          child: TickerMode(
            enabled: visible,
            child: TrackManagerSheet(
              client: client,
              catalog: FakeCatalogClient(),
              toneSnapshot: 'Test rig',
              store: store,
              active: visible,
            ),
          ),
        );

    await tester.pumpWidget(studio(true));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(
        'Record/Stop (R) — hold for recording alignment (3 minute max)'));
    await tester.pump();
    expect(client.recording, isTrue);
    await tester.pumpWidget(studio(false));
    client.completeOnStatus = true;
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    await tester.pump();
    expect(client.statusCalls, greaterThan(0));
    expect(client.recording, isFalse);
    final clip = store.projects.single.tracks.single.timelineClips.single;
    expect(clip.timelineStartMilliseconds, 1000);
    expect(clip.sourceStartMilliseconds, 12);
    expect(clip.durationMilliseconds, 988);
    await tester.pumpWidget(studio(true));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
