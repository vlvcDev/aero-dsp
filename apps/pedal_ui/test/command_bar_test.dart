import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

BarCommand command(String title,
        {String path = '', List<String> aliases = const []}) =>
    BarCommand(
        id: title,
        title: title,
        section: 'GO TO',
        icon: Icons.circle,
        path: path,
        aliases: aliases,
        run: () {});

BarPedal pedal(EffectKind effect, Map<String, double> values,
        {bool on = true, List<(String, double)>? set, List<bool>? toggles}) =>
    BarPedal(
      effect: effect,
      title: effect.label,
      on: on,
      values: values,
      setValue: (control, value) async => set?.add((control, value)),
      setOn: (on) async => toggles?.add(on),
      open: () {},
    );

final reverbValues = {
  'reverb_decay_seconds': 2.5,
  'reverb_mix': .25,
  'reverb_duck': 0.0,
};

/// A fake engine with one reverb on the board.
class BarClient extends ControlClient {
  BarClient() : super(socketPath: '/nonexistent/command-bar-test.sock');
  final controls = <(String, double)>[];
  final bypass = <(EffectKind, bool)>[];
  final loaded = <String>[];

  /// A stand-in sentence model: every text means [meaning]'s vector.
  List<double>? meaning;
  final embedded = <String>[];

  @override
  Future<List<List<double>>> embedTexts(List<String> texts) async {
    embedded.addAll(texts);
    final v = meaning;
    if (v == null) throw EngineException('no model');
    return [for (final _ in texts) v];
  }

  @override
  Future<List<PresetSummary>> listPresets() async => const [
        PresetSummary(
            id: 'p-crunch', name: 'Crunch Rhythm', preModel: null, model: null),
      ];

  @override
  Future<void> loadPreset(String id) async => loaded.add(id);

  @override
  Future<void> connect() async {}

  @override
  Future<void> setControl(String control, double value) async =>
      controls.add((control, value));

  @override
  Future<void> setEffectBypass(EffectKind effect, bool bypassed) async =>
      bypass.add((effect, bypassed));

  @override
  Future<Map<String, dynamic>> patchRequest(String type,
      [Map<String, Object?> payload = const {}]) async {
    if (type == 'rig_document') {
      return {
        'document': jsonDecode(jsonEncode({
          'version': 1,
          'sample_rate': 48000,
          'graph': {
            'version': 1,
            'nodes': [
              {
                'id': 1,
                'inputs': <int>[],
                'processor': {'type': 'input'}
              },
              {
                'id': 45,
                'inputs': [1],
                'processor': {'type': 'external'}
              },
              {
                'id': 2,
                'inputs': [45],
                'processor': {'type': 'output'}
              },
            ],
          },
          'processors': {
            '45': {
              'type': 'reverb',
              'decay_seconds': 2.5,
              'mix': .25,
              'enabled': true
            },
          },
        })),
        'directory': '/',
        'custom': false,
      };
    }
    return {};
  }
}

