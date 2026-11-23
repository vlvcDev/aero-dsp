import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

/// A rig like the phrasings set's: amp, cab and drive, plus reverb, delay,
/// gate and compressor, at everyday settings.
List<BarPedal> rig({bool reverbOn = true}) {
  Future<void> none(String _, double __) async {}
  Future<void> noSwitch(bool _) async {}
  BarPedal rack(RackKind kind, Map<String, double> values) =>
      BarPedal.rack(kind,
          on: true,
          values: values,
          setValue: none,
          setOn: noSwitch,
          open: () {});
  BarPedal effect(EffectKind e, Map<String, double> values, {bool on = true}) =>
      BarPedal(
          effect: e,
          title: e.label,
          on: on,
          values: values,
          setValue: none,
          setOn: noSwitch,
          open: () {});
  return [
    effect(EffectKind.gate, {
      'gate_threshold_db': -60,
      'gate_hysteresis_db': 6,
      'gate_hold_ms': 50,
      'gate_release_ms': 100,
      'gate_range_db': 60,
    }),
    effect(EffectKind.compressor, {
      'compressor_threshold_db': -20,
      'compressor_ratio': 4,
      'compressor_attack_ms': 10,
      'compressor_release_ms': 120,
      'compressor_mix': 1,
      'compressor_level_db': 0,
    }),
    rack(RackKind.drive,
        {'pedal_drive_db': 0, 'pedal_mix': 1, 'pedal_level_db': 0}),
    rack(RackKind.amp, {
      'amp_bass_db': 0,
      'amp_mid_db': 0,
      'amp_treble_db': 0,
      'amp_volume_db': 0,
      'amp_tight_hz': 0,
    }),
    rack(RackKind.cab, {
      'cabinet_gain_db': 0,
      'cabinet_low_cut_hz': 0,
      'cabinet_high_cut_hz': 0,
    }),
    effect(EffectKind.delay, {
      'delay_time_ms': 350,
      'delay_feedback': .35,
      'delay_mix': .2,
      'delay_duck': 0,
    }),
    effect(
        EffectKind.reverb,
        {
          'reverb_decay_seconds': 2.5,
          'reverb_mix': .25,
          'reverb_duck': 0,
        },
        on: reverbOn),
  ];
}

/// Which way a move went: a cut that comes on counts as the way it shapes
/// the sound (a high cut darkens: "lower").
String direction(BarToneMove m) {
  final now = m.pedal.values[m.key] ?? 0;
  if (now == 0 &&
      const {'cabinet_high_cut_hz', 'cabinet_low_cut_hz', 'amp_tight_hz'}
          .contains(m.key)) {
    return m.key == 'cabinet_high_cut_hz' ? 'lower' : 'raise';
  }
  return m.value > now ? 'raise' : 'lower';
}

Map<String, String> movesOf(String text, [List<BarPedal>? pedals]) => {
      for (final m in barToneMoves(text, pedals ?? rig())) m.key: direction(m),
    };

void main() {
  // "cases" were used to build the vocabulary; "held_out" were written
  // after, to measure it honestly, and are not tuned against.
  for (final (set, floor) in [('cases', .9), ('held_out', .9), ('fresh', .4)]) {
    test('the vocabulary on the phrasings set: $set', () {
      final data =
          jsonDecode(File('test/command_phrasings.json').readAsStringSync())
              as Map<String, dynamic>;
      var pass = 0, total = 0;
      final failures = <String>[];
      for (final c in (data[set] as List).cast<Map<String, dynamic>>()) {
        final adjust = (c['adjust'] as Map?)?.cast<String, String>();
        if (adjust == null) continue;
        total++;
        final want = {
          for (final MapEntry(:key, :value) in adjust.entries)
            key.split('/').last: value.split('_').first,
        };
        final got = movesOf(c['text'] as String);
        // Right if it moves something, and everything it moves is one of the
        // expected controls, the expected way.
        final right =
            got.isNotEmpty && got.entries.every((e) => want[e.key] == e.value);
        if (right) {
          pass++;
        } else {
          failures.add('${c['text']}: got $got, want $want');
        }
      }
      // ignore: avoid_print
      print(
          'tone vocabulary, $set: $pass/$total right\n  ${failures.join('\n  ')}');
      expect(pass / total, greaterThanOrEqualTo(floor));
    });
  }

  test('modifiers: too, less, not enough, a bit, way', () {
    expect(movesOf('brighter'), {'amp_treble_db': 'raise'});
    expect(movesOf('too bright'), {'amp_treble_db': 'lower'});
    expect(movesOf('less bright'), {'amp_treble_db': 'lower'});
    expect(movesOf('not bright enough'), {'amp_treble_db': 'raise'});
    expect(movesOf('too fizzy'), {'amp_treble_db': 'lower'},
        reason: 'a complaint is fixed, "too" or not');
    final small = barToneMoves('a bit brighter', rig()).single.value;
    final big = barToneMoves('way brighter', rig()).single.value;
    expect(big, greaterThan(small));
  });

  test('a named unit scopes volume and length words', () {
    expect(movesOf('the delay is too loud'), {'delay_mix': 'lower'});
    expect(
        movesOf('make the reverb longer'), {'reverb_decay_seconds': 'raise'});
    expect(movesOf('louder'), {'amp_volume_db': 'raise'});
    expect(movesOf('more distortion'), {'pedal_drive_db': 'raise'},
        reason: 'gain, not the drive pedal\'s level');
  });

  test('a pedal that is off is switched on when brought in', () {
    final m = barToneMoves('more space', rig(reverbOn: false)).single;
    expect(m.key, 'reverb_mix');
    expect(m.turnOn, isTrue);
    expect(barToneMoves('drier', rig(reverbOn: false)).single.turnOn, isFalse);
  });

  test('contradictions cancel; unknown words do nothing', () {
    expect(movesOf('brighter but darker'), isEmpty);
    expect(movesOf('open the riff vault'), isEmpty);
    expect(movesOf('slapback').keys,
        containsAll(['delay_time_ms', 'delay_feedback', 'delay_mix']));
  });
}
