import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Map<String, dynamic> rigOf(List<(int, Map<String, dynamic>)> stages) {
  final nodes = <Map<String, dynamic>>[
    {
      'id': 1,
      'inputs': <int>[],
      'processor': {'type': 'input'}
    },
  ];
  var previous = 1;
  final processors = <String, dynamic>{};
  for (final (id, p) in stages) {
    nodes.add({
      'id': id,
      'inputs': [previous],
      'processor': {'type': 'external'},
    });
    processors['$id'] = p;
    previous = id;
  }
  nodes.add({
    'id': 2,
    'inputs': [previous],
    'processor': {'type': 'output'}
  });
  return {
    'version': 1,
    'sample_rate': 48000,
    'graph': {'version': 1, 'nodes': nodes},
    'processors': processors,
  };
}

Map<String, dynamic> reverb(double mix) =>
    {'type': 'reverb', 'decay_seconds': 2.5, 'mix': mix, 'enabled': true};

/// The compiled pedalboard: one reverb, stage id 45.
Map<String, dynamic> board([double mix = .3]) => rigOf([(45, reverb(mix))]);

/// Something the board can't express: two reverbs.
Map<String, dynamic> customRig() => rigOf([(5, reverb(.2)), (11, reverb(.6))]);

Map<String, dynamic> copy(Map value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

/// A fake engine: plays whatever it is sent, unless told to refuse.
class RigTestClient extends ControlClient {
  RigTestClient() : super(socketPath: '/nonexistent/rig-test.sock');
  Map<String, dynamic> rig = board();
  String directory = '/';
  bool custom = false;
  String? refuse;
  Completer<void>? hold;
  final requests = <String>[];
  final sent = <Map<String, Object?>>[];
  var _state = 0;

  /// What a state poll would bring after a change made elsewhere.
  void changedElsewhere(Map<String, dynamic> next, {bool? isCustom}) {
    rig = next;
    if (isCustom != null) custom = isCustom;
    ingestState({'preset': 'P${_state++}', 'custom_patch': custom});
  }

  @override
  Future<void> connect() async {}

  @override
  Future<Map<String, dynamic>> patchRequest(String type,
      [Map<String, Object?> payload = const {}]) async {
    requests.add(type);
    switch (type) {
      case 'rig_document':
        return {
          'document': copy(rig),
          'directory': directory,
          'custom': custom
        };
      case 'set_rig_document':
        sent.add(payload);
        if (hold != null) await hold!.future;
        if (refuse != null) throw EngineException(refuse!);
        rig = copy(payload['document'] as Map);
        directory = payload['directory'] as String;
        custom = (rig['graph']['nodes'] as List).length > 3;
        return {
          'custom': custom,
          'revision': 'r',
          'state': {'preset': 'P${_state++}', 'custom_patch': custom},
        };
      case 'deactivate_patch':
        custom = false;
        rig = board();
        directory = '/';
        return {'queued': true};
    }
    return {};
  }
}

double mixOf(Map document, int id) =>
    ((document['processors'] as Map)['$id'] as Map)['mix'] as double;

void main() {
  Future<(PatchDocument, RigTestClient, RigSync)> start(
      WidgetTester tester) async {
    final doc = PatchDocument();
    final client = RigTestClient();
    final sync = RigSync(doc, client);
    addTearDown(sync.dispose);
    await tester.pump();
    return (doc, client, sync);
  }

  test('the compiled pedalboard validates, so board edits can go live', () {
    final doc = PatchDocument()
      ..data = {
        'version': 1,
        'sample_rate': 48000,
        'calibration': {
          'enabled': false,
          'reference_dbu': 0.0,
          'trim_db': 0.0,
          'input_gain': 3,
          'handoff_gain': 4,
          'amp': 21,
        },
        'graph': {
          'version': 1,
          'nodes': [
            {
              'id': 1,
              'inputs': <int>[],
              'processor': {'type': 'input'}
            },
            {
              'id': 3,
              'inputs': [1],
              'processor': {'type': 'gain', 'db': 0.0}
            },
            {
              'id': 4,
              'inputs': [3],
              'processor': {'type': 'gain', 'db': 0.0}
            },
            {
              'id': 21,
              'inputs': [4],
              'processor': {'type': 'external'}
            },
            {
              'id': 32,
              'inputs': [21],
              'key': 1,
              'processor': {'type': 'external'}
            },
            {
              'id': 2,
              'inputs': [32],
              'processor': {'type': 'output'}
            },
          ],
        },
        'processors': {
          '21': {
            'type': 'nam',
            'path': 'home/me/amp.nam',
            'input': 'left',
            'oversampling': 2,
            'lite': true,
            'normalize': true,
            'enabled': false,
            'amp': {
              'bass_db': 0.0,
              'mid_db': 0.0,
              'treble_db': 0.0,
              'volume_db': 0.0,
              'tight_hz': 0.0
            },
          },
          '32': {
            'type': 'gate',
            'threshold_db': -50.0,
            'hysteresis_db': 6.0,
            'hold_ms': 30.0,
            'release_ms': 200.0,
            'range_db': 25.0,
            'extra_hold_frames': 960,
            'enabled': true,
          },
        },
      };
    expect(doc.validate(), isNull);
    (doc.data['calibration'] as Map)['input_gain'] = 99;
    expect(doc.validate(), isNotNull);
    (doc.data['calibration'] as Map)['input_gain'] = 3;
    doc.processors['32']['enabled'] = 'yes';
    expect(doc.validate(), isNotNull);
    doc.processors['32']['enabled'] = true;
    // Units the engine can't switch off take no `enabled`.
    final fuzz = PatchDocument()
      ..data = rigOf([
        (
          5,
          {
            'type': 'fuzz',
            'drive_db': 18.0,
            'bias': 0.0,
            'tone': .5,
            'mix': 1.0,
            'output_db': -12.0,
            'enabled': true,
          }
        )
      ]);
    expect(fuzz.validate(), isNotNull);
  });

  testWidgets('loads what plays without counting it as an edit',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    expect(sync.loaded, isTrue);
    expect(doc.data, client.rig);
    expect(doc.assetDirectory, '/');
    expect(doc.positions.keys, containsAll([1, 45, 2]));
    await tester.pump(const Duration(seconds: 1));
    expect(client.sent, isEmpty);
    expect(sync.status, 'Live');
  });

  testWidgets('an edit goes live once, debounced, with the latest document',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    final states = <EngineSnapshot>[];
    final sub = client.snapshots.listen(states.add);
    addTearDown(sub.cancel);
    for (final mix in [.4, .5, .6]) {
      doc.setNodeControl(45, EffectKind.reverb, 'reverb_mix', mix);
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(client.sent, isEmpty);
    expect(sync.status, 'Updating…');
    await tester.pump(const Duration(milliseconds: 60));
    expect(client.sent, hasLength(1));
    expect(mixOf(client.sent.single['document'] as Map, 45), .6);
    expect(client.sent.single['directory'], '/');
    await tester.pump();
    expect(sync.status, 'Live');
    // The returned state reaches the app's snapshot straight away.
    expect(states, isNotEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(client.sent, hasLength(1));
  });

  testWidgets('one request in flight; the latest document goes next',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    client.hold = Completer();
    doc.setNodeControl(45, EffectKind.reverb, 'reverb_mix', .4);
    await tester.pump(const Duration(milliseconds: 60));
    expect(client.sent, hasLength(1));
    doc.setNodeControl(45, EffectKind.reverb, 'reverb_mix', .5);
    await tester.pump(const Duration(milliseconds: 80));
    doc.setNodeControl(45, EffectKind.reverb, 'reverb_mix', .7);
    await tester.pump(const Duration(milliseconds: 80));
    expect(client.sent, hasLength(1));
    expect(sync.status, 'Updating…');
    final first = client.hold!;
    client.hold = null;
    first.complete();
    await tester.pump();
    await tester.pump();
    expect(client.sent, hasLength(2));
    expect(mixOf(client.sent.last['document'] as Map, 45), .7);
    await tester.pump(const Duration(seconds: 1));
    expect(client.sent, hasLength(2));
    expect(mixOf(doc.data, 45), .7);
  });

  testWidgets(
      'a refused edit stays on screen with why; REVERT shows what plays',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    final errors = <String>[];
    final sub = sync.errors.listen(errors.add);
    addTearDown(sub.cancel);
    client.refuse = 'The capture will not load';
    final added = doc.insertChainNode(EffectKind.chorus);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    expect(client.sent, hasLength(1));
    expect(sync.status, 'Not applied: The capture will not load');
    expect(errors, ['The capture will not load']);
    // The edit is kept (not wiped by a reload), held until you decide.
    expect(sync.held, isTrue);
    expect(doc.nodes.any((n) => n['id'] == added), isTrue);
    // A state poll does not reload over it either.
    client.changedElsewhere(board());
    await tester.pump(const Duration(seconds: 1));
    expect(doc.nodes.any((n) => n['id'] == added), isTrue);
    // REVERT: back to what plays.
    await sync.revert();
    await tester.pump();
    expect(doc.data, board());
    expect(sync.held, isFalse);
    await tester.pump(const Duration(seconds: 1));
  });

  test('a node the engine hands back under another id keeps its place', () {
    final doc = PatchDocument()..loadRig(board(), '/');
    // Added here as #46 after the chorus…
    final added = doc.insertChainNode(EffectKind.flanger);
    doc.positions[added] = const Offset(123, 45);
    // …and back from the engine as the pedalboard's flanger (#42).
    final back = jsonDecode(jsonEncode(doc.data)) as Map<String, dynamic>;
    for (final n in back['graph']['nodes'] as List) {
      if (n['id'] == added) n['id'] = 42;
      n['inputs'] = [for (final i in n['inputs'] as List) i == added ? 42 : i];
    }
    final processors = back['processors'] as Map<String, dynamic>;
    processors['42'] = processors.remove('$added');
    doc.loadRig(back, '/');
    expect(doc.renamed, {added: 42});
    expect(doc.positions[42], const Offset(123, 45));
    expect(doc.positions.containsKey(added), isFalse);
  });

  testWidgets('a change from elsewhere reloads, but never over an edit',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    client.changedElsewhere(board(.9));
    await tester.pump();
    expect(mixOf(doc.data, 45), .9);
    var edits = 0;
    doc.addListener(() {
      if (!doc.loading) edits++;
    });
    // A user's edit, then a board change lands while they are still at it.
    doc.setNodeControl(45, EffectKind.reverb, 'reverb_mix', .2);
    await tester.pump(const Duration(milliseconds: 100));
    client.changedElsewhere(board(.8));
    await tester.pump(const Duration(milliseconds: 100));
    expect(mixOf(doc.data, 45), .2);
    await tester.pump(const Duration(milliseconds: 400));
    expect(mixOf(doc.data, 45), .8);
    // Loads are not edits: nothing echoes back.
    expect(edits, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(client.sent, hasLength(1));
    expect(sync.loads, greaterThanOrEqualTo(2));
  });

  testWidgets('a half-wired patch is held, not sent, until reverted',
      (tester) async {
    final (doc, client, sync) = await start(tester);
    doc.nodes.last['inputs'] = <int>[];
    doc.changed();
    await tester.pump(const Duration(milliseconds: 60));
    expect(client.sent, isEmpty);
    expect(sync.held, isTrue);
    expect(sync.status, startsWith('Not applied:'));
    client.changedElsewhere(board(.9));
    await tester.pump(const Duration(seconds: 1));
    expect(doc.nodes.last['inputs'], isEmpty);
    await sync.revert();
    await tester.pump();
    expect(doc.data, board(.9));
    expect(sync.held, isFalse);
  });

  group('Patch Lab', () {
    Future<(PatchDocument, RigTestClient)> pumpLab(WidgetTester tester,
        {bool custom = false, LegacyPatchDraft? draft}) async {
      tester.view.physicalSize = const Size(2400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final doc = PatchDocument();
      final client = RigTestClient();
      if (custom) {
        client.rig = customRig();
        client.custom = true;
      }
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: PatchEditor(
                  document: doc, client: client, legacyDraft: draft))));
      await tester.pump();
      await tester.pump();
      return (doc, client);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('reverting a held edit clears the inspector LCD readout',
        (tester) async {
      final (doc, client) = await pumpLab(tester);
      await tester.tap(find.byKey(const ValueKey('patch-handle-45')));
      await tester.pump();
      await tester.drag(find.byType(Slider).first, const Offset(40, 0));
      await tester.pump();
      List<String?> lcd() => tester.widgetList<Text>(find.descendant(
          of: find.byKey(const Key('node-lcd')), matching: find.byType(Text)))
          .map((t) => t.data).toList();
      expect(lcd().first, 'DECAY');
      client.refuse = 'Test refusal';
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.byKey(const Key('rig-revert')), findsOneWidget);
      // The engine returns a different value under the same node ID.
      client.rig = board();
      client.rig['processors']['45']['decay_seconds'] = 1.2;
      await tester.tap(find.byKey(const Key('rig-revert')));
      await tester.pumpAndSettle();
      expect(doc.processors['45']['decay_seconds'], 1.2);
      expect(lcd().first, '45 · REVERB');
      expect(lcd().last, contains('1.2'));
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('no apply, no LIVE switch: the board rig is just live',
        (tester) async {
      await pumpLab(tester);
      expect(find.text('SIMPLE PEDALS'), findsOneWidget);
      expect(find.byKey(const Key('back-to-board')), findsNothing);
      expect(find.text('LIVE'), findsNothing);
      expect(find.text('Apply to guitar'), findsNothing);
      expect(find.byKey(const Key('rig-status')), findsOneWidget);
      expect(find.text('Live'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a custom patch can go back to the pedalboard', (tester) async {
      final (doc, client) = await pumpLab(tester, custom: true);
      expect(find.text('CUSTOM PATCH'), findsOneWidget);
      await tester.tap(find.byKey(const Key('back-to-board')));
      await tester.pumpAndSettle();
      expect(find.textContaining("can't be shown as simple pedals"),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-back-to-board')));
      await tester.pumpAndSettle();
      expect(client.requests, contains('deactivate_patch'));
      expect(doc.data, board());
      expect(find.text('SIMPLE PEDALS'), findsOneWidget);
      expect(find.byKey(const Key('back-to-board')), findsNothing);
      expect(client.sent, isEmpty);
      await finish(tester);
    });

    Future<String> writeDraft(Directory folder, Map<String, dynamic> document) {
      final path = '${folder.path}/patch-draft.json';
      File(path).writeAsStringSync(jsonEncode({
        'draft': {
          'document': document,
          'asset_directory': folder.path,
          'positions': {
            '5': [400.0, 50.0]
          },
        }
      }));
      return Future.value(path);
    }

    testWidgets('the old draft opens as the rig and is retired',
        (tester) async {
      final folder = Directory.systemTemp.createTempSync('old-draft-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = await writeDraft(folder, customRig());
      final draft = await tester.runAsync(() => LegacyPatchDraft.find(path));
      expect(draft, isNotNull);
      final (doc, client) = await pumpLab(tester, draft: draft);
      expect(find.byKey(const Key('legacy-draft-banner')), findsOneWidget);
      await tester.tap(find.text('OPEN IT'));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(client.sent, hasLength(1));
      expect(client.sent.single['document'], customRig());
      expect(client.sent.single['directory'], folder.path);
      expect(doc.data, customRig());
      expect(doc.positions[5], const Offset(400, 50));
      expect(File(path).existsSync(), isFalse);
      expect(File('${folder.path}/patch-draft.migrated.json').existsSync(),
          isTrue);
      expect(find.byKey(const Key('legacy-draft-banner')), findsNothing);
      await finish(tester);
    });

    testWidgets('dismissing the old draft retires it too', (tester) async {
      final folder = Directory.systemTemp.createTempSync('old-draft-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = await writeDraft(folder, customRig());
      final draft = await tester.runAsync(() => LegacyPatchDraft.find(path));
      final (_, client) = await pumpLab(tester, draft: draft);
      await tester.tap(find.text('DISMISS'));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(client.sent, isEmpty);
      expect(File(path).existsSync(), isFalse);
      expect(find.byKey(const Key('legacy-draft-banner')), findsNothing);
      await finish(tester);
    });

    testWidgets('an empty old draft is not offered', (tester) async {
      final folder = Directory.systemTemp.createTempSync('old-draft-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = await writeDraft(folder, PatchDocument().data);
      expect(await tester.runAsync(() => LegacyPatchDraft.find(path)), isNull);
      expect(
          await tester.runAsync(
              () => LegacyPatchDraft.find('${folder.path}/missing.json')),
          isNull);
    });
  });

  testWidgets('custom patch on the board: a #2 pedal edits its own node',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = RigTestClient()
      ..rig = customRig()
      ..custom = true;
    await tester.pumpWidget(PedalApp(client: client));
    await tester.pump();
    client.changedElsewhere(customRig(), isCustom: true);
    await tester.pump();
    await tester.pump();
    expect(find.text('#2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-node:11')));
    await tester.pumpAndSettle();
    // The board's own reverb panel, not plain node sliders.
    final mix = find.byKey(const ValueKey('deck-blend-reverb_mix'));
    expect(mix, findsOneWidget);
    expect(find.byKey(const ValueKey('node-param-mix')), findsNothing);
    await tester.drag(mix, const Offset(-80, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(client.sent, isNotEmpty);
    final sent = client.sent.last['document'] as Map;
    expect(mixOf(sent, 11), lessThan(.6));
    expect(mixOf(sent, 5), .2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('ADVANCED on the pedals screen replaces the PATCH tab',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = RigTestClient();
    await tester.pumpWidget(PedalApp(client: client));
    await tester.pump();
    client.changedElsewhere(board());
    await tester.pump();
    await tester.pump();

    expect(find.text('PATCH'), findsNothing);
    expect(find.textContaining('PATCH LAB'), findsNothing);
    expect(find.text('SIGNAL PATH'), findsOneWidget);
    expect(find.byType(PatchEditor), findsNothing);

    // No hover tooltip on the toggle: it hides the view it sits in, and a
    // tooltip fading out in a hidden view would freeze on screen.
    expect(
        find.ancestor(
            of: find.byKey(const Key('advanced-toggle')),
            matching: find.byType(Tooltip)),
        findsNothing);
    await tester.tap(find.byKey(const Key('advanced-toggle')));
    await tester.pump();
    expect(find.byType(PatchEditor), findsOneWidget);
    expect(find.text('SIGNAL PATH'), findsNothing);

    // Other workspaces and back: still advanced.
    await tester.tap(find.text('STUDIO'));
    await tester.pump();
    await tester.tap(find.text('PEDALS'));
    await tester.pump();
    expect(find.byType(PatchEditor), findsOneWidget);

    await tester.tap(find.byKey(const Key('advanced-toggle')));
    await tester.pump();
    expect(find.text('SIGNAL PATH'), findsOneWidget);
    expect(find.byType(PatchEditor), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
