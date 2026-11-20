part of 'main.dart';

// Tone Lab: play a riff once, then ask what-if, why and how-to questions about
// your tone against that recording (engine: crates/pedal-engine/src/tone_lab.rs).

/// A measured quality of the tone, with the words players use for less and
/// more of it. The words come from guitar forums ("Does it Chug?", Sutar et
/// al. 2024) and were checked against crowd-sourced EQ descriptions
/// (Audealize, Seetharaman & Pardo 2016); see docs/tone-lab.md.
enum ToneAttribute {
  boom('LOW END', 'boom_db', 'Tighter', 'Boomier', 'tight, focused',
      'boomy, loose, flabby, big', 'Lows (40–150 Hz) against the core mids.'),
  body('BODY', 'body_db', 'Thinner', 'Thicker', 'thin, tinny, lean',
      'thick, warm, full, fat, heavy', 'Lows and low mids against the rest.'),
  mud('MUD', 'mud_db', 'Clearer', 'Muddier', 'clear, defined',
      'muddy, woolly, muffled', 'Low mids (200–500 Hz) against the core mids.'),
  honk(
      'MIDS',
      'honk_db',
      'Scooped',
      'Mid-forward',
      'scooped',
      'honky, boxy, nasal, vocal',
      'Middle (600 Hz–1.6 kHz) against either side.'),
  bite(
      'BITE',
      'bite_db',
      'Smoother',
      'More bite',
      'smooth, soft, round',
      'biting, cutting, harsh, edgy',
      'Upper mids (2–5 kHz) against the core mids.'),
  fizz('FIZZ', 'fizz_db', 'Less fizz', 'More fizz', 'smooth top, creamy',
      'fizzy, buzzy, sizzly', 'Upper treble (5–10 kHz) against 1–5 kHz.'),
  brightness(
      'BRIGHTNESS',
      'brightness_hz',
      'Darker',
      'Brighter',
      'dark, mellow, warm',
      'bright, crisp, airy',
      'Where the energy is centred.');

  const ToneAttribute(this.label, this.key, this.less, this.more, this.lessAlso,
      this.moreAlso, this.measures);

  final String label;
  final String key;
  final String less;
  final String more;
  final String lessAlso;
  final String moreAlso;
  final String measures;

  String word(int direction) => direction > 0 ? more : less;
}

class ToneAttributes {
  const ToneAttributes(this.values);

  factory ToneAttributes.fromJson(Map<String, dynamic> json) => ToneAttributes({
        for (final a in ToneAttribute.values)
          a: (json[a.key] as num?)?.toDouble() ?? 0,
      });

  final Map<ToneAttribute, double> values;

  double of(ToneAttribute a) => values[a] ?? 0;
  double get mud => of(ToneAttribute.mud);
  double get fizz => of(ToneAttribute.fizz);
  double get brightness => of(ToneAttribute.brightness);

  /// The change to [after] in roughly noticeable steps, as the engine
  /// measures it: 1 dB for a band balance, 6 % for brightness.
  double steps(ToneAttribute a, ToneAttributes after) =>
      a == ToneAttribute.brightness
          ? 100 * math.log(after.of(a) / math.max(of(a), 1)) / 6
          : after.of(a) - of(a);

  String format(ToneAttribute a) => a == ToneAttribute.brightness
      ? '${of(a).round()} Hz'
      : '${of(a).toStringAsFixed(1)} dB';
}

class ToneGoal {
  const ToneGoal(this.attribute, this.direction);

  factory ToneGoal.fromJson(Map<String, dynamic> json) => ToneGoal(
      ToneAttribute.values
          .firstWhere((a) => a.name == json['attribute'] as String),
      (json['direction'] as num).toInt());

  final ToneAttribute attribute;

  /// +1 for more, −1 for less.
  final int direction;

  String get word => attribute.word(direction).toLowerCase();

  Map<String, Object?> toJson() =>
      {'attribute': attribute.name, 'direction': direction};
}

/// What Tone Lab plays through the rig: the built-in example DI, a
/// recording of the player's own, or a saved Riff Vault take.
class ToneLabSource {
  const ToneLabSource.example()
      : kind = 'example',
        name = 'Example DI',
        path = null,
        seconds = null;
  const ToneLabSource.take(String this.path, this.name)
      : kind = 'take',
        seconds = null;
  const ToneLabSource.recording(double this.seconds)
      : kind = 'recent',
        name = 'Your recording',
        path = null;

  /// Whatever the engine analysed last (e.g. a recording from earlier).
  const ToneLabSource.last(this.name)
      : kind = 'same',
        path = null,
        seconds = null;

  /// example, take or recent.
  final String kind;
  final String name;
  final String? path;
  final double? seconds;

  Map<String, Object?> toJson() => {
        'source': kind,
        if (path != null) 'path': path,
        if (seconds != null) 'seconds': seconds,
      };
}

class ToneLabSession {
  const ToneLabSession({
    required this.seconds,
    required this.startSeconds,
    required this.attributes,
    required this.gains,
    required this.clip,
    this.cabinetFolder,
    this.label,
  });

  factory ToneLabSession.fromJson(Map<String, dynamic> json) => ToneLabSession(
        seconds: (json['seconds'] as num).toDouble(),
        startSeconds: (json['start_seconds'] as num).toDouble(),
        attributes:
            ToneAttributes.fromJson(json['attributes'] as Map<String, dynamic>),
        gains: [for (final g in json['gains'] as List) (g as num).toDouble()],
        clip: json['clip'] as String,
        cabinetFolder: json['cabinet_folder'] as String?,
        label: json['label'] as String?,
      );

  final double seconds;
  final double startSeconds;
  final ToneAttributes attributes;

  /// Current BASS, MID, TREBLE in dB.
  final List<double> gains;
  final String clip;
  final String? cabinetFolder;
  final String? label;
}

class ToneLabEvaluation {
  const ToneLabEvaluation(
      this.plan, this.attributes, this.milliseconds, this.clip);

  factory ToneLabEvaluation.fromJson(Map<String, dynamic> json) =>
      ToneLabEvaluation(
        json['plan'] as String,
        ToneAttributes.fromJson(json['attributes'] as Map<String, dynamic>),
        (json['milliseconds'] as num).toDouble(),
        json['clip'] as String,
      );

  /// amp_view, pedal_view or full.
  final String plan;
  final ToneAttributes attributes;
  final double milliseconds;
  final String clip;
}

