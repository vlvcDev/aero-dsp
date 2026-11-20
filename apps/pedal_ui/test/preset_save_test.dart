import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

class PresetClient extends ControlClient {
  PresetClient() : super(socketPath: '/tmp/pedal-unused-test.sock');
  final calls = <String>[];

  @override
  Future<List<PresetSummary>> listPresets() async => const [
        PresetSummary(
            id: 'preset-1', name: 'Crunch', preModel: null, model: null),
        PresetSummary(
            id: 'preset-2', name: 'Lead', preModel: null, model: null),
      ];
  @override
  Future<void> updatePreset([String? id]) async => calls.add('update');
  @override
  Future<void> savePreset(String name) async => calls.add('save $name');
  @override
  Future<void> loadPreset(String id) async => calls.add('load $id');
  @override
  Future<void> newPreset() async => calls.add('new');
}

Future<PresetClient> pumpBay(WidgetTester tester, {required bool dirty}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = PresetClient();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: PresetLibrarySheet(
        client: client,
        currentPresetId: 'preset-1',
        suggestedName: 'Crunch',
        dirty: dirty,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return client;
}

void main() {
  testWidgets('SAVE writes over the loaded preset; SAVE AS NEW names a copy',
      (tester) async {
    final client = await pumpBay(tester, dirty: true);
    await tester.tap(find.byKey(const ValueKey('preset-save-over')));
    await tester.pumpAndSettle();
    expect(client.calls, ['update']);
    await tester.tap(find.text('SAVE AS NEW'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Crunch 2');
    await tester.tap(find.widgetWithText(FilledButton, 'SAVE').last);
    await tester.pumpAndSettle();
    expect(client.calls, ['update', 'save Crunch 2']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing to save: the save button says so and is disabled',
      (tester) async {
    await pumpBay(tester, dirty: false);
    final save = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('preset-save-over')));
    expect(save.onPressed, isNull);
    expect(find.text('SAVED'), findsOneWidget);
  });

  testWidgets('loading another preset asks before dropping unsaved changes',
      (tester) async {
    final client = await pumpBay(tester, dirty: true);
    await tester.tap(find.text('Lead'));
    await tester.pumpAndSettle();
    expect(find.text('Save changes to “Crunch”?'), findsOneWidget);
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(client.calls, isEmpty);

    await tester.tap(find.text('Lead'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SAVE').last);
    await tester.pumpAndSettle();
    expect(client.calls, ['update', 'load preset-2']);
  });

  testWidgets('discarding loads without saving', (tester) async {
    final client = await pumpBay(tester, dirty: true);
    await tester.tap(find.text('Lead'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DISCARD'));
    await tester.pumpAndSettle();
    expect(client.calls, ['load preset-2']);
  });

  testWidgets('a rig with no unsaved changes loads without asking',
      (tester) async {
    final client = await pumpBay(tester, dirty: false);
    await tester.tap(find.text('Lead'));
    await tester.pumpAndSettle();
    expect(client.calls, ['load preset-2']);
  });

  testWidgets('the name dialog can be dismissed by tapping outside',
      (tester) async {
    await pumpBay(tester, dirty: true);
    await tester.tap(find.text('SAVE AS NEW'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
