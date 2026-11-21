import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  final defaults = <String, Map<String, Object>>{
    'compressor': {
      'threshold_db': -24.0,
      'ratio': 4.0,
      'attack_ms': 10.0,
      'release_ms': 150.0,
      'level_db': 0.0,
      'mix': 1.0,
      'auto_makeup': true
    },
    'gate': {
      'threshold_db': -50.0,
      'hysteresis_db': 6.0,
      'hold_ms': 30.0,
      'release_ms': 200.0,
      'range_db': 25.0
    },
    'eq': {'low_db': 0.0, 'mid_db': 0.0, 'high_db': 0.0},
    'echo': {'time_ms': 375.0, 'feedback': .4, 'mix': .3, 'duck': 0.0},
  };
  final labels = {
    'compressor': 'COMPRESSOR',
    'gate': 'GATE',
    'eq': 'EQ',
    'echo': 'DELAY'
  };

  for (final type in defaults.keys) {
    testWidgets('menu adds $type with defaults and a valid document',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final document = PatchDocument();
      await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: PatchEditor(document: document))));
      await tester.tap(find.text('+ ADD NODE'));
      await tester.pumpAndSettle();
      expect(find.text('DELAY LINE'), findsOneWidget);
      expect(find.text('Dynamics & EQ'), findsOneWidget);
      await tester.tap(find.text(labels[type]!));
      await tester.pumpAndSettle();
      expect(document.validate(), isNull);
      expect(document.processors['3'], {'type': type, ...defaults[type]!});
      expect(tester.takeException(), isNull);
    });
  }

  PatchDocument with_(Map<String, dynamic> native) {
    final doc = PatchDocument();
    doc.nodes[1]['inputs'] = [3];
    doc.nodes.add({
      'id': 3,
      'inputs': [1],
      'processor': {'type': 'external'}
    });
    doc.processors['3'] = native;
    return doc;
  }

  test('out-of-range values are rejected', () {
    final bad = <Map<String, dynamic>>[
      {'type': 'compressor', ...defaults['compressor']!, 'ratio': 21.0},
      {'type': 'gate', ...defaults['gate']!, 'threshold_db': -5.0},
      {'type': 'eq', ...defaults['eq']!, 'mid_db': 13.0},
      {'type': 'echo', ...defaults['echo']!, 'feedback': .95},
      {'type': 'reverb', 'decay_seconds': 2.0, 'mix': 1.5},
      {'type': 'reverb', 'decay_seconds': 2.0, 'duck': -.1},
    ];
    for (final native in bad) {
      expect(with_(native).validate(), isNotNull, reason: '$native');
    }
  });

  test('valid new nodes and old reverb validate', () {
    for (final type in defaults.keys) {
      expect(with_({'type': type, ...defaults[type]!}).validate(), isNull);
    }
    expect(with_({'type': 'reverb', 'decay_seconds': 2.5}).validate(), isNull);
    expect(
        with_({'type': 'reverb', 'decay_seconds': 2.5, 'mix': .4, 'duck': .5})
            .validate(),
        isNull);
  });

  test('live fields include the new parameters', () {
    final f = PatchLiveController.fields;
    expect(f['compressor'], {
      'enabled',
      'threshold_db',
      'ratio',
      'attack_ms',
      'release_ms',
      'level_db',
      'mix'
    });
    expect(f['eq'], {'enabled', 'low_db', 'mid_db', 'high_db'});
    expect(f['gate'], {
      'enabled',
      'threshold_db',
      'hysteresis_db',
      'hold_ms',
      'release_ms',
      'range_db'
    });
    expect(f['echo'], {'enabled', 'time_ms', 'feedback', 'mix', 'duck'});
    expect(f['reverb'], {'enabled', 'decay_seconds', 'mix', 'duck'});
  });
}
