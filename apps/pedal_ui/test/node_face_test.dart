import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

PatchDocument rig() {
  final doc = PatchDocument();
  doc.data = {
    'version': 1,
    'sample_rate': 48000,
    'graph': {
      'version': 1,
      'nodes': [
        {
          'id': 1,
          'inputs': [],
          'processor': {'type': 'input'}
        },
        {
          'id': 3,
          'inputs': [1],
          'processor': {'type': 'gain', 'db': 0.0}
        },
        {
          'id': 21,
          'inputs': [3],
          'processor': {'type': 'external'}
        },
        {
          'id': 45,
          'inputs': [21],
          'processor': {'type': 'external'}
        },
        {
          'id': 46,
          'inputs': [45],
          'processor': {'type': 'external'}
        },
        {
          'id': 32,
          'inputs': [46],
          'key': 1,
          'processor': {'type': 'external'}
        },
        {
          'id': 50,
          'inputs': [32],
          'processor': {'type': 'external'}
        },
        {
          'id': 2,
          'inputs': [50],
          'processor': {'type': 'output'}
        },
      ],
    },
    'processors': {
      '21': {
        'type': 'nam',
        'path': 'home/me/models/ENGL-SAVAGE-RED-RHYTHM-2-383696.nam',
        'input': 'left',
        'amp': {
          'bass_db': 0.0,
          'mid_db': -2.0,
          'treble_db': 1.0,
          'volume_db': 0.0
        },
      },
      '45': {
        'type': 'reverb',
        'decay_seconds': 2.5,
        'mix': 0.25,
        'enabled': true
      },
      '46': {
        'type': 'reverb',
        'decay_seconds': 6.0,
        'mix': 0.4,
        'enabled': false
      },
      '32': {
        'type': 'gate',
        'threshold_db': -50.0,
        'hysteresis_db': 6.0,
        'hold_ms': 30.0,
        'release_ms': 200.0,
        'range_db': 25.0,
      },
      '50': {
        'type': 'fuzz',
        'drive_db': 18.0,
        'bias': 0.0,
        'tone': 0.5,
        'mix': 1.0,
        'output_db': 0.0
      },
    },
    'calibration': {'input_gain': 3, 'handoff_gain': 4},
  };
  return doc;
}

void main() {
  test('nodes say what they are and how they are set', () {
    final doc = rig();
    final view = BoardView.fromDocument(doc.data);
    NodeFace face(int id) =>
        nodeFace(doc, doc.nodes.firstWhere((n) => n['id'] == id) as Map,
            view: view);

    expect(face(3).title, 'INPUT LEVEL');
    expect(face(1).title, 'INPUT');

    final amp = face(21);
    expect(amp.title, 'AMP');
    expect(amp.summary, 'ENGL SAVAGE RED RHYTHM 2 · B 0 M -2 T 1');
    expect(amp.icon, Mdi.amplifier);
    expect(face(45).icon, Mdi.blurRadial);
    expect(face(50).icon, Mdi.squareWave);

    final first = face(45), second = face(46);
    expect((first.title, first.number, first.on), ('REVERB', 1, true));
    expect((second.number, second.on, second.switchable), (2, false, true));
    expect(first.summary, '2.5 s · mix 25%');

    expect(face(32).summary, '-50 dB · listens to INPUT');
    expect(face(32).color, NodeColors.utility);

    final fuzz = face(50);
    expect((fuzz.title, fuzz.color, fuzz.switchable),
        ('FUZZ', NodeColors.creative, false));
    expect(fuzz.summary, '+18 dB · tone 50%');
  });
}