String toneLabPlanLabel(String plan) => switch (plan) {
      'amp_view' => 'reused the stored amp output',
      'pedal_view' => 'reused the stored pedal output',
      _ => 'full render',
    };

class ToneLabContribution {
  const ToneLabContribution(this.part, this.change);

  factory ToneLabContribution.fromJson(Map<String, dynamic> json) =>
      ToneLabContribution(
        json['part'] as String,
        ToneAttributes.fromJson(json['change'] as Map<String, dynamic>),
      );

  final String part;

  /// What this part adds to each attribute (brightness in Hz).
  final ToneAttributes change;
}

class ToneLabExplanation {
  const ToneLabExplanation({
    required this.contributions,
    required this.allOff,
    required this.current,
    required this.exact,
    required this.whatIfs,
    required this.milliseconds,
  });

  factory ToneLabExplanation.fromJson(Map<String, dynamic> json) =>
      ToneLabExplanation(
        contributions: [
          for (final c in json['contributions'] as List)
            ToneLabContribution.fromJson(c as Map<String, dynamic>)
        ],
        allOff:
            ToneAttributes.fromJson(json['all_off'] as Map<String, dynamic>),
        current:
            ToneAttributes.fromJson(json['current'] as Map<String, dynamic>),
        exact: json['exact'] as bool,
        whatIfs: json['what_ifs'] as int,
        milliseconds: (json['milliseconds'] as num).toDouble(),
      );

  final List<ToneLabContribution> contributions;
  final ToneAttributes allOff;
  final ToneAttributes current;
  final bool exact;
  final int whatIfs;
  final double milliseconds;
}

/// One candidate tone from a shape search.
class ToneLabCandidate {
  const ToneLabCandidate({
    required this.label,
    required this.steps,
    required this.changes,
    required this.plan,
    required this.attributes,
    required this.progress,
    this.tags = const [],
  });

  factory ToneLabCandidate.fromJson(Map<String, dynamic> json) =>
      ToneLabCandidate(
        label: json['label'] as String,
        steps: [for (final s in json['steps'] as List) s as String],
        changes: Map<String, dynamic>.from(json['changes'] as Map),
        plan: json['plan'] as String,
        attributes:
            ToneAttributes.fromJson(json['attributes'] as Map<String, dynamic>),
        progress: [
          for (final p in json['progress'] as List) (p as num).toDouble()
        ],
        tags: [for (final t in json['tags'] as List? ?? const []) t as String],
      );

  final String label;
  final List<String> steps;
  final Map<String, dynamic> changes;
  final String plan;
  final ToneAttributes attributes;

  /// Per goal: share of the requested change reached (1 = all of it).
  final List<double> progress;
  final List<String> tags;
}

class ToneLabShape {
  const ToneLabShape({
    required this.goals,
    required this.candidates,
    required this.estimated,
    required this.rendered,
    required this.milliseconds,
  });

  factory ToneLabShape.fromJson(Map<String, dynamic> json) => ToneLabShape(
        goals: [
          for (final g in json['goals'] as List)
            ToneGoal.fromJson(g as Map<String, dynamic>)
        ],
        candidates: [
          for (final c in json['candidates'] as List)
            ToneLabCandidate.fromJson(c as Map<String, dynamic>)
        ],
        estimated: json['estimated'] as int,
        rendered: json['rendered'] as int,
        milliseconds: (json['milliseconds'] as num).toDouble(),
      );

  final List<ToneGoal> goals;
  final List<ToneLabCandidate> candidates;
  final int estimated;
  final int rendered;
  final double milliseconds;
}

class ToneLabCab {
  const ToneLabCab(this.name, this.path, this.current, this.attributes);

  factory ToneLabCab.fromJson(Map<String, dynamic> json) => ToneLabCab(
        json['name'] as String,
        json['path'] as String,
        json['current'] as bool? ?? false,
        ToneAttributes.fromJson(json['attributes'] as Map<String, dynamic>),
      );

  final String name;
  final String path;
  final bool current;
  final ToneAttributes attributes;
}

/// What the Tone Lab panel needs; the engine implementation is
/// [EngineToneLab], tests use a fake.
abstract class ToneLabBackend {
  /// Renders [source] through the live rig; null re-opens the last take
  /// (after the rig changed).
  Future<ToneLabSession> open(ToneLabSource? source);

  /// Live input level in dBFS, for the recorder.
  Stream<double> inputLevels();
  Future<ToneAttributes> estimate(List<double> gains);
  Future<ToneLabEvaluation> evaluate(Map<String, Object?> changes);
  Future<ToneLabExplanation> explain();
  Future<ToneLabShape> shape(List<ToneGoal> goals, {bool strong = false});
  Future<List<ToneLabCab>> cabs();

  /// Sends the changes to the live rig.
  Future<void> apply(Map<String, Object?> changes, String? cabinetFolder);

  /// Plays [path]; [owner] names the button that started it, so that
  /// button can show STOP (see [LocalPlayback.playing]).
  Future<void> play(String path, {String? owner});
  void stop();
}

class EngineToneLab implements ToneLabBackend {
  EngineToneLab(this.client);

  final ControlClient client;

