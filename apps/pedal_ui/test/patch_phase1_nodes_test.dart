import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  final defaults = <String, Map<String, Object>>{
    'dehiss': {'threshold_db': -58.0, 'frequency_hz': 4000.0, 'range_db': 18.0},
    'demud': {'threshold_db': -3.0, 'frequency_hz': 250.0, 'range_db': 6.0},
    'harmony': {'key': 0, 'scale': 0, 'steps': 2, 'mix': .5},
  };
  final labels = {'dehiss': 'DEHISS', 'demud': 'DE-MUD', 'harmony': 'HARMONY'};

  for (final type in defaults.keys) {
    testWidgets('menu adds $type with defaults', (tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final document = PatchDocument();
      await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: PatchEditor(document: document))));
      await tester.tap(find.text('+ ADD NODE'));
      await tester.pumpAndSettle();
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

  Map<String, dynamic> nam([Map<String, dynamic> extra = const {}]) =>
      {'type': 'nam', 'path': 'a.nam', 'input': 'average', ...extra};

  test('out-of-range values are rejected', () {
    final bad = <Map<String, dynamic>>[
      {'type': 'dehiss', ...defaults['dehiss']!, 'threshold_db': -20.0},
      {'type': 'dehiss', ...defaults['dehiss']!, 'frequency_hz': 9000.0},
      {'type': 'demud', ...defaults['demud']!, 'range_db': 13.0},
      {'type': 'harmony', ...defaults['harmony']!, 'key': 12},
      {'type': 'harmony', ...defaults['harmony']!, 'scale': 6},
      {'type': 'harmony', ...defaults['harmony']!, 'steps': 8},
      {'type': 'harmony', ...defaults['harmony']!, 'mix': 1.1},
    ];
    for (final native in bad) {
      expect(with_(native).validate(), isNotNull, reason: '$native');
    }
    for (final type in defaults.keys) {
      expect(with_({'type': type, ...defaults[type]!}).validate(), isNull);
    }
  });

  test('nam amp and drive objects', () {
    expect(with_(nam()).validate(), isNull);
    final amp = {
      'bass_db': 0.0,
      'mid_db': 0.0,
      'treble_db': 0.0,
      'volume_db': 0.0,
      'tight_hz': 0.0
    };
    final drive = {'drive_db': 0.0, 'mix': 1.0, 'level_db': 0.0, 'align': true};
    expect(with_(nam({'amp': amp, 'normalize': true})).validate(), isNull);
    expect(with_(nam({'drive': drive})).validate(), isNull);
    expect(with_(nam({'amp': amp, 'drive': drive})).validate(), isNotNull);
    expect(
        with_(nam({
          'amp': {...amp, 'bass_db': 13.0}
        })).validate(),
        isNotNull);
    expect(
        with_(nam({
          'amp': {...amp, 'tight_hz': 10.0}
        })).validate(),
        isNotNull);
    expect(
        with_(nam({
          'drive': {...drive, 'mix': 2.0}
        })).validate(),
        isNotNull);
  });

  testWidgets('NAM role switch writes nested objects', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final document = PatchDocument();
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PatchEditor(document: document))));
    await tester.tap(find.text('+ ADD NODE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('NAM'));
    await tester.pumpAndSettle();
    document.processors['3']['path'] = 'a.nam';
    await tester.tap(find.byTooltip('Show connection cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AMP'));
    await tester.pumpAndSettle();
    expect(document.processors['3']['amp'], {
      'bass_db': 0.0,
      'mid_db': 0.0,
      'treble_db': 0.0,
      'volume_db': 0.0,
      'tight_hz': 0.0
    });
    expect(document.validate(), isNull);
    await tester.tap(find.text('DRIVE'));
    await tester.pumpAndSettle();
    expect(document.processors['3'].containsKey('amp'), isFalse);
    expect(document.processors['3']['drive'],
        {'drive_db': 0.0, 'mix': 1.0, 'level_db': 0.0, 'align': true});
    expect(document.validate(), isNull);
    await tester.tap(find.text('RAW'));
    await tester.pumpAndSettle();
    expect(document.processors['3'].containsKey('drive'), isFalse);
  });

  test('cabinet gain and cuts', () {
    Map<String, dynamic> cab([Map<String, dynamic> e = const {}]) =>
        {'type': 'cabinet', 'path': 'a.wav', 'duration_seconds': .2, ...e};
    expect(with_(cab()).validate(), isNull);
    expect(
        with_(cab({'gain_db': -24.0, 'low_cut_hz': 0, 'high_cut_hz': 0}))
            .validate(),
        isNull);
    expect(
        with_(cab(
                {'gain_db': 12.0, 'low_cut_hz': 20.0, 'high_cut_hz': 20000.0}))
            .validate(),
        isNull);
    for (final e in <Map<String, dynamic>>[
      {'gain_db': 13.0},
      {'low_cut_hz': 10.0},
      {'low_cut_hz': 501.0},
      {'high_cut_hz': 500.0},
      {'high_cut_hz': 20001.0},
    ]) {
      expect(with_(cab(e)).validate(), isNotNull, reason: '$e');
    }
  });

  group('sidechain key', () {
    PatchDocument gated() {
      final doc = with_({
        'type': 'gate',
        ...{
          'threshold_db': -50.0,
          'hysteresis_db': 6.0,
          'hold_ms': 30.0,
          'release_ms': 200.0,
          'range_db': 25.0
        }
      });
      return doc;
    }

    test('validation', () {
      final doc = gated();
      doc.nodes[2]['key'] = 1;
      expect(doc.validate(), isNull);
      doc.nodes[2]['key'] = 3;
      expect(doc.validate(), isNotNull);
      doc.nodes[2]['key'] = 2;
      expect(doc.validate(), isNotNull);
      doc.nodes[2]['key'] = 99;
      expect(doc.validate(), isNotNull);
    });

    testWidgets('deleting the key source clears it', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final doc = PatchDocument();
      await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: PatchEditor(document: doc))));
      await tester.tap(find.text('+ ADD NODE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GATE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('+ ADD NODE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('EQ'));
      await tester.pumpAndSettle();
      final gate = doc.nodes.firstWhere((n) => n['id'] == 3);
      final eqId = doc.nodes.firstWhere(
          (n) => doc.processors['${n['id']}']?['type'] == 'eq')['id'];
      gate['key'] = eqId;
      expect(doc.validate(), isNull);
      doc.nodes.removeWhere((n) => n['id'] == eqId);
      // Same path as the card's remove button.
      for (final n in doc.nodes) {
        if (n['key'] == eqId) n.remove('key');
      }
      expect(gate.containsKey('key'), isFalse);
    });
  });

  test('live fields', () {
    final f = PatchLiveController.fields;
    expect(
        f['dehiss'], {'enabled', 'threshold_db', 'frequency_hz', 'range_db'});
    expect(f['demud'], {'enabled', 'threshold_db', 'frequency_hz', 'range_db'});
    expect(f['harmony'], {'enabled', 'mix'});
    expect(f['cabinet'], {'enabled', 'gain_db'});
    expect(f['nam'], isNot(contains('tight_hz')));
    expect(f['nam'], containsAll(['bass_db', 'drive_db', 'level_db']));
  });
}
