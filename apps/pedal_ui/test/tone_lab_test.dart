import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

ToneAttributes attrs(
        {double boom = -8,
        double body = 4,
        double mud = -5.2,
        double honk = -1,
        double bite = -6,
        double fizz = -15.8,
        double brightness = 1384}) =>
    ToneAttributes({
      ToneAttribute.boom: boom,
      ToneAttribute.body: body,
      ToneAttribute.mud: mud,
      ToneAttribute.honk: honk,
      ToneAttribute.bite: bite,
      ToneAttribute.fizz: fizz,
      ToneAttribute.brightness: brightness,
    });

class FakeToneLab implements ToneLabBackend {
  final calls = <String>[];
  Map<String, Object?>? lastEvaluate;
  Map<String, Object?>? lastApply;
  String? played;
  bool noFixes = false;
  List<ToneGoal>? lastGoals;
  bool? lastStrong;

  final levels = StreamController<double>.broadcast();

  @override
  Stream<double> inputLevels() => levels.stream;

  @override
  Future<ToneLabSession> open(ToneLabSource? source) async {
    calls.add(source == null
        ? 'open same'
        : 'open ${source.kind} ${source.path ?? source.seconds ?? ''}'.trim());
    return ToneLabSession(
      seconds: 8,
      startSeconds: 169,
      attributes: attrs(),
      gains: const [-2.8, 0.7, 0.1],
      clip: '/tmp/base.wav',
      cabinetFolder: '/irs/folder',
    );
  }

  @override
  Future<ToneAttributes> estimate(List<double> gains) async {
    calls.add('estimate');
    // Mid moves mud by 0.5 dB per dB, like the real rig.
    return attrs(mud: -5.2 + 0.5 * (gains[1] - 0.7));
  }

  @override
  Future<ToneLabEvaluation> evaluate(Map<String, Object?> changes) async {
    lastEvaluate = changes;
    return ToneLabEvaluation('amp_view',
        attrs(mud: -6.7, fizz: -15.6, brightness: 1300), 270, '/tmp/w.wav');
  }

  @override
  Future<ToneLabExplanation> explain() async => ToneLabExplanation(
        contributions: [
          ToneLabContribution(
              'DE-MUD at 120 Hz',
              attrs(
                  boom: -2,
                  body: .5,
                  mud: 1.33,
                  honk: 0,
                  bite: 0,
                  fizz: .01,
                  brightness: 307)),
          ToneLabContribution(
              'TIGHT 190 Hz',
              attrs(
                  boom: -3.1,
                  body: -1,
                  mud: .5,
                  honk: 0,
                  bite: 0,
                  fizz: 0,
                  brightness: 143)),
          ToneLabContribution(
              'Reverb',
              attrs(
                  boom: 0,
                  body: 0,
                  mud: -.03,
                  honk: 0,
                  bite: 0,
                  fizz: -.04,
                  brightness: -12)),
        ],
        allOff: attrs(mud: -7.5, brightness: 900),
        current: attrs(),
        exact: true,
        whatIfs: 128,
        milliseconds: 5350,
      );

  @override
  Future<ToneLabShape> shape(List<ToneGoal> goals,
      {bool strong = false}) async {
    lastGoals = goals;
    lastStrong = strong;
    return ToneLabShape(
      goals: goals,
      candidates: noFixes
          ? []
          : [
              ToneLabCandidate(
                label: 'TIGHT + amp EQ',
                steps: const [
                  'TIGHT 190 Hz → 250 Hz',
                  'Amp EQ 1.6 kHz +0.0 → +1.5 dB'
                ],
                changes: const {
                  'amp_tight_hz': 250.0,
                  'amp_eq_band_3_gain_db': 1.5,
                },
                plan: 'pedal_view',
                attributes:
                    attrs(boom: -10.4, body: 2.1, mud: -6.8, brightness: 1550),
                progress: const [1.62, 1.04, 1.35],
                tags: const ['best match'],
              ),
              ToneLabCandidate(
                label: 'Amp EQ',
                steps: const ['Amp EQ 187 Hz -2.0 → -3.5 dB'],
                changes: const {'amp_eq_band_1_gain_db': -3.5},
                plan: 'amp_view',
                attributes: attrs(boom: -9.5, mud: -6.8, brightness: 1500),
                progress: const [1.0, 1.1, .2],
                tags: const ['fewest changes'],
              ),
            ],
      estimated: 12440,
      rendered: 31,
      milliseconds: 4400,
    );
  }