  /// Each request gets its own connection, so a few seconds of Explain never
  /// holds up meters or knob changes on the main one.
  Future<Map<String, dynamic>> _request(String type,
      [Map<String, Object?> payload = const {}]) async {
    final socket = await Socket.connect(
        InternetAddress(client.socketPath, type: InternetAddressType.unix), 0,
        timeout: const Duration(seconds: 2));
    try {
      socket.writeln(jsonEncode(
          {'api': 1, 'id': 'tone-lab', 'type': type, 'payload': payload}));
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(minutes: 3));
      final response = jsonDecode(line) as Map<String, dynamic>;
      final body = response['payload'] as Map<String, dynamic>;
      if (response['type'] == 'error') {
        throw EngineException(body['message'] as String? ?? '$body');
      }
      return body;
    } finally {
      socket.destroy();
    }
  }

  @override
  Future<ToneLabSession> open(ToneLabSource? source) async =>
      ToneLabSession.fromJson(await _request(
          'tonelab_open', source?.toJson() ?? const {'source': 'same'}));

  @override
  Stream<double> inputLevels() => client.meters.map((m) => m.inputDb);

  @override
  Future<ToneAttributes> estimate(List<double> gains) async =>
      ToneAttributes.fromJson(
          (await _request('tonelab_estimate', {'gains': gains}))['attributes']
              as Map<String, dynamic>);

  @override
  Future<ToneLabEvaluation> evaluate(Map<String, Object?> changes) async =>
      ToneLabEvaluation.fromJson(
          await _request('tonelab_evaluate', {'changes': changes}));

  @override
  Future<ToneLabExplanation> explain() async =>
      ToneLabExplanation.fromJson(await _request('tonelab_explain'));

  @override
  Future<ToneLabShape> shape(List<ToneGoal> goals,
          {bool strong = false}) async =>
      ToneLabShape.fromJson(await _request('tonelab_shape', {
        'goals': [for (final g in goals) g.toJson()],
        'strength': strong ? 'strong' : 'subtle',
      }));

  @override
  Future<List<ToneLabCab>> cabs() async => [
        for (final c in (await _request('tonelab_cabs'))['cabs'] as List)
          ToneLabCab.fromJson(c as Map<String, dynamic>)
      ];

  /// Same commands as turning the knobs by hand, so presets, persistence and
  /// the live DSP all update as usual.
  @override
  Future<void> apply(Map<String, Object?> changes, String? cabinetFolder) =>
      RigHistory.instance
          .record('Tone Lab change', () => _apply(changes, cabinetFolder));

  Future<void> _apply(
      Map<String, Object?> changes, String? cabinetFolder) async {
    for (final entry in changes.entries) {
      final value = entry.value;
      switch (entry.key) {
        case 'cabinet_ir':
          await client.selectCabinet(value as String, folder: cabinetFolder);
        case 'demud_visible':
          await client.setPedalVisible(OptionalPedal.demud, value as bool);
        case 'demud_enabled':
          await client.setEffectBypass(EffectKind.demud, !(value as bool));
        default:
          await client.setControl(entry.key, (value as num).toDouble());
      }
    }
  }

  @override
  Future<void> play(String path, {String? owner}) =>
      LocalPlayback.instance.play(path, owner: owner);

  @override
  void stop() => LocalPlayback.instance.stop();
}

final toneLabHelp = HelpTopic(
  'Tone Lab',
  'A guitar part played through your rig: the example DI, a recording of your own playing (RECORD MY OWN), or a take from the Riff Vault. Ask what a knob would do, what in your rig is shaping the tone, and how to get the tone you describe, without playing it again. It analyses the loudest 8 seconds.',
  controls: [
    for (final a in ToneAttribute.values)
      (
        a.label,
        '${a.measures} ${a.less}: ${a.lessAlso}. ${a.more}: ${a.moreAlso}.'
      ),
    (
      'WHAT IF',
      'Drag a knob: the meters estimate the change instantly. HEAR IT renders the change exactly (about a quarter second) and plays it. APPLY sends it to your rig.'
    ),
    (
      'EXPLAIN',
      'How much each part of your rig adds to each quality, compared with switching that part off.'
    ),
    (
      'SHAPE',
      'Pick what you want: tighter, clearer, brighter, as many as you like. Tone Lab tries thousands of settings of the tone stack, amp EQ, TIGHT, cab cuts, DE-MUD and cab presets, renders the best ones exactly, and gives you a few different tones to choose from.'
    ),
    (
      'CAB FOLDER',
      'Every preset in your folder cab, measured on your riff. Sort, listen, use.'
    ),
  ],
  tips: const [
    'One step is about the smallest change you can hear: 1 dB for a band, 6% for brightness. SUBTLE asks for about 1.5 steps, STRONG about 3.',
    'Asking for thicker or smoother usually also makes the tone darker; Tone Lab allows that instead of fighting it. It never makes the tone muddier unless you ask.',
    'Every clip you hear is matched in loudness to the original, so you compare tone, not volume.',
    'Your own playing gives the most useful answers: a palm-muted riff shows low end and mud far better than the example, which is single notes.',
    'Your ears decide. The ear button runs a blind A/B and keeps score of how often your ears agree.',
  ],
);

/// One blind A/B answer: which of the original and a candidate sounded more
/// like what was asked for. Agreement is the listening check on Tone Lab.
class ToneListeningResult {
  const ToneListeningResult({
    required this.problem,
    required this.change,
    required this.improvementDb,
    required this.answer,
    required this.at,
    this.expects = 'fix',
  });

  factory ToneListeningResult.fromJson(Map<String, dynamic> json) =>
      ToneListeningResult(
        problem: json['problem'] as String,
        change: json['change'] as String,
        improvementDb: (json['improvement_db'] as num?)?.toDouble() ?? 0,
        answer: json['answer'] as String,
        at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime(2000),
        // Early answers asked "which is muddier?": the original was expected.
        expects: json['expects'] as String? ?? 'original',
      );

  /// What was asked, e.g. "tighter and brighter".
  final String problem;
  final String change;

  /// Average share of the goals reached (or dB, for early answers).
  final double improvementDb;

  /// original, fix or unsure.
  final String answer;
  final DateTime at;

  /// The answer that agrees with the measurement.
  final String expects;

  bool get agrees => answer == expects;

  Map<String, Object?> toJson() => {
        'problem': problem,
        'change': change,
        'improvement_db': improvementDb,
        'answer': answer,
        'expects': expects,
        'at': at.toIso8601String(),
      };
}

/// Blind listening results, one JSON object per line, kept on this computer.
class ToneListeningLog {
  ToneListeningLog({String? path}) : path = path ?? _defaultPath();

  final String path;

  static String _defaultPath() {
    final stateHome = Platform.environment['XDG_STATE_HOME'];
    final home = Platform.environment['HOME'] ?? '.';
    final root =
        stateHome?.isNotEmpty == true ? stateHome! : '$home/.local/state';
    return '$root/lost-audio/tone-lab-listening.jsonl';
  }

  Future<List<ToneListeningResult>> load() async {
    try {
      final lines = await File(path).readAsLines();
      return [
        for (final line in lines)
          if (line.trim().isNotEmpty)
            ToneListeningResult.fromJson(
                jsonDecode(line) as Map<String, dynamic>)
      ];
    } on FileSystemException {
      return [];
    } on FormatException {
      return [];
    }
  }

  Future<void> add(ToneListeningResult result) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString('${jsonEncode(result.toJson())}\n',
        mode: FileMode.append, flush: true);
  }
}

String _joinWords(List<String> words) => switch (words.length) {
      0 => '',
      1 => words.single,
      _ => '${words.sublist(0, words.length - 1).join(', ')} and ${words.last}',
    };

/// The Tone Lab panel for one saved take.
class ToneLabSheet extends StatefulWidget {
  const ToneLabSheet({
    required this.backend,
    this.source = const ToneLabSource.example(),
    this.listeningLog,
    super.key,
  });

