import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

Map<String, dynamic> chain(List<(int, Map<String, dynamic>)> stages,
    {Map<String, dynamic>? calibration}) {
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
    final graphType = p['graph'] as String?;
    nodes.add({
      'id': id,
      'inputs': [previous],
      'processor': {'type': graphType ?? 'external'},
    });
    if (graphType == null) processors['$id'] = p;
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
    if (calibration != null) 'calibration': calibration,
  };
}

void main() {
  test('a simple pedalboard looks as it always did', () {
    final view = BoardView.fromDocument(chain([
      (10, {'type': 'compressor', 'enabled': true}),
      (3, {'graph': 'gain'}),
      (
        20,
        {
          'type': 'nam',
          'path': 'd.nam',
          'drive': {'drive_db': 0}
        }
      ),
      (4, {'graph': 'gain'}),
      (
        21,
        {
          'type': 'nam',
          'path': 'a.nam',
          'amp': {'bass_db': 0}
        }
      ),
      (22, {'type': 'cabinet', 'path': 'c.wav'}),
      (45, {'type': 'reverb', 'enabled': false}),
    ], calibration: {
      'input_gain': 3,
      'handoff_gain': 4
    }));
    expect(view.pedals.map((p) => p.effect),
        [EffectKind.compressor, EffectKind.reverb]);
    expect(view.pedals.every((p) => p.number == null && p.position == null),
        isTrue);
    expect(view.pedals.last.enabled, isFalse);
    expect(view.rack.map((r) => r.label), ['DRIVE', 'AMP', 'CAB']);
    expect(view.extras, isEmpty, reason: 'calibration gains are hidden');
    expect(view.custom, isFalse);
  });

  test('a hand-built patch numbers duplicates and tags positions', () {
    final view = BoardView.fromDocument(chain([
      (5, {'type': 'compressor'}),
      (6, {'type': 'compressor'}),
      (7, {'type': 'nam', 'path': 'a1.nam'}),
      (8, {'type': 'cabinet', 'path': 'c1.wav'}),
      (9, {'type': 'compressor'}),
      (11, {'type': 'reverb'}),
      (
        12,
        {
          'type': 'nam',
          'path': 'a2.nam',
          'amp': {'bass_db': 0}
        }
      ),
      (13, {'type': 'reverb'}),
      (14, {'type': 'fuzz'}),
      (15, {'graph': 'gain'}),
    ]));
    expect(view.pedals.map((p) => '${p.effect.name}#${p.number}'), [
      'compressor#1',
      'compressor#2',
      'compressor#3',
      'reverb#1',
      'reverb#2',
    ]);
    expect(view.pedals.map((p) => p.position), [
      'BEFORE AMP 1',
      'BEFORE AMP 1',
      'AFTER AMP 1',
      'AFTER AMP 1',
      'AFTER AMP 2',
    ]);
    expect(view.rack.map((r) => r.label), ['AMP 1', 'CAB', 'AMP 2']);
    expect(view.extras, ['FUZZ', 'GAIN']);
    expect(view.custom, isTrue);
  });

  test('parallel paths are flagged for the PATCH LAB tile', () {
    final doc = chain([
      (5, {'type': 'chorus'})
    ]);
    final nodes = (doc['graph'] as Map)['nodes'] as List;
    // Input feeds both the chorus and a mixer that joins them.
    nodes.insert(2, {
      'id': 30,
      'inputs': [1, 5],
      'processor': {'type': 'mixer'}
    });
    (nodes.last as Map)['inputs'] = [30];
    final view = BoardView.fromDocument(doc);
    expect(view.splits, isTrue);
    expect(view.custom, isTrue);
    expect(view.extras, ['MIXER']);
  });
}