  @override
  Future<List<ToneLabCab>> cabs() async => [
        ToneLabCab('2off-pres8', '/irs/folder/2off-pres8.wav', false,
            attrs(mud: -7.0, fizz: -21.4, brightness: 1006)),
        ToneLabCab('1on-pres5', '/irs/folder/1on-pres5.wav', false,
            attrs(mud: -6.0, fizz: -27.3, brightness: 641)),
      ];

  @override
  Future<void> apply(Map<String, Object?> changes, String? folder) async {
    lastApply = changes;
    calls.add('apply');
  }

  @override
  Future<void> play(String path, {String? owner}) async {
    played = path;
    LocalPlayback.instance.playing.value = owner ?? path;
  }

  @override
  void stop() => LocalPlayback.instance.playing.value = null;
}

/// Tests never read or write the player's real listening log.
ToneListeningLog tempLog() => ToneListeningLog(
    path:
        '${Directory.systemTemp.path}/tone-lab-test-${DateTime.now().microsecondsSinceEpoch}.jsonl');

Future<FakeToneLab> pumpLab(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = FakeToneLab();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ToneLabSheet(
          backend: fake,
          listeningLog: tempLog(),
          source: const ToneLabSource.take('/riffs/a.wav', 'chug idea')),
    ),
  ));
  await tester.pumpAndSettle();
  return fake;
}

Future<void> searchFor(WidgetTester tester, List<String> words) async {
  await tester.tap(find.text('SHAPE'));
  await tester.pumpAndSettle();
  for (final word in words) {
    await tester.ensureVisible(find.text(word));
    await tester.pumpAndSettle();
    await tester.tap(find.text(word));
    await tester.pump();
  }
  await tester.ensureVisible(find.byKey(const ValueKey('tone-find')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('tone-find')));
  await tester.pumpAndSettle();
}