  final ToneLabBackend backend;

  /// What to analyse first; the player can switch to the example DI or a
  /// recording of their own.
  final ToneLabSource source;

  /// Where blind listening answers go; defaults to the user's state folder.
  final ToneListeningLog? listeningLog;

  @override
  State<ToneLabSheet> createState() => _ToneLabSheetState();
}

class _ToneLabSheetState extends State<ToneLabSheet>
    with SingleTickerProviderStateMixin {
  ToneLabSession? _session;
  String? _error;
  bool _busy = false;
  String? _status;

  final _delta = [0.0, 0.0, 0.0];
  ToneAttributes? _estimate;
  ToneLabEvaluation? _exact;
  int _estimateGeneration = 0;

  ToneAttribute _explainAttribute = ToneAttribute.mud;
  ToneLabExplanation? _explanation;

  /// Attribute → −1 (less) or +1 (more); missing = leave alone.
  final Map<ToneAttribute, int> _wanted = {};
  bool _strong = false;
  ToneLabShape? _shape;
  final _resultsKey = GlobalKey();
  ToneLabCandidate? _preview;

  List<ToneLabCab>? _cabs;
  ToneAttribute _cabSort = ToneAttribute.mud;
  late final TabController _tabs = TabController(length: 4, vsync: this);
  late final ToneListeningLog _log = widget.listeningLog ?? ToneListeningLog();
  List<ToneListeningResult> _listening = [];

  ToneLabBackend get _lab => widget.backend;

  @override
  void initState() {
    super.initState();
    // The meters show a candidate only on the SHAPE tab.
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    _open(widget.source);
    _log.load().then((r) {
      if (mounted) setState(() => _listening = r);
    });
  }

  @override
  void dispose() {
    _lab.stop();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _run(String status, Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _status = status;
      _error = null;
    });
    try {
      await job();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  late ToneLabSource _source = widget.source;

  /// Opens [source], or re-opens the current take on the changed rig.
  Future<void> _open([ToneLabSource? source]) async {
    await _openNow(source);
    // The last take is gone if the engine restarted: use the example.
    if (source?.kind == 'same' && _session == null && mounted) {
      await _openNow(const ToneLabSource.example());
    }
    // Next time, start from the same kind of take.
    final used = _source;
    if (_session != null && used.kind != 'same') {
      PracticeMemory.instance.set('tonelab:source', {
        'kind': used.kind,
        'name': used.name,
        if (used.path != null) 'path': used.path,
      });
    }
  }

  Future<void> _openNow([ToneLabSource? source]) => _run(
          switch (source?.kind) {
            null => 'Analysing again with your changed rig…',
            'same' => 'Playing your last take through your rig…',
            'example' => 'Playing the example DI through your rig…',
            'recent' => 'Playing your recording through your rig…',
            _ => 'Playing “${source!.name}” through your rig…',
          }, () async {
        final session =
            await _lab.open(source ?? (_session == null ? _source : null));
        if (!mounted) return;
        setState(() {
          if (source != null) _source = source;
          _session = session;
          for (var i = 0; i < 3; i++) {
            _delta[i] = 0;
          }
          _estimate = null;
          _exact = null;
          _explanation = null;
          _shape = null;
          _preview = null;
          _cabs = null;
        });
      });

  List<double> get _gains =>
      [for (var i = 0; i < 3; i++) _session!.gains[i] + _delta[i]];

  bool get _moved => _delta.any((d) => d != 0);

  Map<String, Object?> get _changes => {
        for (final (i, key) in const [
          (0, 'amp_bass_db'),
          (1, 'amp_mid_db'),
          (2, 'amp_treble_db')
        ])
          if (_delta[i] != 0) key: _gains[i].clamp(-12.0, 12.0),
      };

  List<ToneGoal> get _goals => [
        for (final a in ToneAttribute.values)
          if (_wanted[a] != null) ToneGoal(a, _wanted[a]!)
      ];

  Future<void> _knob(int index, double value) async {
    setState(() {
      _delta[index] = value;
      _exact = null;
    });
    final generation = ++_estimateGeneration;
    try {
      final estimate = await _lab.estimate(_gains);
      if (mounted && generation == _estimateGeneration) {
        setState(() => _estimate = estimate);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _hearChange() => _run('Rendering the change…', () async {
        final exact = await _lab.evaluate(_changes);
        if (!mounted) return;
        setState(() => _exact = exact);
        await _lab.play(exact.clip, owner: 'tonelab-whatif');
      });

  Future<void> _audition(Map<String, Object?> changes, String owner) =>
      _run('Rendering…', () async {
        final result = await _lab.evaluate(changes);
        await _lab.play(result.clip, owner: owner);
      });

  /// A play button that turns into STOP while its own clip plays.
  Widget _playButton(String owner, String tooltip, VoidCallback? onPlay) =>
      PlayStopButton(
          owner: owner, tooltip: tooltip, onPlay: onPlay, onStop: _lab.stop);

  /// Blind A/B: the original and a candidate in random order; the player
  /// says which one sounds more like what they asked for.
  Future<void> _blindTest(
      ToneLabCandidate candidate, List<ToneGoal> goals) async {
    final session = _session;
    if (session == null) return;
    ToneLabEvaluation? rendered;
    await _run('Preparing a blind test…', () async {
      rendered = await _lab.evaluate(candidate.changes);
    });
    final fixed = rendered;
    if (fixed == null || !mounted) return;
    final fixIsA = math.Random().nextBool();
    final clips =
        fixIsA ? [fixed.clip, session.clip] : [session.clip, fixed.clip];
    final words = _joinWords([for (final g in goals) g.word]);
    final answer = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Which is $words?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'One is your tone as it is, one is a candidate. Both are at the same loudness. Listen to each as often as you like.'),
          const SizedBox(height: 12),
          ValueListenableBuilder<String?>(
            valueListenable: LocalPlayback.instance.playing,
            builder: (context, now, _) => Wrap(spacing: 8, children: [
              for (final (i, name) in const [(0, 'A'), (1, 'B')])
                now == 'tonelab-blind-$name'
                    ? FilledButton.icon(
                        onPressed: _lab.stop,
                        icon: const Icon(Icons.stop),
                        label: Text('STOP $name'))
                    : OutlinedButton.icon(
                        onPressed: () =>
                            _lab.play(clips[i], owner: 'tonelab-blind-$name'),
                        icon: const Icon(Icons.play_arrow),
                        label: Text('PLAY $name')),
            ]),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, 'unsure'),
              child: const Text("CAN'T TELL")),
          FilledButton(
              onPressed: () => Navigator.pop(context, 'A'),
              child: const Text('A')),
          FilledButton(
              onPressed: () => Navigator.pop(context, 'B'),
              child: const Text('B')),
        ],
      ),
    );
    _lab.stop();
    if (answer == null || !mounted) return;
    final picked = answer == 'unsure'
        ? 'unsure'
        : (answer == 'A') == fixIsA
            ? 'fix'
            : 'original';
    final reached = candidate.progress.isEmpty
        ? 0.0
        : candidate.progress.reduce((a, b) => a + b) /
            candidate.progress.length;
    final result = ToneListeningResult(
      problem: words,
      change: candidate.label,
      improvementDb: reached,
      answer: picked,
      at: DateTime.now(),
    );
    setState(() => _listening = [..._listening, result]);
    // Saved in the background; the check still counts for this session if
    // the file can't be written.
    unawaited(_log.add(result).catchError((_) {}));
    final message = switch (picked) {
      'fix' =>
        'You picked the candidate as $words. That matches the measurement.',
      'original' =>
        'You picked your original as $words. The measurement disagrees with your ears on this one.',
      _ =>
        "Couldn't tell: this change may be below what you can hear on this riff. Try STRONG.",
    };
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String? get _listeningSummary {
    final decided = _listening.where((r) => r.answer != 'unsure').toList();
    if (_listening.isEmpty) return null;
    final unsure = _listening.length - decided.length;
    return 'Blind checks so far: your ears agreed with the measurement ${decided.where((r) => r.agrees).length} of ${decided.length} times${unsure > 0 ? ' ($unsure could not tell)' : ''}.';
  }

  Future<void> _apply(Map<String, Object?> changes, String what) =>
      _run('Applying to your rig…', () async {
        await _lab.apply(changes, _session?.cabinetFolder);
        if (!mounted) return;
        showUndoSnackBar(context, 'Applied: $what', afterUndo: () {
          if (mounted) _open();
        });
      }).then((_) => _error == null ? _open() : null);

  /// Records the player for up to 30 s (from the engine's rolling clean DI
  /// buffer) and analyses it.
  Future<void> _record() async {
    _lab.stop();
    final seconds = await showDialog<double>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _ToneLabRecorder(levels: _lab.inputLevels()),
    );
    if (seconds != null && mounted) {
      await _open(ToneLabSource.recording(seconds));
    }
  }

  Widget _sourceBar() {
    final take = widget.source.kind == 'take' ? widget.source : null;
    Widget chip(String label, bool selected, VoidCallback onTap,
            {IconData? icon, Key? key}) =>
        ChoiceChip(
          key: key,
          avatar: icon == null ? null : Icon(icon, size: 16),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          visualDensity: VisualDensity.compact,
          selected: selected,
          onSelected: _busy ? null : (_) => onTap(),
        );
    return Wrap(spacing: 6, runSpacing: 4, children: [
      chip('EXAMPLE DI', _source.kind == 'example',
          () => _open(const ToneLabSource.example()),
          icon: Icons.library_music_outlined,
          key: const ValueKey('tone-source-example')),
      chip(
          _source.kind == 'recent'
              ? 'YOUR RECORDING · RECORD AGAIN'
              : 'RECORD MY OWN',
          _source.kind == 'recent',
          _record,
          icon: Icons.fiber_manual_record,
          key: const ValueKey('tone-source-record')),
      if (take != null)
        chip(take.name, _source.kind == 'take', () => _open(take),
            icon: Icons.bookmark_added_outlined,
            key: const ValueKey('tone-source-take')),
    ]);
  }

  Future<void> _explain() =>
      _run('Switching each part of your rig on and off… (about 5 s)', () async {
        final explanation = await _lab.explain();
        if (mounted) setState(() => _explanation = explanation);
      });

  /// From a meter: that one goal (plus any already chosen), on SHAPE,
  /// searched straight away.
  Future<void> _quickShape(ToneAttribute attribute, int direction) {
    setState(() => _wanted[attribute] = direction);
    _tabs.animateTo(2);
    return _search();
  }

  Future<void> _search() {
    final goals = _goals;
    return _run(
        'Trying thousands of settings for ${_joinWords([
              for (final g in goals) g.word
            ])}… (about 5 s)', () async {
      final shape = await _lab.shape(goals, strong: _strong);
      if (mounted) {
        setState(() {
          _shape = shape;
          _preview = null;
        });
        // The goals fill most of a small screen: bring the answers into view.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final results = _resultsKey.currentContext;
          if (results != null && results.mounted) {
            Scrollable.ensureVisible(results,
                duration: const Duration(milliseconds: 250));
          }
        });
      }
    });
  }

  Future<void> _loadCabs() => _run('Measuring every cab preset…', () async {
        final cabs = await _lab.cabs();
        if (mounted) setState(() => _cabs = cabs);
      });

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Icon(Icons.science_outlined, color: LostChrome.lime),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  session == null
                      ? 'TONE LAB · ${_source.name}'
                      : 'TONE LAB · ${_source.name} · ${session.seconds.toStringAsFixed(0)} s from ${_clock(session.startSeconds)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w900, letterSpacing: .6),
                ),
              ),
              if (session != null)
                _playButton('tonelab-original', 'Play the original',
                    () => _lab.play(session.clip, owner: 'tonelab-original')),
              HelpButton(toneLabHelp),
            ]),
            const SizedBox(height: 4),
            _sourceBar(),
            if (_busy) ...[
              const SizedBox(height: 6),
              const LinearProgressIndicator(minHeight: 3),
              if (_status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(_status!,
                      style:
                          const TextStyle(color: LostChrome.ice, fontSize: 12)),
                ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_error!,
                    style: const TextStyle(color: Color(0xffff8a7a))),
              ),
            if (session != null) ...[
              const SizedBox(height: 8),
              _meters(session),
              TabBar(
                controller: _tabs,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                onTap: (i) {
                  if (i == 3 &&
                      _cabs == null &&
                      session.cabinetFolder != null) {
                    _loadCabs();
                  }
                },
                tabs: const [
                  Tab(text: 'WHAT IF'),
                  Tab(text: 'EXPLAIN'),
                  Tab(text: 'SHAPE'),
                  Tab(text: 'CAB FOLDER'),
                ],
              ),
              Expanded(
                child: TabBarView(controller: _tabs, children: [
                  _whatIf(session),
                  _explainView(),
                  _shapeView(session),
                  _cabView(session),
                ]),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _clock(double seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).floor().toString().padLeft(2, '0')}';

  /// The tone being shown against the original: a candidate being looked
  /// at, an exact what-if, or an instant estimate.
  ToneAttributes? get _shown => switch (_tabs.index) {
        // Each tab shows its own change; a what-if knob left moved must not
        // label candidates or cabs.
        0 => _exact?.attributes ?? (_moved ? _estimate : null),
        2 => _preview?.attributes,
        _ => null,
      };

  Widget _meters(ToneLabSession session) {
    final shown = _shown;
    final base = session.attributes;
    Widget meter(ToneAttribute a) {
      final steps = shown == null ? 0.0 : base.steps(a, shown);
      final wanted = _wanted[a];
      final moved = steps.abs() >= .1;
      final color = !moved
          ? LostChrome.ice
          : wanted == null
              ? const Color(0xffffc46b)
              : wanted * steps > 0
                  ? LostChrome.lime
                  : const Color(0xffff8a7a);
      return Container(
        key: ValueKey('tone-meter-${a.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: wanted == null
              ? const Color(0x3329b9ff)
              : const Color(0x4429b9ff),
          border: wanted == null
              ? null
              : Border.all(color: LostChrome.lime.withValues(alpha: .6)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(a.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .8,
                    color: LostChrome.ice)),
            Text((shown ?? base).format(a),
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            if (MediaQuery.sizeOf(context).height >= 650 || moved)
              Text(
                  !moved
                      ? (shown == null ? 'as recorded' : 'no change')
                      : '${a.word(steps > 0 ? 1 : -1).toLowerCase()} ${steps.abs().toStringAsFixed(1)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w700, color: color)),
          ],
        ),
      );
    }

    // Tapping a meter asks for less or more of it and searches at once.
    Widget tappable(ToneAttribute a) => PopupMenuButton<int>(
          key: ValueKey('tone-meter-menu-${a.name}'),
          tooltip: '${a.less} or ${a.more.toLowerCase()}?',
          enabled: !_busy,
          onSelected: (direction) => _quickShape(a, direction),
          itemBuilder: (context) => [
            PopupMenuItem(value: -1, child: Text(a.less)),
            PopupMenuItem(value: 1, child: Text(a.more)),
          ],
          child: meter(a),
        );
    return LayoutBuilder(builder: (context, box) {
      // On short screens one row of seven keeps room for the work below.
      final short = MediaQuery.sizeOf(context).height < 650;
      final perRow = box.maxWidth >= 760 || short ? 7 : 4;
      final width = (box.maxWidth - 6 * (perRow - 1)) / perRow;
      return Wrap(spacing: 6, runSpacing: 6, children: [
        for (final a in ToneAttribute.values)
          SizedBox(width: width, child: tappable(a)),
      ]);
    });
  }

  Widget _whatIf(ToneLabSession session) {
    const names = ['BASS', 'MID', 'TREBLE'];
    final exact = _exact;
    return ListView(padding: const EdgeInsets.only(top: 8), children: [
      for (var i = 0; i < 3; i++)
        Row(children: [
          SizedBox(
              width: 64,
              child: Text(names[i],
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, letterSpacing: .8))),
          Expanded(
            child: Slider(
              key: ValueKey('tone-knob-${names[i].toLowerCase()}'),
              value: _delta[i],
              min: -6,
              max: 6,
              divisions: 24,
              label: '${(_gains[i]).toStringAsFixed(1)} dB',
              onChanged: _busy ? null : (v) => _knob(i, v),
            ),
          ),
          SizedBox(
              width: 132,
              child: Text(
                  '${_gains[i].toStringAsFixed(1)} dB${_delta[i] == 0 ? '' : ' (${_delta[i] > 0 ? '+' : '−'}${_delta[i].abs().toStringAsFixed(1)})'}',
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: LostChrome.ice))),
        ]),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(
          onPressed: _busy || !_moved ? null : _hearChange,
          icon: const Icon(Icons.play_arrow),
          label: const Text('HEAR IT'),
        ),
        OutlinedButton.icon(
          onPressed: () => _lab.play(session.clip, owner: 'tonelab-original'),
          icon: const Icon(Icons.play_arrow),
          label: const Text('ORIGINAL'),
        ),
        OutlinedButton.icon(
          onPressed: _lab.stop,
          icon: const Icon(Icons.stop),
          label: const Text('STOP'),
        ),
        OutlinedButton(
          onPressed: _busy || !_moved
              ? null
              : () => _apply(_changes, 'tone stack change'),
          child: const Text('APPLY TO RIG'),
        ),
        TextButton(
          onPressed: !_moved
              ? null
              : () => setState(() {
                    for (var i = 0; i < 3; i++) {
                      _delta[i] = 0;
                    }
                    _estimate = null;
                    _exact = null;
                  }),
          child: const Text('RESET'),
        ),
      ]),
      const SizedBox(height: 8),
      Text(
        !_moved
            ? 'Drag a knob. The meters estimate the change instantly from the stored recording; HEAR IT renders it exactly.'
            : exact == null
                ? 'Instant estimate. HEAR IT renders the exact result.'
                : 'Exact: ${toneLabPlanLabel(exact.plan)}, ${exact.milliseconds.round()} ms.',
        style: const TextStyle(color: LostChrome.ice, fontSize: 12),
      ),
    ]);
  }

  Widget _attributeChips(
          ToneAttribute selected, ValueChanged<ToneAttribute> onSelected) =>
      Wrap(spacing: 6, runSpacing: 4, children: [
        for (final a in ToneAttribute.values)
          ChoiceChip(
            label: Text(a.label),
            visualDensity: VisualDensity.compact,
            selected: selected == a,
            onSelected: (_) => onSelected(a),
          ),
      ]);

  Widget _explainView() {
    final e = _explanation;
    if (e == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'Find out which parts of your rig shape each quality of your tone.',
              textAlign: TextAlign.center),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _busy ? null : _explain,
            icon: const Icon(Icons.search),
            label: const Text('EXPLAIN MY TONE'),
          ),
        ]),
      );
    }
    final t = _explainAttribute;
    final hz = t == ToneAttribute.brightness;
    String amount(double v) =>
        '${v > 0 ? '+' : ''}${v.toStringAsFixed(hz ? 0 : 2)}${hz ? ' Hz' : ' dB'}';
    final rows = [...e.contributions]
      ..sort((a, b) => b.change.of(t).compareTo(a.change.of(t)));
    final largest = rows.fold<double>(
        hz ? 20 : .5, (m, c) => math.max(m, c.change.of(t).abs()));
    final top = rows.isEmpty ? null : rows.first;
    final bottom = rows.isEmpty ? null : rows.last;
    final noticeable = hz ? 40.0 : .3;
    return ListView(padding: const EdgeInsets.only(top: 8), children: [
      _attributeChips(t, (v) => setState(() => _explainAttribute = v)),
      const SizedBox(height: 4),
      Text(
          '${e.exact ? 'Exact' : 'Estimated'} · ${e.whatIfs} what-ifs · ${(e.milliseconds / 1000).toStringAsFixed(1)} s',
          style: const TextStyle(color: LostChrome.ice, fontSize: 12)),
      const SizedBox(height: 6),
      Text(
        top == null
            ? 'Nothing in your rig can be switched off to compare.'
            : top.change.of(t) > noticeable
                ? 'Biggest push toward ${t.more.toLowerCase()}: ${top.part}, ${amount(top.change.of(t))}.'
                : bottom != null && bottom.change.of(t) < -noticeable
                    ? 'Biggest push toward ${t.less.toLowerCase()}: ${bottom.part}, ${amount(bottom.change.of(t))}.'
                    : 'None of these parts changes ${t.label.toLowerCase()} much; it comes from the amp and cab themselves.',
        key: const ValueKey('tone-explain-summary'),
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 6),
      for (final c in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(
                width: 150,
                child:
                    Text(c.part, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(
              child: LayoutBuilder(builder: (context, box) {
                final half = box.maxWidth / 2;
                final v = c.change.of(t);
                final w = half * v.abs() / largest;
                final up = v > 0;
                return SizedBox(
                  height: 14,
                  child: Stack(children: [
                    Positioned(
                        left: half,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 1, color: LostChrome.ice)),
                    Positioned(
                      left: up ? half : half - w,
                      top: 2,
                      bottom: 2,
                      width: w,
                      child: Container(
                        decoration: BoxDecoration(
                          color: up
                              ? const Color(0xffffc46b)
                              : LostChrome.electric,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ]),
                );
              }),
            ),
            SizedBox(
                width: 80,
                child: Text(amount(c.change.of(t)), textAlign: TextAlign.end)),
          ]),
        ),
      const SizedBox(height: 6),
      Text(
          'Right: makes it ${t.more.toLowerCase()}. Left: ${t.less.toLowerCase()}. Each part is compared with switching it off, averaged over every combination of the other parts on and off (Shapley values).',
          style: const TextStyle(color: LostChrome.ice, fontSize: 12)),
    ]);
  }

  Widget _shapeView(ToneLabSession session) {
    final shape = _shape;
    final goals = _goals;
    return ListView(padding: const EdgeInsets.only(top: 8), children: [
      const Text('What do you want to change?',
          style: TextStyle(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      for (final a in ToneAttribute.values)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            SizedBox(
                width: 92,
                child: Text(a.label,
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: .6,
                        color: LostChrome.ice))),
            Expanded(
              child: SegmentedButton<int>(
                key: ValueKey('tone-goal-${a.name}'),
                showSelectedIcon: false,
                style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                segments: [
                  ButtonSegment(value: -1, label: Text(a.less)),
                  const ButtonSegment(value: 0, label: Text('—')),
                  ButtonSegment(value: 1, label: Text(a.more)),
                ],
                selected: {_wanted[a] ?? 0},
                onSelectionChanged: _busy
                    ? null
                    : (v) => setState(() {
                          if (v.single == 0) {
                            _wanted.remove(a);
                          } else {
                            _wanted[a] = v.single;
                          }
                        }),
              ),
            ),
          ]),
        ),
      const SizedBox(height: 8),
      Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('SUBTLE')),
                ButtonSegment(value: true, label: Text('STRONG')),
              ],
              selected: {_strong},
              onSelectionChanged:
                  _busy ? null : (v) => setState(() => _strong = v.single),
            ),
            FilledButton.icon(
              key: const ValueKey('tone-find'),
              onPressed: _busy || goals.isEmpty ? null : _search,
              icon: const Icon(Icons.auto_fix_high),
              label: const Text('FIND TONES'),
            ),
            if (_wanted.isNotEmpty)
              TextButton(
                  onPressed: _busy ? null : () => setState(_wanted.clear),
                  child: const Text('CLEAR')),
          ]),
      if (goals.isEmpty && shape == null)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
              'Pick one or more, e.g. tighter + clearer + brighter. You get a few different tones that do all of it, to listen to and choose from.',
              style: TextStyle(color: LostChrome.ice, fontSize: 12)),
        ),
      if (shape != null) ...[
        const SizedBox(height: 10),
        Text(
            key: _resultsKey,
            'For ${_joinWords([
                  for (final g in shape.goals) g.word
                ])}: ${shape.estimated} settings tried, ${shape.rendered} rendered exactly, ${(shape.milliseconds / 1000).toStringAsFixed(1)} s.',
            style: const TextStyle(color: LostChrome.ice, fontSize: 12)),
        if (shape.candidates.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
                'Nothing in reach does this without making something else clearly worse. Try fewer goals, or STRONG.',
                key: ValueKey('tone-shape-empty')),
          ),
        for (final (i, c) in shape.candidates.indexed)
          _candidateCard(i, c, shape.goals, session),
      ],
      if (_listeningSummary != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_listeningSummary!,
              key: const ValueKey('tone-listening-summary'),
              style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
    ]);
  }

  Widget _candidateCard(int index, ToneLabCandidate c, List<ToneGoal> goals,
      ToneLabSession session) {
    final base = session.attributes;
    final owner = 'tonelab-candidate-$index-${c.label}';
    final selected = identical(_preview, c);
    final others = [
      for (final a in ToneAttribute.values)
        if (!goals.any((g) => g.attribute == a) &&
            base.steps(a, c.attributes).abs() >= 1)
          '${a.word(base.steps(a, c.attributes) > 0 ? 1 : -1).toLowerCase()} ${base.steps(a, c.attributes).abs().toStringAsFixed(1)}'
    ];
    return Card(
      key: ValueKey('tone-candidate-$index'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: selected ? const Color(0x4429b9ff) : const Color(0x2229b9ff),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _preview = selected ? null : c),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${index + 1}. ${c.label}',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      for (final tag in c.tags)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                              color: LostChrome.lime.withValues(alpha: .2),
                              borderRadius: BorderRadius.circular(6)),
                          child: Text(tag.toUpperCase(),
                              style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: LostChrome.lime)),
                        ),
                    ]),
              ),
              _playButton(owner, 'Hear this tone',
                  _busy ? null : () => _audition(c.changes, owner)),
              IconButton(
                tooltip: 'Blind test by ear',
                onPressed: _busy ? null : () => _blindTest(c, goals),
                icon: const Icon(Icons.hearing),
              ),
              TextButton(
                onPressed:
                    _busy ? null : () => _apply(c.changes, c.steps.join(', ')),
                child: const Text('APPLY'),
              ),
            ]),
            Text(c.steps.join(' · '),
                style: const TextStyle(color: LostChrome.ice, fontSize: 12)),
            const SizedBox(height: 4),
            Wrap(spacing: 10, runSpacing: 2, children: [
              for (final (g, p) in [
                for (var i = 0; i < goals.length; i++)
                  (goals[i], i < c.progress.length ? c.progress[i] : 0.0)
              ])
                Text(
                    '${p >= .8 ? '✓' : p >= .3 ? '~' : '✗'} ${g.word} ${(100 * p).clamp(-999, 999).round()}%',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: p >= .8
                            ? LostChrome.lime
                            : p >= .3
                                ? const Color(0xffffc46b)
                                : const Color(0xffff8a7a))),
              if (others.isNotEmpty)
                Text('also ${others.join(', ')}',
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xffffc46b))),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _cabView(ToneLabSession session) {
    if (session.cabinetFolder == null) {
      return const Center(
          child: Text(
              'Load a folder as your cab to compare every preset in it here.',
              textAlign: TextAlign.center));
    }
    final cabs = _cabs;
    if (cabs == null) {
      return Center(
        child: FilledButton(
            onPressed: _busy ? null : _loadCabs,
            child: const Text('MEASURE EVERY PRESET')),
      );
    }
    final t = _cabSort;
    final sorted = [...cabs]
      ..sort((a, b) => a.attributes.of(t).compareTo(b.attributes.of(t)));
    return ListView(padding: const EdgeInsets.only(top: 8), children: [
      Row(children: [
        const Text('Sort by: '),
        Expanded(
            child: _attributeChips(t, (v) => setState(() => _cabSort = v))),
      ]),
      const SizedBox(height: 2),
      Text('Sorted ${t.less.toLowerCase()} → ${t.more.toLowerCase()}.',
          style: const TextStyle(color: LostChrome.ice, fontSize: 12)),
      for (final c in sorted)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(c.current ? '${c.name} (current)' : c.name),
          subtitle: Text([
            for (final a in ToneAttribute.values)
              if (a != ToneAttribute.brightness)
                '${a.label.toLowerCase()} ${c.attributes.of(a).toStringAsFixed(1)}'
              else
                '${c.attributes.brightness.round()} Hz'
          ].join(' · ')),
          trailing: Wrap(children: [
            _playButton(
                'tonelab-cab-${c.path}',
                'Hear this cab',
                _busy
                    ? null
                    : () => _audition(
                        {'cabinet_ir': c.path}, 'tonelab-cab-${c.path}')),
            TextButton(
                onPressed: _busy || c.current
                    ? null
                    : () => _apply({'cabinet_ir': c.path}, c.name),
                child: const Text('USE')),
          ]),
        ),
    ]);
  }
}

