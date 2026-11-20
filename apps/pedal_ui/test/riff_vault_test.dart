import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';
import 'widget_test.dart' show FakeCatalogClient;

RiffCapture riff(String id, String name, DateTime at) => RiffCapture(
    id: id,
    name: name,
    createdAt: at,
    durationSeconds: 24,
    cleanPath: '/riffs/$id-clean.wav',
    processedPath: '/riffs/$id-rig.wav',
    preset: 'Crunch');

class VaultClient extends ControlClient {
  VaultClient() : super(socketPath: '/tmp/pedal-unused-test.sock');
  var riffs = [
    riff('riff-1', 'Verse idea', DateTime.now()),
    riff('riff-2', 'Chorus lick', DateTime(2025, 3, 4)),
    riff('riff-timeline-3', 'Song • Guitar 1', DateTime.now()),
  ];
  final removed = <RiffCapture>[];
  final saves = <(String, bool)>[];

  @override
  Future<List<RiffCapture>> listRiffs() async => riffs;
  @override
  Future<List<RiffCapture>> updateRiff(String type, String id,
      {String? name}) async {
    switch (type) {
      case 'rename_riff':
        riffs = [
          for (final r in riffs)
            r.id == id ? riff(r.id, name!.trim(), r.createdAt) : r
        ];
      case 'remove_riff':
        removed.add(riffs.firstWhere((r) => r.id == id));
        riffs = riffs.where((r) => r.id != id).toList();
      case 'restore_riff':
        riffs = [...riffs, removed.removeLast()];
    }
    return riffs;
  }

  @override
  Future<RiffCapture> saveRiff(String name,
      {double? trimStartSeconds,
      double? trimEndSeconds,
      bool autoTrim = false}) async {
    saves.add((name, autoTrim));
    return riff('riff-9', name, DateTime.now());
  }
}

Future<VaultClient> pumpVault(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = VaultClient();
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: RiffVaultSheet(client: client, catalog: FakeCatalogClient()))));
  await tester.pumpAndSettle();
  return client;
}

void main() {
  test('export copies the rig and DI files without overwriting', () async {
    final dir = Directory.systemTemp.createTempSync('riff-export');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/clean.wav').writeAsStringSync('di');
    File('${dir.path}/rig.wav').writeAsStringSync('rig');
    final take = RiffCapture(
        id: 'riff-1',
        name: 'Verse: idea/2',
        createdAt: DateTime(2026),
        durationSeconds: 3,
        cleanPath: '${dir.path}/clean.wav',
        processedPath: '${dir.path}/rig.wav',
        preset: 'Rig');
    final out = '${dir.path}/out';
    await exportRiff(take, folder: out);
    await exportRiff(take, folder: out);
    final names = Directory(out)
        .listSync()
        .map((f) => f.path.split('/').last)
        .toList()
      ..sort();
    expect(names, [
      'Verse- idea-2 (2).wav',
      'Verse- idea-2 (DI) (2).wav',
      'Verse- idea-2 (DI).wav',
      'Verse- idea-2.wav',
    ]);
    expect(File('$out/Verse- idea-2.wav').readAsStringSync(), 'rig');
  });

  test('dates read the way people talk about them', () {
    final now = DateTime(2026, 11, 19, 15);
    expect(
        relativeDate(DateTime(2026, 11, 19, 14, 2), now: now), 'Today 14:02');
    expect(relativeDate(DateTime(2026, 11, 18, 9, 5), now: now),
        'Yesterday 09:05');
    expect(relativeDate(DateTime(2026, 11, 16, 18, 40), now: now), 'Mon 18:40');
    expect(relativeDate(DateTime(2026, 11, 3), now: now), 'Nov 3');
  });

  testWidgets('riffs and Studio takes are separate, searchable and dated',
      (tester) async {
    await pumpVault(tester);
    expect(find.text('Verse idea'), findsOneWidget);
    expect(find.text('Song • Guitar 1'), findsNothing);
    expect(find.textContaining('Today'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('riff-search')), 'chor');
    await tester.pump();
    expect(find.text('Verse idea'), findsNothing);
    expect(find.text('Chorus lick'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('riff-search')), '');
    await tester.tap(find.text('STUDIO TAKES'));
    await tester.pump();
    expect(find.text('Song • Guitar 1'), findsOneWidget);
    expect(find.text('Verse idea'), findsNothing);
  });

  testWidgets('rename, and remove with undo', (tester) async {
    final client = await pumpVault(tester);
    await tester.tap(find.byTooltip('More').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Intro riff');
    await tester.tap(find.widgetWithText(FilledButton, 'SAVE').last);
    await tester.pumpAndSettle();
    expect(find.text('Intro riff'), findsOneWidget);

    await tester.tap(find.byTooltip('More').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from vault'));
    await tester.pumpAndSettle();
    expect(find.text('Intro riff'), findsNothing);
    await tester.tap(find.text('UNDO'));
    await tester.pumpAndSettle();
    expect(find.text('Intro riff'), findsOneWidget);
    expect(client.riffs, hasLength(3));
  });

  testWidgets('SAVE keeps only what was just played, named by time',
      (tester) async {
    final client = await pumpVault(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
    await tester.pumpAndSettle();
    expect(client.saves.single.$1, startsWith('Riff '));
    expect(client.saves.single.$2, isTrue);
    expect(find.textContaining('(24 s)'), findsOneWidget);
  });
}
