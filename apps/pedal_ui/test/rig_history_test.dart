import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

class HistoryClient extends ControlClient {
  HistoryClient() : super(socketPath: '/tmp/pedal-unused-test.sock');
  var rig = 'clean';
  final restored = <String>[];

  @override
  Future<Map<String, dynamic>> rigSnapshot() async => {'rig': rig};
  @override
  Future<void> restoreRig(Map<String, dynamic> snapshot) async {
    rig = snapshot['rig'] as String;
    restored.add(rig);
  }
}

void main() {
  late HistoryClient client;
  setUp(() {
    client = HistoryClient();
    RigHistory.instance
      ..client = client
      ..clear();
  });
  tearDown(() => RigHistory.instance
    ..client = null
    ..clear());

  test('undo puts back the rig from before each change, newest first',
      () async {
    final history = RigHistory.instance;
    expect(history.canUndo, isFalse);
    await history.record('Load “Lead”', () async => client.rig = 'lead');
    await history.record('AI Tone Maker rig', () async => client.rig = 'ai');
    expect(history.lastLabel, 'AI Tone Maker rig');
    expect(await history.undo(), 'AI Tone Maker rig');
    expect(client.rig, 'lead');
    expect(await history.undo(), 'Load “Lead”');
    expect(client.rig, 'clean');
    expect(await history.undo(), isNull);
  });

  test('a failed change is not recorded', () async {
    await expectLater(
        RigHistory.instance.record('Broken', () async => throw 'no'),
        throwsA('no'));
    expect(RigHistory.instance.canUndo, isFalse);
  });

  testWidgets('the snackbar offers UNDO and reports it', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await RigHistory.instance
                  .record('Remove REVERB', () async => client.rig = 'dry');
              if (context.mounted) showUndoSnackBar(context, 'Removed REVERB');
            },
            child: const Text('REMOVE'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('REMOVE'));
    await tester.pumpAndSettle();
    expect(find.text('Removed REVERB'), findsOneWidget);
    await tester.tap(find.text('UNDO'));
    await tester.pumpAndSettle();
    expect(client.restored, ['clean']);
    expect(find.text('Undid: Remove REVERB'), findsOneWidget);
  });
}