/// Records the player: a timer, a live input meter, and STOP. The engine
/// keeps a rolling recording of the clean DI, so this only measures how long
/// to take from it.
class _ToneLabRecorder extends StatefulWidget {
  const _ToneLabRecorder({required this.levels});

  final Stream<double> levels;

  @override
  State<_ToneLabRecorder> createState() => _ToneLabRecorderState();
}

class _ToneLabRecorderState extends State<_ToneLabRecorder> {
  static const _maxSeconds = 30.0;
  static const _minSeconds = 3.0;
  // Counted in timer ticks rather than read from a clock, so the dialog
  // behaves the same under test.
  int _ticks = 0;
  bool _recording = false;
  Timer? _tick;
  StreamSubscription<double>? _levels;
  double _level = -120;
  double _loudest = -120;

  double get _elapsed => _ticks / 10;

  @override
  void initState() {
    super.initState();
    _levels = widget.levels.listen((db) {
      if (!mounted) return;
      setState(() {
        _level = db;
        if (_recording) _loudest = math.max(_loudest, db);
      });
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _levels?.cancel();
    super.dispose();
  }

  void _start() {
    setState(() {
      _loudest = -120;
      _ticks = 0;
      _recording = true;
    });
    _tick = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      setState(() => _ticks++);
      if (_elapsed >= _maxSeconds) _stop();
    });
  }