void main() {
  for (final size in [const Size(1280, 720), const Size(800, 600)]) {
    testWidgets('Tone Lab answers what-if, explain and fix at $size',
        (tester) async {
      final fake = await pumpLab(tester, size);
      expect(fake.calls.first, 'open take /riffs/a.wav');
      expect(find.text('-5.2 dB'), findsOneWidget);

      // What if: drag MID down; the estimate shows less mud.
      await tester.drag(
          find.byKey(const ValueKey('tone-knob-mid')), const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('estimate'));
      expect(find.textContaining('−'), findsWidgets);
      await tester.tap(find.text('HEAR IT'));
      await tester.pumpAndSettle();
      expect(fake.lastEvaluate!.keys, ['amp_mid_db']);
      expect(fake.played, '/tmp/w.wav');
      expect(
          find.textContaining('reused the stored amp output'), findsOneWidget);

      // Explain: pick an attribute.
      await tester.tap(find.text('EXPLAIN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('EXPLAIN MY TONE'));
      await tester.pumpAndSettle();
      expect(
          find.text('Biggest push toward muddier: DE-MUD at 120 Hz, +1.33 dB.'),
          findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'LOW END'));
      await tester.pumpAndSettle();
      expect(find.text('Biggest push toward tighter: TIGHT 190 Hz, -3.10 dB.'),
          findsOneWidget);

      // Shape: several goals at once.
      await tester.tap(find.text('SHAPE'));
      await tester.pumpAndSettle();
      final find0 = find.byKey(const ValueKey('tone-find'));
      expect(tester.widget<FilledButton>(find0).onPressed, isNull);
      for (final word in ['Tighter', 'Clearer', 'Brighter']) {
        await tester.ensureVisible(find.text(word));
        await tester.pumpAndSettle();
        await tester.tap(find.text(word));
        await tester.pump();
      }
      await tester.ensureVisible(find.text('STRONG'));
      await tester.tap(find.text('STRONG'));
      await tester.pump();
      await tester.ensureVisible(find0);
      await tester.tap(find0);
      await tester.pumpAndSettle();
      expect(fake.lastGoals!.map((g) => '${g.attribute.name}${g.direction}'),
          ['boom-1', 'mud-1', 'brightness1']);
      expect(fake.lastStrong, isTrue);
      expect(find.textContaining('12440 settings tried', skipOffstage: false),
          findsOneWidget);
      expect(find.text('1. TIGHT + amp EQ'), findsOneWidget);
      expect(find.text('BEST MATCH', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('✓ tighter 162%', skipOffstage: false),
          findsOneWidget);
      expect(find.textContaining('✗ brighter 20%', skipOffstage: false),
          findsOneWidget);
      // Tapping a candidate shows it on the meters.
      await tester.ensureVisible(find.text('1. TIGHT + amp EQ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1. TIGHT + amp EQ'));
      await tester.pumpAndSettle();
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('tone-meter-boom')),
              matching: find.text('tighter 2.4')),
          findsOneWidget);
      // Apply: the session re-opens on the changed rig.
      await tester.tap(find.text('APPLY').first);
      await tester.pumpAndSettle();
      expect(fake.lastApply,
          {'amp_tight_hz': 250.0, 'amp_eq_band_3_gain_db': 1.5});
      // Re-analysed on the changed rig: the same take, not a new one.
      expect(fake.calls.where((c) => c.startsWith('open')),
          ['open take /riffs/a.wav', 'open same']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a playing fix or cab shows STOP, which stops it',
      (tester) async {
    final fake = await pumpLab(tester, const Size(1280, 720));
    addTearDown(() => LocalPlayback.instance.playing.value = null);
    await searchFor(tester, ['Tighter']);
    await tester.tap(find.byTooltip('Hear this tone').first);
    await tester.pumpAndSettle();
    expect(fake.played, '/tmp/w.wav');
    await tester.tap(find.byTooltip('Stop'));
    await tester.pumpAndSettle();
    expect(LocalPlayback.instance.playing.value, isNull);
    expect(find.byTooltip('Hear this tone'), findsNWidgets(2));

    await tester.tap(find.text('CAB FOLDER'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Hear this cab').first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Stop'), findsOneWidget);
    expect(find.byTooltip('Hear this cab'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens on the example DI and records the player\'s own',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = FakeToneLab();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ToneLabSheet(backend: fake, listeningLog: tempLog()))));
    await tester.pumpAndSettle();
    expect(fake.calls.first, 'open example');
    expect(find.textContaining('TONE LAB · Example DI'), findsOneWidget);
    expect(find.byKey(const ValueKey('tone-source-take')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('tone-source-record')));
    await tester.pumpAndSettle();
    expect(find.text('Record your own'), findsOneWidget);
    await tester.tap(find.text('START'));
    await tester.pump();
    // Too short to stop yet.
    await tester.pump(const Duration(seconds: 1));
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'STOP & ANALYSE'))
            .onPressed,
        isNull);
    // Silence for a few seconds: the recorder says so.
    fake.levels.add(-90);
    await tester.pump(const Duration(seconds: 3));
    expect(find.textContaining('Not hearing your guitar'), findsOneWidget);
    fake.levels.add(-18);
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('Not hearing your guitar'), findsNothing);
    await tester.tap(find.text('STOP & ANALYSE'));
    await tester.pumpAndSettle();
    final recorded = fake.calls.last;
    expect(recorded, startsWith('open recent '));
    expect(double.parse(recorded.split(' ').last), closeTo(6, .3));
    expect(find.textContaining('TONE LAB · Your recording'), findsOneWidget);
    expect(find.text('YOUR RECORDING · RECORD AGAIN'), findsOneWidget);

    // Back to the example.
    await tester.tap(find.byKey(const ValueKey('tone-source-example')));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'open example');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the recorder stops itself at 30 seconds', (tester) async {
    final fake = FakeToneLab();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ToneLabSheet(backend: fake, listeningLog: tempLog()))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tone-source-record')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('START'));
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'open recent 30.0');
  });

  testWidgets('tapping a meter searches for less or more of it',
      (tester) async {
    final fake = await pumpLab(tester, const Size(1280, 720));
    await tester.tap(find.byKey(const ValueKey('tone-meter-menu-mud')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clearer').last);
    await tester.pumpAndSettle();
    expect(fake.lastGoals!.map((g) => '${g.attribute.name}${g.direction}'),
        ['mud-1']);
    expect(find.textContaining('settings tried', skipOffstage: false),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cab folder ranks presets and says when nothing helps',
      (tester) async {
    final fake = await pumpLab(tester, const Size(1280, 720));
    await tester.tap(find.text('CAB FOLDER'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2off-pres8'), findsOneWidget);
    fake.noFixes = true;
    await tester.tap(find.text('SHAPE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Less fizz'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('tone-find')));
    await tester.tap(find.byKey(const ValueKey('tone-find')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tone-shape-empty')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a blind A/B check records the answer and the agreement',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('tone-lab-listening');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = ToneListeningLog(path: '${dir.path}/log.jsonl');
    final fake = FakeToneLab();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ToneLabSheet(
            backend: fake,
            source: const ToneLabSource.take('/riffs/a.wav', 'chug idea'),
            listeningLog: log),
      ),
    ));
    await tester.pumpAndSettle();
    await searchFor(tester, ['Tighter', 'Clearer']);
    await tester.tap(find.byTooltip('Blind test by ear').first);
    await tester.pumpAndSettle();
    expect(find.text('Which is tighter and clearer?'), findsOneWidget);
    await tester.tap(find.text('PLAY A'));
    await tester.pump();
    expect(fake.played, anyOf('/tmp/w.wav', '/tmp/base.wav'));
    expect(find.text('STOP A'), findsOneWidget);
    await tester.tap(find.text('STOP A'));
    await tester.pump();
    expect(find.text('PLAY A'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'A'));
    await tester.pumpAndSettle();
    // The running agreement shows straight away; saving the file is covered
    // by the plain test below (real file IO does not run in widget tests).
    expect(
        find.byKey(const ValueKey('tone-listening-summary'),
            skipOffstage: false),
        findsOneWidget);
    expect(
        find.textContaining('of 1 times', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('the listening log saves and reloads answers', () async {
    final dir = Directory.systemTemp.createTempSync('tone-lab-log');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = ToneListeningLog(path: '${dir.path}/nested/log.jsonl');
    expect(await log.load(), isEmpty);
    for (final answer in ['original', 'fix', 'unsure']) {
      await log.add(ToneListeningResult(
          problem: 'mud',
          change: 'MID -3 dB',
          improvementDb: 1.4,
          answer: answer,
          at: DateTime(2026, 11, 17)));
    }
    // An answer saved before goals ("which is muddier?") expected the original.
    await File(log.path).writeAsString(
        '{"problem":"mud","change":"MID -3 dB","improvement_db":1.4,"answer":"original","at":"2026-11-17T00:00:00.000"}\n',
        mode: FileMode.append);
    final saved = await log.load();
    expect(
        saved.map((r) => r.answer), ['original', 'fix', 'unsure', 'original']);
    expect(saved.map((r) => r.agrees), [false, true, false, true]);
  });
}
