import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Map<String, dynamic> chain(List<(int, Map<String, dynamic>)> stages) {
  final nodes = <Map<String, dynamic>>[
    {
      'id': 1,
      'inputs': [],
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

Map<String, dynamic> simple() => chain([
      (10, {'type': 'compressor', 'enabled': true}),
      (
        21,
        {
          'type': 'nam',
          'path': '/x/amp.nam',
          'amp': {'bass_db': 1.0}
        }
      ),
      (22, {'type': 'cabinet', 'path': '/x/cab.wav'}),
      (45, {'type': 'reverb', 'enabled': true}),
    ]);

Map<String, dynamic> custom() => chain([
      (5, {'type': 'reverb', 'enabled': true}),
      (
        7,
        {
          'type': 'nam',
          'path': '/x/a1.nam',
          'amp': {'bass_db': 0.0}
        }
      ),
      (11, {'type': 'reverb', 'enabled': true}),
      (
        12,
        {
          'type': 'nam',
          'path': '/x/a2.nam',
          'amp': {'bass_db': 0.0}
        }
      ),
      (14, {'type': 'fuzz'}),
    ]);

List<int> order(PatchDocument doc) {
  final ids = <int>[];
  var at = doc.nodes.cast<Map>().firstWhere((n) => n['id'] == 2);
  while ((at['inputs'] as List).isNotEmpty) {
    final id = (at['inputs'] as List).first as int;
    ids.add(id);
    at = doc.nodes.cast<Map>().firstWhere((n) => n['id'] == id);
  }
  return ids.reversed.skip(1).toList();
}

class Calls {
  final toggled = <int>[];
  final selected = <String>[];
  var opened = 0;
}

Future<Calls> pumpBoard(WidgetTester tester, BoardView view,
    {bool patchMode = false}) async {
  tester.view.physicalSize = const Size(1280, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final calls = Calls();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SplitPedalboard(
        view: view,
        patchMode: patchMode,
        snapshot: EngineSnapshot.fromJson(
            const {'gate_visible': false, 'compressor_visible': false}),
        selected: null,
        pedalSize: pedalSizes[1],
        onSelect: calls.selected.add,
        onEffectToggle: (effect, bypassed) async {},
        onSlotToggle: (slot, bypassed) async {},
        onCabinetToggle: (bypassed) async {},
        onAdd: () {},
        onAddNam: (_) {},
        onPedalSize: (_) {},
        onNodeToggle: calls.toggled.add,
        onOpenPatchLab: () => calls.opened++,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return calls;
}

void main() {
  testWidgets('a compiled-style document looks like today', (tester) async {
    await pumpBoard(tester, BoardView.fromDocument(simple()), patchMode: true);
    expect(
        find.byKey(const ValueKey('board-effect:compressor')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-effect:reverb')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-amp')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-cab')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-patch-lab')), findsNothing);
    expect(find.textContaining('#'), findsNothing);
    expect(find.textContaining('AMP'), findsWidgets);
    expect(find.textContaining('BEFORE'), findsNothing);
    expect(find.textContaining('AFTER'), findsNothing);
  });

  testWidgets('duplicates are numbered, tagged, and the tile opens Patch Lab',
      (tester) async {
    final calls = await pumpBoard(tester, BoardView.fromDocument(custom()),
        patchMode: true);
    expect(find.text("#1"), findsOneWidget);
    expect(find.text("#2"), findsOneWidget);
    expect(find.text('BEFORE AMP 1'), findsOneWidget);
    expect(find.text('AFTER AMP 1'), findsOneWidget);
    expect(find.text('AFTER AMP 2'), findsNothing);
    expect(find.byKey(const ValueKey('board-node:11')), findsOneWidget);
    expect(find.text('AMP 1'), findsOneWidget);
    expect(find.text('AMP 2'), findsOneWidget);
    expect(find.text('ADD AN AMP CAPTURE'), findsNothing);
    expect(find.text('+1 NODES'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-patch-lab')));
    expect(calls.opened, 1);
    // Footswitch on the second reverb reports its node.
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('board-node:11')),
        matching: find.text('ON')));
    expect(calls.toggled, [11]);
  });

  test('a footswitch flips enabled in the document', () {
    final doc = PatchDocument()..data = simple();
    var notified = 0;
    doc.addListener(() => notified++);
    doc.toggleNode(45);
    expect(doc.processors['45']['enabled'], isFalse);
    doc.toggleNode(45);
    expect(doc.processors['45']['enabled'], isTrue);
    expect(notified, 2);
  });

  test('a pedal node feeds its own values to the deck panel', () {
    final doc = PatchDocument()..data = custom();
    doc.processors['11'] = {
      'type': 'reverb',
      'decay_seconds': 4.0,
      'mix': .3,
      'enabled': false
    };
    final base = EngineSnapshot.fromJson(const {
      'reverb_mix': .9,
      'reverb_decay_seconds': 1.0,
      'reverb_enabled': true,
      'reverb_duck': .5,
    });
    final snap = nodeSnapshot(base, EffectKind.reverb, doc.processors['11']);
    expect(snap.reverbMix, closeTo(.3, 1e-9));
    expect(snap.reverbDecaySeconds, 4.0);
    expect(snap.reverbEnabled, isFalse);
    // Left out of the document means the engine's default, not the board's.
    expect(snap.reverbDuck, 0.0);
    final harmony = nodeSnapshot(base, EffectKind.harmonizer,
        {'type': 'harmony', 'key': 3, 'scale': 1, 'steps': -2, 'mix': .4});
    expect(harmony.harmonizerKey, 3);
    expect(harmony.harmonizerInterval, -2);
  });

  test('deck controls edit the node they belong to', () {
    final doc = PatchDocument()..data = custom();
    var notified = 0;
    doc.addListener(() => notified++);
    doc.setNodeControl(11, EffectKind.reverb, 'reverb_mix', .7);
    expect(doc.processors['11']['mix'], .7);
    expect(doc.processors['5'].containsKey('mix'), isFalse);
    doc.setNodeEnabled(11, false);
    expect(doc.processors['11']['enabled'], isFalse);
    doc.processors['30'] = <String, dynamic>{'type': 'harmony'};
    doc.nodes.add({
      'id': 30,
      'inputs': [14],
      'processor': {'type': 'external'}
    });
    doc.setNodeControl(30, EffectKind.harmonizer, 'harmonizer_interval', 2.6);
    expect(doc.processors['30']['steps'], 3);
    doc.processors['31'] = <String, dynamic>{'type': 'compressor'};
    doc.nodes.add({
      'id': 31,
      'inputs': [30],
      'processor': {'type': 'external'}
    });
    doc.setNodeControl(31, EffectKind.compressor, 'compressor_auto_makeup', 1);
    expect(doc.processors['31']['auto_makeup'], isTrue);
    expect(notified, 4);
  });

  test('removing a chain pedal reconnects the chain', () {
    final doc = PatchDocument()..data = simple();
    expect(doc.removeChainNode(10), isTrue);
    expect(order(doc), [21, 22, 45]);
    expect(doc.processors.containsKey('10'), isFalse);
    expect(doc.removeChainNode(45), isTrue);
    expect(order(doc), [21, 22]);
  });

  test('a node on a split is not removed', () {
    final doc = PatchDocument()..data = custom();
    // A parallel branch from the same source as the first reverb.
    doc.nodes.add({
      'id': 30,
      'inputs': [1],
      'processor': {'type': 'external'}
    });
    doc.processors['30'] = {'type': 'chorus'};
    expect(doc.onSplit(5), isTrue);
    expect(doc.removeChainNode(5), isFalse);
    expect(doc.processors.containsKey('5'), isTrue);
  });

  test('adding a utility goes before the first amp, effects before Output', () {
    final doc = PatchDocument()..data = custom();
    final gate = doc.insertChainNode(EffectKind.gate);
    expect(order(doc), [5, gate, 7, 11, 12, 14]);
    expect(doc.processors['$gate']['type'], 'gate');
    final chorus = doc.insertChainNode(EffectKind.chorus);
    expect(order(doc), [5, gate, 7, 11, 12, 14, chorus]);
    expect(doc.processors['$chorus']['rate_hz'], .8);
    // With no amp, a utility also lands before Output.
    final bare = PatchDocument()
      ..data = chain([
        (5, {'type': 'reverb'})
      ]);
    final dehiss = bare.insertChainNode(EffectKind.dehiss);
    expect(order(bare), [5, dehiss]);
  });
}