  void _stop() {
    _tick?.cancel();
    _recording = false;
    Navigator.pop(context, math.min(_elapsed, _maxSeconds));
  }

  @override
  Widget build(BuildContext context) {
    final recording = _recording;
    final quiet = recording && _elapsed > 2 && _loudest < -50;
    final fill = ((_level + 60) / 60).clamp(0.0, 1.0);
    return AlertDialog(
      title: Text(recording ? 'Recording…' : 'Record your own'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
          recording
              ? 'Keep playing. Stop when you have played what you want to analyse.'
              : 'Play the way you usually do with this tone: a riff you know, 10–20 seconds. Tone Lab hears your clean guitar and plays it through your rig.',
        ),
        const SizedBox(height: 12),
        Row(children: [
          const Text('INPUT ',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: LostChrome.ice)),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: const ValueKey('tone-recorder-level'),
                value: fill,
                minHeight: 8,
                color: _level > -3 ? const Color(0xffff8a7a) : LostChrome.lime,
              ),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          recording
              ? '${_elapsed.toStringAsFixed(1)} s of ${_maxSeconds.round()} s'
              : 'Up to ${_maxSeconds.round()} seconds.',
          key: const ValueKey('tone-recorder-time'),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        if (quiet)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
                'Not hearing your guitar: check it is plugged in and the input is up.',
                style: TextStyle(color: Color(0xffffc46b))),
          ),
      ]),
      actions: [
        TextButton(
          onPressed: () {
            _tick?.cancel();
            Navigator.pop(context);
          },
          child: const Text('CANCEL'),
        ),
        if (!recording)
          FilledButton.icon(
            onPressed: _start,
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text('START'),
          )
        else
          FilledButton.icon(
            onPressed: _elapsed >= _minSeconds ? _stop : null,
            icon: const Icon(Icons.stop),
            label: const Text('STOP & ANALYSE'),
          ),
      ],
    );
  }
}
