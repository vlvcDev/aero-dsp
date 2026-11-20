import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

import 'node_audio_test.dart' show PatchTestClient;

class CountingClient extends PatchTestClient {
  int applies = 0;
  @override
  Future<Map<String, dynamic>> patchRequest(
    String type, [
    Map<String, Object?> payload = const {},
  ]) {
    if (type == 'apply_patch') applies++;
    return super.patchRequest(type, payload);
  }
}

void main() {
  // Under tests PracticeMemory keeps values in memory only.
  setUp(() => PracticeMemory.instance.set('patch:live', null));

  Future<(PatchDocument, CountingClient)> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final doc = PatchDocument();
    final client = CountingClient();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PatchEditor(document: doc, client: client),
        ),
      ),
    );
    return (doc, client);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('LIVE debounces edits into one apply; turning on applies once', (
    tester,
  ) async {
    final (doc, client) = await pump(tester);
    await tester.tap(find.byKey(const Key('patch-live-toggle')));
    await tester.pump();
    expect(client.applies, 1);
    // Touching the draft without changing it needs no re-apply.
    doc.changed();
    await tester.pump(const Duration(milliseconds: 350));
    expect(client.applies, 1);
    // Two structural edits in a burst: one re-apply after they settle.
    doc.data['sample_rate'] = 44100;
    doc.changed();
    await tester.pump(const Duration(milliseconds: 100));
    doc.data['sample_rate'] = 96000;
    doc.changed();
    await tester.pump(const Duration(milliseconds: 200));
    expect(client.applies, 1);
    await tester.pump(const Duration(milliseconds: 350));
    expect(client.applies, 2);
    await finish(tester);
  });

  testWidgets('LIVE off does not apply on edits', (tester) async {
    final (doc, client) = await pump(tester);
    doc.changed();
    await tester.pump(const Duration(milliseconds: 350));
    expect(client.applies, 0);
    await tester.tap(find.byKey(const Key('patch-live-toggle')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('patch-live-toggle')));
    await tester.pump();
    final before = client.applies;
    doc.changed();
    await tester.pump(const Duration(milliseconds: 350));
    expect(client.applies, before);
    await finish(tester);
  });

  testWidgets('invalid routing is not applied', (tester) async {
    final (doc, client) = await pump(tester);
    await tester.tap(find.byKey(const Key('patch-live-toggle')));
    await tester.pump();
    expect(client.applies, 1);
    doc.nodes[1]['inputs'] = <int>[];
    expect(doc.validate(), isNotNull);
    doc.changed();
    await tester.pump(const Duration(milliseconds: 350));
    expect(client.applies, 1);
    await finish(tester);
  });

  testWidgets('LIVE choice is remembered', (tester) async {
    PracticeMemory.instance.set('patch:live', true);
    final (_, client) = await pump(tester);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(client.applies, 1);
    expect(tester.widget<FilterChip>(find.byType(FilterChip)).selected, isTrue);
    await finish(tester);
  });
}