void main() {
  group('search', () {
    final commands = [
      command('Chords', path: 'Practice', aliases: ['chord library']),
      command('Scales', path: 'Practice', aliases: ['modes']),
      command('Practice'),
      command('Riff Vault', aliases: ['takes']),
      command('Reverb presets'),
    ];
    List<String> titles(String q, [List<String> recent = const []]) =>
        [for (final c in barSearch(q, commands, recent)) c.title];

    test('a name or its start comes first', () {
      expect(titles('chords').first, 'Chords');
      expect(titles('cho').first, 'Chords');
      expect(titles('scal').first, 'Scales');
    });

    test('word starts, initials and letters in order match too', () {
      expect(titles('prac ch').first, 'Chords');
      expect(titles('rv').first, 'Riff Vault');
      expect(titles('rfvlt'), contains('Riff Vault'));
      expect(titles('modes').first, 'Scales');
    });

    test('nothing matches nonsense', () {
      expect(titles('zzqx'), isEmpty);
    });

    test('a partial pedal name ranks with screens, by the match', () {
      final p = pedal(EffectKind.chorus,
          {'chorus_rate_hz': 1, 'chorus_depth': .3, 'chorus_mix': .5});
      final mixed = barSearch('ch', [
        ...barPedalCommands('ch', [p]),
        ...commands
      ], const []);
      expect(mixed.first.title, 'Chords');
      expect(barNamesPedal('ch', [p]), isFalse);
      expect(barNamesPedal('chorus mix', [p]), isTrue);
    });

    test('the current screen\'s commands rank a little higher', () {
      final mixed = [
        command('Riff Vault'),
        const BarCommand(
            id: 'rec',
            title: 'Record a take',
            section: 'STUDIO',
            icon: Icons.circle),
      ];
      expect(barSearch('r', mixed, const [])[0].title, 'Riff Vault');
      expect(barSearch('r', mixed, const [], here: {'STUDIO'})[0].title,
          'Record a take');
    });

    test('recent commands come first, and lift a match', () {
      expect(titles('', ['Riff Vault']).first, 'Riff Vault');
      expect(titles('r', ['Reverb presets']).first, 'Reverb presets');
    });
  });

  group('pedal commands', () {
    test('"reverb mix 30" previews 30% and sets 0.30', () async {
      final set = <(String, double)>[];
      final result = barPedalCommands(
          'reverb mix 30', [pedal(EffectKind.reverb, reverbValues, set: set)]);
      expect(result, hasLength(1));
      final c = result.single;
      expect(c.title, 'REVERB › Mix');
      expect(c.value, '25%');
      expect(c.change, '30%');
      expect(c.preview!['reverb_mix'], closeTo(.30, 1e-9));
      expect(c.highlight, {'reverb_mix'});
      await c.run!();
      expect(set.single.$1, 'reverb_mix');
      expect(set.single.$2, closeTo(.30, 1e-9));
    });

    test('names, units and steps read in the control\'s own terms', () {
      final delay = {
        'delay_time_ms': 350.0,
        'delay_feedback': .3,
        'delay_mix': .2,
        'delay_duck': 0.0
      };
      Map<String, double>? preview(String q) =>
          barPedalCommands(q, [pedal(EffectKind.delay, delay)])
              .where((c) => c.preview != null)
              .firstOrNull
              ?.preview;
      expect(preview('delay time 1.5 s')!['delay_time_ms'], 1500);
      expect(preview('echo time 500ms')!['delay_time_ms'], 500);
      expect(preview('delay mix up 10')!['delay_mix'], closeTo(.3, 1e-9));
      expect(preview('delay time 99999')!['delay_time_ms'], 1800,
          reason: 'clamped to the range');
      expect(preview('delay feedback lots'), isNull);
    });

    test('bipolar controls take a sign as the setting', () {
      final eq = {'eq_low_db': 0.0, 'eq_mid_db': 2.0, 'eq_high_db': 0.0};
      final c =
          barPedalCommands('eq mid -3', [pedal(EffectKind.eq, eq)]).single;
      expect(c.preview!['eq_mid_db'], -3);
    });

    test('choices are picked by name', () {
      final harmony = {
        'harmonizer_key': 0.0,
        'harmonizer_scale': 0.0,
        'harmonizer_interval': 2.0,
        'harmonizer_mix': .5,
      };
      final c = barPedalCommands(
          'harmony key d', [pedal(EffectKind.harmonizer, harmony)]).single;
      expect(c.change, 'D');
      expect(c.preview!['harmonizer_key'], 2);
    });

    test('on, off and a bare name', () async {
      final toggles = <bool>[];
      final p = pedal(EffectKind.reverb, reverbValues, toggles: toggles);
      final off = barPedalCommands('verb off', [p]).single;
      expect(off.change, 'OFF');
      await off.run!();
      expect(toggles, [false]);

      expect([
        for (final c in barPedalCommands('rev', [p])) c.title
      ], [
        'REVERB › Open controls',
        'REVERB › Turn off'
      ], reason: 'a partial name only opens and switches');
      final bare = barPedalCommands('reverb', [p]);
      expect(bare.first.title, 'REVERB › Open controls');
      expect(bare[1].title, 'REVERB › Turn off');
      expect([for (final c in bare.skip(2)) c.title],
          ['REVERB › Decay', 'REVERB › Mix', 'REVERB › Duck']);
      expect(bare.last.fill, 'reverb duck ');
      expect(barPedalCommands('chords', [p]), isEmpty);
    });
  });

  group('in the app', () {
    Future<BarClient> pumpApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = BarClient();
      await tester.pumpWidget(PedalApp(client: client));
      client.ingestState({
        'preset': 'Test',
        'reverb_enabled': true,
        'reverb_mix': .25,
        'reverb_decay_seconds': 2.5,
        'model': '/models/amp.nam',
        'amp_bass_db': 0.0,
        'amp_mid_db': 0.0,
        'amp_treble_db': -2.0,
        'amp_volume_db': 0.0,
        'amp_tight_hz': 120.0,
      });
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      return client;
    }

    Future<void> openBar(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('command-bar')), findsOneWidget);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('"/" opens the bar; Esc closes it', (tester) async {
      await pumpApp(tester);
      await openBar(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('command-bar')), findsNothing);
      await finish(tester);
    });

    testWidgets('a screen opens from the bar', (tester) async {
      await pumpApp(tester);
      await openBar(tester);
      await tester.enterText(
          find.byKey(const ValueKey('command-bar-input')), 'scales');
      await tester.pump();
      expect(find.byKey(const ValueKey('command-bar-row-go.practice.scales')),
          findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('command-bar')), findsNothing);
      expect(find.byType(ScaleWorkspace), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a pedal change is previewed on its controls, then set',
        (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await tester.enterText(
          find.byKey(const ValueKey('command-bar-input')), 'reverb mix 40');
      await tester.pump();
      expect(find.text('→ 40%'), findsOneWidget);
      expect(find.byKey(const ValueKey('command-bar-preview')), findsOneWidget);
      expect(find.text('REVERB PARAMETERS'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(client.controls.single.$1, 'reverb_mix');
      expect(client.controls.single.$2, closeTo(.4, 1e-9));
      await finish(tester);
    });

    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(
          find.byKey(const ValueKey('command-bar-input')), text);
      await tester.pump();
    }

    Future<void> enter(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    testWidgets('the amp\'s knobs, with the amp\'s own controls as preview',
        (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'amp treble -4');
      expect(find.text('→ -4 dB'), findsOneWidget);
      expect(find.text('AMP PARAMETERS'), findsOneWidget);
      await enter(tester);
      expect(client.controls.single, ('amp_treble_db', -4.0));
      expect(find.text('AMP treble -4 dB'), findsOneWidget,
          reason: 'an undo snackbar names the change');

      await openBar(tester);
      await type(tester, 'amp tight off');
      expect(find.text('→ off'), findsOneWidget);
      await enter(tester);
      expect(client.controls.last, ('amp_tight_hz', 0.0));
      await finish(tester);
    });

    testWidgets('the preview\'s controls work in place', (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'reverb');
      expect(find.byKey(const ValueKey('command-bar-preview')), findsOneWidget);
      final knob = find.byKey(const ValueKey('deck-knob-reverb_decay_seconds'));
      expect(knob, findsOneWidget);
      await tester.drag(knob, const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(client.controls.single.$1, 'reverb_decay_seconds');
      expect(client.controls.single.$2, greaterThan(2.5));
      expect(find.byKey(const ValueKey('command-bar')), findsOneWidget,
          reason: 'the bar stays open');

      await tester
          .tap(find.byKey(const ValueKey('command-bar-preview-switch')));
      await tester.pumpAndSettle();
      expect(client.bypass.single, (EffectKind.reverb, true));
      expect(find.text('BYPASS'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a change made by hand in the preview is not made again',
        (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'amp treble -4');
      await tester.drag(find.byKey(const ValueKey('deck-knob-amp_treble_db')),
          const Offset(0, -40));
      await tester.pumpAndSettle();
      expect(client.controls.single.$1, 'amp_treble_db');
      final byHand = client.controls.length;
      await enter(tester);
      expect(client.controls.length, byHand,
          reason: 'Enter just closes when the outlined control was set');
      await finish(tester);
    });

    testWidgets('describing words suggest changes; Enter applies them all',
        (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'darker and more space');
      expect(find.textContaining('Apply all'), findsOneWidget);
      expect(find.text('SUGGESTED CHANGES'), findsOneWidget);
      await enter(tester);
      expect(client.controls.map((c) => c.$1),
          containsAll(['amp_treble_db', 'reverb_mix']));
      expect(find.text('“darker and more space”'), findsOneWidget,
          reason: 'one undo step for the request');
      await finish(tester);
    });

    /// Lets the phrase vectors load (real time) and the pause pass.
    Future<void> settleSense(WidgetTester tester, BarClient client) async {
      for (var i = 0; i < 40 && client.embedded.isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump();
    }

    testWidgets('wording the vocabulary lacks is placed by meaning',
        (tester) async {
      final client = await pumpApp(tester);
      final examples = barDecodeVectors(jsonDecode(
              File('assets/command_bar/examples.json').readAsStringSync())
          as Map<String, dynamic>);
      client.meaning = examples['too much treble'];
      barForgetCommandVectors();
      addTearDown(barForgetCommandVectors);
      final load = barLoadExampleVectors;
      barForgetExampleVectors();
      barLoadExampleVectors = () async => examples;
      addTearDown(() {
        barLoadExampleVectors = load;
        barForgetExampleVectors();
      });
      await openBar(tester);
      await type(tester, 'zork the frobnicator');
      expect(find.text('SUGGESTED CHANGES'), findsNothing);
      // The model is asked once typing pauses.
      await settleSense(tester, client);
      expect(client.embedded.first, 'zork the frobnicator');
      expect(find.text('SUGGESTED CHANGES'), findsOneWidget);
      expect(find.textContaining('≈ too much treble'), findsOneWidget);
      await enter(tester);
      expect(client.controls.single.$1, 'amp_treble_db');
      expect(client.controls.single.$2, lessThan(-2));
      await finish(tester);
    });

    testWidgets('a few loose words get a best guess by meaning',
        (tester) async {
      final client = await pumpApp(tester);
      // A direction no tone phrase is near; every command name is "the
      // same" as the request, so the first runnable command is the guess.
      client.meaning = [1.0, for (var i = 1; i < 384; i++) 0.0];
      barForgetCommandVectors();
      addTearDown(barForgetCommandVectors);
      await openBar(tester);
      await type(tester, 'qwxv plorf');
      await settleSense(tester, client);
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(find.text('BEST GUESS'), findsOneWidget);
      expect(find.text('SUGGESTED CHANGES'), findsNothing);
      await finish(tester);
    });

    testWidgets('without the model the bar just uses the vocabulary',
        (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'zork the frobnicator');
      await settleSense(tester, client);
      expect(client.embedded, isNotEmpty);
      expect(find.text('SUGGESTED CHANGES'), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('a big jump in volume asks first', (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'amp volume 12');
      await enter(tester);
      expect(find.byKey(const ValueKey('command-bar-confirm')), findsOneWidget);
      expect(client.controls, isEmpty);
      await tester.tap(find.byKey(const ValueKey('command-bar-confirm')));
      await tester.pumpAndSettle();
      expect(client.controls.single, ('amp_volume_db', 12.0));

      await openBar(tester);
      await type(tester, 'amp volume up 3');
      await enter(tester);
      expect(find.byKey(const ValueKey('command-bar-confirm')), findsNothing,
          reason: 'small steps just run');
      expect(client.controls.last.$1, 'amp_volume_db');
      await finish(tester);
    });

    testWidgets('a preset loads by name', (tester) async {
      final client = await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'crunch');
      expect(find.byKey(const ValueKey('command-bar-row-preset.p-crunch')),
          findsOneWidget);
      await enter(tester);
      expect(client.loaded, ['p-crunch']);
      await finish(tester);
    });

    testWidgets('every header menu item and practice section is in the bar',
        (tester) async {
      await pumpApp(tester);
      for (final label in [
        'AI Tone Maker',
        'TONE3000',
        'Save what I just played',
        'Riff Vault',
        'Tone Lab (last take)',
      ]) {
        await openBar(tester);
        await type(tester, label);
        expect(
            find.byKey(ValueKey('command-bar-row-menu.$label')), findsOneWidget,
            reason: label);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
      for (final section in PracticeSection.values) {
        await openBar(tester);
        await type(tester, section.label);
        expect(
            find.byKey(ValueKey('command-bar-row-go.practice.${section.name}')),
            findsOneWidget,
            reason: section.label);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
      await finish(tester);
    });

    testWidgets('studio actions are in the bar, and open the studio',
        (tester) async {
      await pumpApp(tester);
      await openBar(tester);
      await type(tester, 'metronome');
      expect(find.byKey(const ValueKey('command-bar-row-studio.metronome')),
          findsOneWidget);
      await type(tester, 'delete clip');
      expect(find.text('Select a clip first'), findsOneWidget,
          reason: 'shown, greyed, with the reason');
      await finish(tester);
    });

    testWidgets('"/" types normally inside a text field', (tester) async {
      await pumpApp(tester);
      await openBar(tester);
      await tester.enterText(
          find.byKey(const ValueKey('command-bar-input')), 'a/b');
      await tester.pump();
      expect(find.byKey(const ValueKey('command-bar')), findsOneWidget);
      expect(find.text('a/b'), findsOneWidget);
      await finish(tester);
    });
  });
}
