part of 'main.dart';

// The command bar: "/" opens a search over every screen, action and pedal
// control (docs/command-bar-plan.md). Layer 1 is the ranked search over
// [BarCommand]s; layer 2 reads "<pedal> <control> <value>" into a change,
// previewed on the pedal's own control row before it runs.

/// A pedal on the rig (or the drive, amp or cab), as the bar reads and
/// changes it.
class BarPedal {
  /// An effect pedal.
  BarPedal({
    required EffectKind this.effect,
    required this.title,
    required this.on,
    required this.values,
    required this.setValue,
    required this.setOn,
    required this.open,
  })  : icon = effect.icon,
        color = effect.color,
        _controls = _effectControlDefinitions(effect),
        _aliases = _effectAliases(effect);

  /// The drive, amp or cab, with its rack controls.
  BarPedal.rack(
    RackKind kind, {
    required bool on,
    required Map<String, double> values,
    required Future<void> Function(String control, double value) setValue,
    required Future<void> Function(bool on) setOn,
    required VoidCallback open,
  }) : this._unit(
          title: switch (kind) {
            RackKind.drive => 'DRIVE',
            RackKind.amp => 'AMP',
            RackKind.cab => 'CAB',
          },
          icon: switch (kind) {
            RackKind.drive => Mdi.lightningBolt,
            RackKind.amp => Mdi.amplifier,
            RackKind.cab => Mdi.speaker,
          },
          color: switch (kind) {
            RackKind.drive => NodeColors.drive,
            RackKind.amp => NodeColors.capture,
            RackKind.cab => NodeColors.cabinet,
          },
          controls: _rackControls(kind),
          aliases: switch (kind) {
            RackKind.drive => ['boost', 'overdrive', 'od', 'pedal capture'],
            RackKind.amp => ['amplifier', 'head', 'tone stack'],
            RackKind.cab => ['cabinet', 'ir', 'speaker'],
          },
          on: on,
          values: values,
          setValue: setValue,
          setOn: setOn,
          open: open,
        );

  BarPedal._unit({
    required this.title,
    required this.icon,
    required this.color,
    required List<_ControlDefinition> controls,
    required List<String> aliases,
    required this.on,
    required this.values,
    required this.setValue,
    required this.setOn,
    required this.open,
  })  : effect = null,
        _controls = controls,
        _aliases = aliases;

  final EffectKind? effect;

  /// "REVERB", or "REVERB #2" when the rig has two.
  final String title;
  final IconData icon;
  final Color color;
  final bool on;
  final Map<String, double> values;
  final Future<void> Function(String control, double value) setValue;
  final Future<void> Function(bool on) setOn;
  final VoidCallback open;
  final List<_ControlDefinition> _controls;
  final List<String> _aliases;

  /// Other names people use for it.
  List<String> get aliases => _aliases;
}

List<String> _effectAliases(EffectKind effect) => [
      effect.name,
      ...switch (effect) {
        EffectKind.reverb => ['verb', 'room', 'hall', 'space'],
        EffectKind.delay => ['echo', 'repeats'],
        EffectKind.compressor => ['compressor', 'squash', 'sustain'],
        EffectKind.gate => ['noise gate'],
        EffectKind.harmonizer => ['harmony', 'harmonizer'],
        EffectKind.dehiss => ['hiss'],
        EffectKind.demud => ['demud', 'mud', 'boom'],
        EffectKind.octaver => ['octave'],
        EffectKind.eq => ['equalizer', 'equaliser'],
        EffectKind.tremolo => ['trem'],
        EffectKind.flanger => ['flange', 'jet'],
        EffectKind.chorus => ['shimmer'],
      },
    ];

List<_ControlDefinition> _rackControls(RackKind kind) => switch (kind) {
      RackKind.drive => _slotControlDefinitions(ModelSlot.pre),
      RackKind.amp => _slotControlDefinitions(ModelSlot.amp),
      RackKind.cab => _CabinetControlsSheetState._controls,
    };

/// The keys of a rack unit's controls.
List<String> barRackKeys(RackKind kind) =>
    [for (final c in _rackControls(kind)) c.keyName];

/// Controls where 0 means off (TIGHT and the cab's cuts): "off" sets 0.
const _barOffable = {
  'amp_tight_hz',
  'cabinet_low_cut_hz',
  'cabinet_high_cut_hz',
};

/// What TIGHT and the cab's cuts come back on at, as on their panels.
const _barCutDefaults = {
  'amp_tight_hz': 120.0,
  'cabinet_low_cut_hz': 80.0,
  'cabinet_high_cut_hz': 8000.0,
};

/// Level controls: a rise of more than 6 dB in one command asks first.
const _barLoud = {
  'amp_volume_db',
  'pedal_level_db',
  'pedal_drive_db',
  'cabinet_gain_db',
  'compressor_level_db',
};

/// One thing the bar can do: go somewhere, run an action, or change a
/// pedal. Commands with [fill] and no [run] complete the query instead
/// ("Reverb › Mix" fills "reverb mix ", ready for a value).
class BarCommand {
  const BarCommand({
    required this.id,
    required this.title,
    required this.section,
    required this.icon,
    this.color = const Color(0xff5d6f8a),
    this.path = '',
    this.aliases = const [],
    this.shortcut,
    this.run,
    this.fill,
    this.disabledReason,
    this.pedal,
    this.preview,
    this.highlight = const {},
    this.value,
    this.change,
    this.confirm,
  });

  /// Asked before running: for changes that would hurt by accident.
  final String? confirm;

  final String id;
  final String title;

  /// The group it is listed under ("GO TO", "PEDALS", "TONE"…).
  final String section;
  final IconData icon;
  final Color color;

  /// Where it lives ("Practice › Chords"), shown under the title.
  final String path;
  final List<String> aliases;
  final String? shortcut;
  final FutureOr<void> Function()? run;
  final String? fill;

  /// Why it can't run now ("Engine offline"); shown, not hidden.
  final String? disabledReason;

  /// The pedal it changes or opens: its control row is the preview.
  final BarPedal? pedal;

  /// The pedal's values after this command, when it changes them.
  final Map<String, double>? preview;
  final Set<String> highlight;

  /// The current value, and what it becomes ("25%", "30%").
  final String? value;
  final String? change;

  bool get enabled => disabledReason == null;
}

String _barNormal(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[›>·/_]'), ' ')
    // "de-mud" is two words; "-3" keeps its sign.
    .replaceAll(RegExp(r'(?<=[a-z])-'), ' ')
    .replaceAll(RegExp(r'[^a-z0-9.%+#\- ]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// How well [query] matches [command]; 0 is no match. Exact and prefix
/// matches beat word prefixes ("rev mi"), which beat initials ("pc" for
/// Practice › Chords), which beat letters in order ("rvb").
double barScore(String query, BarCommand command) {
  final q = _barNormal(query);
  if (q.isEmpty) return 0;
  final tokens = q.split(' ');
  final squashed = q.replaceAll(' ', '');
  var best = 0.0;
  for (final raw in [
    command.title,
    ...command.aliases,
    '${command.path} ${command.title}',
  ]) {
    final t = _barNormal(raw);
    if (t.isEmpty) continue;
    if (t == q) return 1000;
    if (t.startsWith(q)) {
      best = math.max(best, 900 - t.length.toDouble());
      continue;
    }
    final words = t.split(' ');
    final free = [...words];
    var all = true;
    for (final token in tokens) {
      final i = free.indexWhere((w) => w.startsWith(token));
      if (i < 0) {
        all = false;
        break;
      }
      free.removeAt(i);
    }
    if (all) {
      best = math.max(best, 700 - free.length * 5.0);
      continue;
    }
    final initials = words.map((w) => w[0]).join();
    if (tokens.length == 1 && squashed.length > 1 && initials.startsWith(q)) {
      best = math.max(best, 600);
      continue;
    }
    // Letters in order, fewer gaps first.
    final letters = t.replaceAll(' ', '');
    var at = 0, gaps = 0, last = -1;
    for (final ch in squashed.split('')) {
      final i = letters.indexOf(ch, at);
      if (i < 0) {
        at = -1;
        break;
      }
      if (last >= 0 && i != last + 1) gaps++;
      last = i;
      at = i + 1;
    }
    if (at >= 0 && squashed.length >= 2) {
      best = math.max(
          best, 300 - gaps * 20.0 - (letters.length - squashed.length));
    }
  }
  return best;
}

/// The commands matching [query], best first. Recently used ones get a
/// small lift; with no query, the recent ones come first.
List<BarCommand> barSearch(
    String query, List<BarCommand> commands, List<String> recent,
    {Set<String> here = const {}}) {
  // Recent use, and the current screen's own commands, rank a little
  // higher; never above a clearly better match.
  double lift(BarCommand c) {
    final i = recent.indexOf(c.id);
    return (i < 0 ? 0 : 40 - i * 2.0) + (here.contains(c.section) ? 30 : 0);
  }

  if (_barNormal(query).isEmpty) {
    final byId = {for (final c in commands) c.id: c};
    return [
      for (final id in recent)
        if (byId[id] case final c?) c,
      for (final c in commands)
        if (!recent.contains(c.id)) c,
    ];
  }
  final scored = [
    for (final c in commands)
      if (barScore(query, c) case final s when s > 0) (c, s + lift(c)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (c, _) in scored) c];
}

final _barNumber = RegExp(
    r'^(up|down|\+|-)?\s*(\d+(?:\.\d+)?)\s*(%|db|ms|s|sec|seconds|hz|khz|k|bpm|x|:1)?$');

/// Reads `pedal [control] [value|on|off]` into commands: a change
/// with its preview, a toggle, or the pedal's controls to pick from.
/// Empty when the query doesn't start with a pedal's name.
List<BarCommand> barPedalCommands(String query, List<BarPedal> pedals) {
  final q = _barNormal(query);
  if (q.isEmpty) return const [];
  final out = <BarCommand>[];
  for (final pedal in pedals) {
    final names = [pedal.title, ...pedal.aliases].map(_barNormal);
    String? rest;
    var partial = false;
    for (final name in names) {
      if (q == name || q.startsWith('$name ')) {
        rest = q.substring(name.length).trim();
        partial = false;
        break;
      }
      // A partial name ("rev") with nothing after it: just open and
      // switch, ranked with everything else.
      if (!q.contains(' ') && q.length >= 2 && name.startsWith(q)) {
        rest = '';
        partial = true;
      }
    }
    if (rest == null) continue;
    final found = _pedalRest(pedal, rest);
    out.addAll(partial ? found.take(2) : found);
  }
  return out;
}

/// Whether [query] starts with a pedal's whole name: then its commands
/// lead the list.
bool barNamesPedal(String query, List<BarPedal> pedals) {
  final q = _barNormal(query);
  return pedals.any((p) => [p.title, ...p.aliases]
      .map(_barNormal)
      .any((name) => q == name || q.startsWith('$name ')));
}

String _barFormat(_ControlDefinition c, double v) => c.labels != null
    ? c.format(v)
    : v == 0 && _barOffable.contains(c.keyName)
        ? 'off'
        : c.unit == 'Hz' && v >= 1000
            ? '${_trim(v / 1000)} kHz'
            : c.percent
                ? '${(v * 100).round()}${c.unit}'
                : c.unit == ':1'
                    ? '${_trim(v)}:1'
                    : '${_trim(v)} ${c.unit}'.trim();

String _trim(double v) {
  final s = v.abs() >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

List<BarCommand> _pedalRest(BarPedal pedal, String rest) {
  final lower = pedal.title.toLowerCase();
  BarCommand toggle(bool on) => BarCommand(
        id: 'pedal.${pedal.title}.${on ? 'on' : 'off'}',
        title: '${pedal.title} › Turn ${on ? 'on' : 'off'}',
        section: 'PEDALS',
        icon: on ? Icons.power_settings_new : Icons.power_off_outlined,
        color: pedal.color,
        value: pedal.on ? 'ON' : 'OFF',
        change: on ? 'ON' : 'OFF',
        pedal: pedal,
        run: () => pedal.setOn(on),
      );

  if (rest.isEmpty) {
    return [
      BarCommand(
        id: 'pedal.${pedal.title}.open',
        title: '${pedal.title} › Open controls',
        section: 'PEDALS',
        icon: pedal.icon,
        color: pedal.color,
        value: pedal.on ? 'ON' : 'OFF',
        pedal: pedal,
        run: pedal.open,
      ),
      toggle(!pedal.on),
      for (final c in pedal._controls)
        BarCommand(
          id: 'pedal.${pedal.title}.${c.keyName}',
          title: '${pedal.title} › ${_titleCase(c.label)}',
          section: 'PEDALS',
          icon: Icons.tune,
          color: pedal.color,
          value: _barFormat(c, pedal.values[c.keyName] ?? c.minimum),
          pedal: pedal,
          highlight: {c.keyName},
          fill: '$lower ${c.label.toLowerCase()} ',
        ),
    ];
  }
  switch (rest) {
    case 'on':
      return [toggle(true)];
    case 'off' || 'bypass':
      return [toggle(false)];
    case 'toggle':
      return [toggle(!pedal.on)];
  }

  final out = <BarCommand>[];
  for (final c in pedal._controls) {
    final label = c.label.toLowerCase();
    final word = c.keyName.split('_').skip(1).first;
    String? value;
    for (final name in {label, word}) {
      if (rest == name || name.startsWith(rest)) {
        value = '';
        break;
      }
      if (rest.startsWith('$name ')) {
        value = rest.substring(name.length).trim();
        break;
      }
    }
    if (value == null) continue;
    final now = pedal.values[c.keyName] ?? c.minimum;
    if (value.isEmpty) {
      out.add(BarCommand(
        id: 'pedal.${pedal.title}.${c.keyName}',
        title: '${pedal.title} › ${_titleCase(c.label)}',
        section: 'PEDALS',
        icon: Icons.tune,
        color: pedal.color,
        value: _barFormat(c, now),
        pedal: pedal,
        highlight: {c.keyName},
        fill: '$lower ${c.label.toLowerCase()} ',
      ));
      continue;
    }
    final next = value == 'off' && _barOffable.contains(c.keyName)
        ? 0.0
        : _barParseValue(c, value, now);
    if (next == null) continue;
    final loud = _barLoud.contains(c.keyName) && next - now > 6;
    out.add(BarCommand(
      id: 'pedal.${pedal.title}.${c.keyName}.set',
      title: '${pedal.title} › ${_titleCase(c.label)}',
      section: 'PEDALS',
      icon: Icons.tune,
      color: pedal.color,
      value: _barFormat(c, now),
      change: _barFormat(c, next),
      pedal: pedal,
      preview: {...pedal.values, c.keyName: next},
      highlight: {c.keyName},
      confirm: loud
          ? 'Raise ${pedal.title} ${c.label.toLowerCase()} by '
              '${_trim(next - now)} dB in one go? That is a big jump in '
              'volume.'
          : null,
      run: () => pedal.setValue(c.keyName, next),
    ));
  }
  return out;
}

String _titleCase(String label) => label
    .split(' ')
    .map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase())
    .join(' ');

/// A typed value for [c], in its own units and range: "30" or "30%" is
/// 0.30 for a mix, "2k" is 2000 Hz, "1.5 s" is 1500 ms, "up 3" is 3 more.
/// Choice controls take a name ("A", "dorian"). Null if it doesn't read.
double? _barParseValue(_ControlDefinition c, String text, double now) {
  final t = text.trim().toLowerCase();
  final labels = c.labels;
  if (labels != null) {
    for (var i = 0; i < labels.length; i++) {
      if (_barNormal(labels[i]) == _barNormal(t)) return c.minimum + i;
    }
    return null;
  }
  final m = _barNumber.firstMatch(t);
  if (m == null) return null;
  final sign = m.group(1);
  var v = double.parse(m.group(2)!);
  final unit = m.group(3);
  if (c.percent) {
    if (unit == '%' || v > 1 || (sign != null && v >= 1)) v /= 100;
  } else if (unit == 'k' || unit == 'khz') {
    v *= 1000;
  } else if ((unit == 's' || unit == 'sec' || unit == 'seconds') &&
      c.unit == 'ms') {
    v *= 1000;
  }
  // A signed number is a setting where the range has negatives ("bass -3",
  // "threshold -40"), and a step elsewhere ("mix +10"); up/down always step.
  final bipolar = c.minimum < 0;
  final next = switch (sign) {
    'up' => now + v,
    'down' => now - v,
    '+' => bipolar ? v : now + v,
    '-' => bipolar ? -v : now - v,
    _ => v,
  };
  return next.clamp(c.minimum, c.maximum).toDouble();
}

/// Sentence vectors for [texts], one each.
typedef BarEmbed = Future<List<List<double>>> Function(List<String> texts);

/// The vocabulary phrases' vectors, from the app's asset (built by
/// tools/command_bar_embeddings.py); empty if it can't be read.
Future<Map<String, List<double>>> _barExampleVectors() =>
    _barExamples ??= barLoadExampleVectors();

/// Reads the phrase vectors; tests replace it.
Future<Map<String, List<double>>> Function() barLoadExampleVectors = () =>
    rootBundle
        .loadString('assets/command_bar/examples.json')
        .then((text) =>
            barDecodeVectors(jsonDecode(text) as Map<String, dynamic>))
        .catchError((Object _) => <String, List<double>>{});
Future<Map<String, List<double>>>? _barExamples;

/// Forgets loaded phrase vectors (tests).
void barForgetExampleVectors() => _barExamples = null;

/// Vectors of the commands' titles and aliases, embedded on first need
/// and kept while the app runs.
final _barCommandVectors = <String, List<double>>{};

/// Forgets the commands' vectors (tests; or a new model).
void barForgetCommandVectors() => _barCommandVectors.clear();

/// The command whose title or an alias is closest in meaning to [query]
/// (a unit vector), if any is at least [floor] alike.
BarCommand? barMeaningMatch(List<double> query, List<BarCommand> commands,
    Map<String, List<double>> textVectors,
    {double floor = .4}) {
  BarCommand? best;
  var bestSim = floor;
  for (final c in commands) {
    if (c.run == null || !c.enabled) continue;
    for (final t in [c.title, ...c.aliases]) {
      final u = textVectors[t];
      if (u == null) continue;
      var dot = 0.0;
      for (var i = 0; i < u.length && i < query.length; i++) {
        dot += u[i] * query[i];
      }
      if (dot > bestSim) {
        bestSim = dot;
        best = c;
      }
    }
  }
  return best;
}

/// Runs [changes] as one undo step named [label].
typedef BarBatch = Future<void> Function(
    String label, List<Future<void> Function()> changes);

/// Opens the bar over the current screen. [commands] and [pedals] are read
/// once per keystroke, so the list follows the rig.
Future<void> showCommandBar(
  BuildContext context, {
  required List<BarCommand> Function() commands,
  required List<BarPedal> Function() pedals,
  Set<String> here = const {},
  BarBatch? batch,
  BarEmbed? embed,
}) =>
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close the command bar',
      barrierColor: const Color(0xb3020814),
      transitionDuration: const Duration(milliseconds: 90),
      pageBuilder: (context, _, __) => CommandBar(
          commands: commands,
          pedals: pedals,
          here: here,
          batch: batch,
          embed: embed),
    );

class CommandBar extends StatefulWidget {
  const CommandBar(
      {required this.commands,
      required this.pedals,
      this.here = const {},
      this.batch,
      this.embed,
      super.key});

  /// The sentence model (the engine's): clauses the tone vocabulary can't
  /// place are matched by meaning once typing pauses.
  final BarEmbed? embed;

  /// Runs several changes as one undo step (the tone vocabulary's "Apply
  /// all"); without it they run one by one.
  final BarBatch? batch;

  final List<BarCommand> Function() commands;
  final List<BarPedal> Function() pedals;

  /// Sections that belong to the screen the bar opened over.
  final Set<String> here;

  @override
  State<CommandBar> createState() => _CommandBarState();
}

class _CommandBarState extends State<CommandBar> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _selectedRow = GlobalKey();
  List<BarCommand> _results = const [];
  int _selected = 0;

  /// Controls set from the preview, by pedal: shown over the pedal's own
  /// values (the engine's state catches up a moment later).
  final _edits = <String, Map<String, double>>{};
  final _switched = <String, bool>{};

  static List<String> get _recent => [
        for (final id
            in PracticeMemory.instance.get<List>('bar:recent') ?? const [])
          if (id is String) id
      ];

  @override
  void initState() {
    super.initState();
    // Ready by the time typing pauses.
    if (widget.embed != null) {
      unawaited(_barExampleVectors().then((v) {
        if (!mounted || v.isEmpty) return;
        _exampleVectors = v;
        if (_clauseVectors.isNotEmpty) _refresh();
      }));
    }
    _refresh();
  }

  @override
  void dispose() {
    _senseTimer?.cancel();
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _refresh() {
    final query = _query.text;
    final pedals = widget.pedals();
    final pedalHits = barPedalCommands(query, pedals);
    // Describing words ("darker", "the delay is too loud"): suggested
    // changes lead, unless a value was typed for a control.
    final tone = barNamesPedal(query, pedals)
        ? const <BarCommand>[]
        : _toneCommands(
            query, barToneMoves(query, pedals, sense: _sense(query)));
    _senseLater(query, pedals);
    final List<BarCommand> results;
    if (tone.isNotEmpty) {
      final ids = {for (final c in tone) c.id};
      results = [
        ...tone,
        ...barSearch(query, [...pedalHits, ...widget.commands()], _recent,
                here: widget.here)
            .where((c) => !ids.contains(c.id)),
      ];
    } else if (barNamesPedal(query, pedals)) {
      // "reverb mix 40": the pedal's commands, then the rest.
      final ids = {for (final c in pedalHits) c.id};
      results = [
        ...pedalHits,
        ...barSearch(query, widget.commands(), _recent, here: widget.here)
            .where((c) => !ids.contains(c.id)),
      ];
    } else {
      // "ch": CHORUS ranks with Chords by how well each name matches.
      final found = barSearch(
          query, [...pedalHits, ...widget.commands()], _recent,
          here: widget.here);
      // Loose matches only, for a few words: the command closest in
      // meaning leads ("my saved takes" → Riff Vault).
      final v = _clauseVectors[_wholeKey(query)];
      final guess =
          v == null || (found.isNotEmpty && barScore(query, found.first) >= 600)
              ? null
              : barMeaningMatch(v, widget.commands(), _barCommandVectors);
      results = [
        if (guess != null) _asGuess(guess),
        ...found.where((c) => c.id != guess?.id),
      ];
    }
    // One header per group: groups in the order of their best match.
    final order = <String>[];
    for (final c in results) {
      if (!order.contains(c.section)) order.add(c.section);
    }
    final grouped = [
      for (final section in order)
        ...results.where((c) => c.section == section),
    ];
    setState(() {
      _results = grouped.take(60).toList();
      _selected = 0;
    });
  }

  static String _wholeKey(String query) => '\u0000${_barNormal(query)}';

  static BarCommand _asGuess(BarCommand c) => BarCommand(
        id: c.id,
        title: c.title,
        section: 'BEST GUESS',
        icon: c.icon,
        color: c.color,
        path: c.path.isEmpty
            ? 'closest in meaning'
            : '${c.path} · closest in meaning',
        aliases: c.aliases,
        shortcut: c.shortcut,
        run: c.run,
        fill: c.fill,
        disabledReason: c.disabledReason,
        pedal: c.pedal,
        value: c.value,
        confirm: c.confirm,
      );

  /// Clause vectors from the sentence model, kept for the bar's life.
  final _clauseVectors = <String, List<double>>{};
  Map<String, List<double>> _exampleVectors = const {};
  Timer? _senseTimer;

  BarSense? _sense(String query) => _exampleVectors.isEmpty
      ? null
      : BarSense(_exampleVectors, _clauseVectors);

  /// After a pause in typing, embeds the clauses not yet embedded and, if
  /// the query is unchanged, reads it again with them.
  void _senseLater(String query, List<BarPedal> pedals) {
    final embed = widget.embed;
    _senseTimer?.cancel();
    if (embed == null || barNamesPedal(query, pedals)) return;
    final whole = _barNormal(query);
    final asksWhole = whole.split(' ').length >= 2;
    final missing = [
      for (final c in barToneClauses(query))
        if (!_clauseVectors.containsKey(c)) c
    ];
    final wholeMissing =
        asksWhole && !_clauseVectors.containsKey(_wholeKey(query));
    final commandTexts = asksWhole
        ? {
            for (final c in widget.commands())
              for (final t in [c.title, ...c.aliases])
                if (!_barCommandVectors.containsKey(t)) t
          }.toList()
        : const <String>[];
    if (missing.isEmpty &&
        !wholeMissing &&
        commandTexts.isEmpty &&
        _exampleVectors.isNotEmpty) {
      return;
    }
    _senseTimer = Timer(const Duration(milliseconds: 150), () async {
      try {
        // The request first; the phrases have been loading since the bar
        // opened.
        if (missing.isNotEmpty) {
          final vectors = await embed(missing.take(16).toList());
          for (var i = 0; i < vectors.length && i < missing.length; i++) {
            _clauseVectors[missing[i]] = vectors[i];
          }
        }
        if (wholeMissing) {
          _clauseVectors[_wholeKey(query)] = (await embed([whole])).first;
        }
        // The commands' names, once per run of the app.
        for (var i = 0; i < commandTexts.length; i += 16) {
          final batch = commandTexts.skip(i).take(16).toList();
          final vectors = await embed(batch);
          for (var j = 0; j < vectors.length && j < batch.length; j++) {
            _barCommandVectors[batch[j]] = vectors[j];
          }
        }
      } catch (_) {
        // No model, or the engine is busy: the vocabulary alone.
        return;
      }
      if (mounted && _query.text == query) {
        final selected = _results.isEmpty ? null : _results[_selected].id;
        _refresh();
        final again = _results.indexWhere((c) => c.id == selected);
        if (again > 0) setState(() => _selected = again);
      }
    });
  }

  List<BarCommand> _toneCommands(String query, List<BarToneMove> moves) {
    if (moves.isEmpty) return const [];
    Future<void> apply(BarToneMove m) async {
      if (m.turnOn) await m.pedal.setOn(true);
      await m.pedal.setValue(m.key, m.value);
    }

    final each = [
      for (final m in moves)
        () {
          final c = m.pedal._controls.firstWhere((c) => c.keyName == m.key);
          return BarCommand(
            id: 'tone.${m.pedal.title}.${m.key}',
            title: '${m.pedal.title} › ${_titleCase(c.label)}',
            section: 'SUGGESTED CHANGES',
            icon: Icons.tune,
            color: m.pedal.color,
            path: 'for “${m.phrase}”${m.turnOn ? ' · switches it on' : ''}',
            value: _barFormat(c, m.pedal.values[m.key] ?? c.minimum),
            change: _barFormat(c, m.value),
            pedal: m.pedal,
            preview: {...m.pedal.values, m.key: m.value},
            highlight: {m.key},
            run: () => apply(m),
          );
        }(),
    ];
    if (each.length == 1) return each;
    final label = '“${query.trim()}”';
    final batch = widget.batch;
    return [
      BarCommand(
        id: 'tone.all',
        title: 'Apply all: ${each.map((c) => '${c.title.split(' › ').last} '
            '${c.change}').join(', ')}',
        section: 'SUGGESTED CHANGES',
        icon: Icons.auto_awesome,
        color: LostChrome.electric,
        path: 'for $label · one undo step',
        run: () => batch != null
            ? batch(label, [for (final m in moves) () => apply(m)])
            : Future.forEach(moves, apply),
      ),
      ...each,
    ];
  }

  void _move(int by) {
    if (_results.isEmpty) return;
    setState(() => _selected = (_selected + by) % _results.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _selectedRow.currentContext;
      if (row != null && row.mounted) {
        Scrollable.ensureVisible(row,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        Scrollable.ensureVisible(row,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
      }
    });
  }

  void _fill(BarCommand c) {
    final fill = c.fill;
    if (fill == null) return;
    _query.value = TextEditingValue(
        text: fill, selection: TextSelection.collapsed(offset: fill.length));
    _refresh();
  }

  Future<void> _run([BarCommand? command]) async {
    if (_results.isEmpty) return;
    final c = command ?? _results[_selected];
    if (!c.enabled) return;
    final run = c.run;
    if (run == null) {
      _fill(c);
      return;
    }
    // The outlined change was already made by hand in the preview.
    final pedal = c.pedal;
    if (pedal != null &&
        c.preview != null &&
        c.highlight.every((_edits[pedal.title] ?? const {}).containsKey)) {
      Navigator.of(context).pop();
      return;
    }
    final question = c.confirm;
    if (question != null) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(c.title),
          content: Text(question),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('CANCEL')),
            FilledButton(
                key: const ValueKey('command-bar-confirm'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('DO IT')),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    final recent = _recent..remove(c.id);
    PracticeMemory.instance
        .set('bar:recent', [c.id, ...recent].take(20).toList());
    Navigator.of(context).pop();
    // After the bar is gone, so a window it opens is on top.
    WidgetsBinding.instance.addPostFrameCallback((_) => run());
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _move(1);
      case LogicalKeyboardKey.arrowUp:
        _move(-1);
      case LogicalKeyboardKey.tab:
        if (_results.isNotEmpty) _fill(_results[_selected]);
      case LogicalKeyboardKey.escape:
        Navigator.of(context).pop();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final width = math.min(920.0, size.width - 24);
    final selected = _results.isEmpty ? null : _results[_selected];
    final pedal = selected?.pedal;
    final previewHeight = pedal != null && size.height >= 520 ? 200.0 : 0.0;
    final listHeight = math.max(
        120.0, math.min(380.0, size.height - 72 - 64 - previewHeight - 60));
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(top: size.height < 520 ? 8 : 72),
        child: Material(
          key: const ValueKey('command-bar'),
          color: const Color(0xff071a38),
          elevation: 6,
          shadowColor: const Color(0x80000000),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xff2a76bd)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _input(),
                const Divider(height: 1, color: Color(0xff16365f)),
                ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: listHeight),
                    child: _list()),
                if (previewHeight > 0 && selected != null && pedal != null)
                  SizedBox(
                      height: previewHeight,
                      child: _PedalPreview(
                        command: selected,
                        pedal: pedal,
                        edits: _edits[pedal.title] ?? const {},
                        on: _switched[pedal.title] ??
                            switch (selected.change) {
                              'ON' => true,
                              'OFF' => false,
                              _ => pedal.on,
                            },
                        onChanged: (control, value) => setState(() =>
                            (_edits[pedal.title] ??= {})[control] = value),
                        onChangeEnd: (control, value) {
                          setState(() =>
                              (_edits[pedal.title] ??= {})[control] = value);
                          unawaited(pedal.setValue(control, value));
                        },
                        onToggleControl: (control) {
                          final now =
                              (_edits[pedal.title] ?? const {})[control] ??
                                  selected.preview?[control] ??
                                  pedal.values[control] ??
                                  0;
                          final last = pedal.values[control] ?? 0;
                          final next = now > 0
                              ? 0.0
                              : last > 0
                                  ? last
                                  : _barCutDefaults[control] ?? 0.0;
                          setState(() =>
                              (_edits[pedal.title] ??= {})[control] = next);
                          unawaited(pedal.setValue(control, next));
                        },
                        onSwitch: () {
                          final next = !(_switched[pedal.title] ?? pedal.on);
                          setState(() => _switched[pedal.title] = next);
                          unawaited(pedal.setOn(next));
                        },
                      )),
                _footer(selected),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _input() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          const Text('/',
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: LostChrome.electric)),
          const SizedBox(width: 12),
          Expanded(
            child: Focus(
              onKeyEvent: _key,
              child: TextField(
                key: const ValueKey('command-bar-input'),
                controller: _query,
                focusNode: _focus,
                autofocus: true,
                onChanged: (_) => _refresh(),
                onSubmitted: (_) async {
                  await _run();
                  if (mounted) _focus.requestFocus();
                },
                style: const TextStyle(fontSize: 18, color: LostChrome.pearl),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  hintText: 'Go anywhere, or change anything: "chords", '
                      '"reverb mix 30", "gate off"',
                  hintStyle: TextStyle(color: Color(0xff6f8cae), fontSize: 15),
                  contentPadding: EdgeInsets.symmetric(vertical: 18),
                ),
              ),
            ),
          ),
        ]),
      );

  Widget _list() {
    if (_results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('Nothing matches. Try a screen, a pedal or a tool.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xff8fa6c4))),
      );
    }
    final rows = <Widget>[];
    String? section;
    for (var i = 0; i < _results.length; i++) {
      final c = _results[i];
      if (c.section != section) {
        section = c.section;
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Text(c.section,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2,
                  color: Color(0xff8fa6c4))),
        ));
      }
      rows.add(_row(c, i));
    }
    return ListView(
      shrinkWrap: true,
      controller: _scroll,
      padding: const EdgeInsets.all(8),
      children: rows,
    );
  }

  Widget _row(BarCommand c, int index) {
    final selected = index == _selected;
    final dim = !c.enabled;
    const mono = TextStyle(fontFamily: 'monospace', fontSize: 13);
    return InkWell(
      key: ValueKey('command-bar-row-${c.id}'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => unawaited(_run(c)),
      onHover: (on) {
        if (on && _selected != index) setState(() => _selected = index);
      },
      child: Container(
        key: selected ? _selectedRow : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xff0f3f75) : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Opacity(
          opacity: dim ? .45 : 1,
          child: Row(children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                  color: c.color, borderRadius: BorderRadius.circular(8)),
              child: Icon(c.icon, size: 18, color: const Color(0xff04101f)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(c.title,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: LostChrome.pearl)),
                  if (c.path.isNotEmpty || dim)
                    Text(dim ? c.disabledReason! : c.path,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xff8fa6c4))),
                ],
              ),
            ),
            if (c.value != null)
              Text(c.value!,
                  style: mono.copyWith(color: const Color(0xffa9c0dc))),
            if (c.change != null) ...[
              const SizedBox(width: 8),
              Text('→ ${c.change}',
                  style: mono.copyWith(
                      color: LostChrome.electric, fontWeight: FontWeight.w700)),
            ],
            if (c.shortcut != null) ...[
              const SizedBox(width: 10),
              _keyCap(c.shortcut!),
            ],
            if (selected) ...[
              const SizedBox(width: 10),
              _keyCap(c.run == null ? 'tab' : 'enter'),
            ],
          ]),
        ),
      ),
    );
  }

  static Widget _keyCap(String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xff0b2a52),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(label,
            style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: Color(0xff7fd6ff))),
      );

  Widget _footer(BarCommand? selected) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Color(0xff16365f)))),
        child: DefaultTextStyle.merge(
          style: const TextStyle(fontSize: 12, color: Color(0xff8fa6c4)),
          child: Wrap(spacing: 18, children: [
            const Text('↑ ↓  move'),
            Text(selected?.run == null && selected?.fill != null
                ? 'enter  pick'
                : 'enter  run'),
            const Text('tab  fill in'),
            const Text('esc  close'),
          ]),
        ),
      );
}

/// The selected command's pedal with its own control row, as the deck
/// shows it, at the values the command would set; the changed control is
/// outlined. It is live: turning a knob here sets it when let go, and the
/// ON/BYPASS label switches the pedal, without opening its controls.
class _PedalPreview extends StatelessWidget {
  const _PedalPreview({
    required this.command,
    required this.pedal,
    required this.edits,
    required this.on,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onToggleControl,
    required this.onSwitch,
  });

  final BarCommand command;
  final BarPedal pedal;

  /// Values set here so far, over the pedal's own.
  final Map<String, double> edits;
  final bool on;
  final void Function(String control, double value) onChanged;
  final void Function(String control, double value) onChangeEnd;
  final void Function(String control) onToggleControl;
  final VoidCallback onSwitch;

  @override
  Widget build(BuildContext context) {
    final pending =
        command.preview != null && !command.highlight.every(edits.containsKey);
    return Container(
      key: const ValueKey('command-bar-preview'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: const BoxDecoration(
        color: Color(0xff061631),
        border: Border(top: BorderSide(color: Color(0xff16365f))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                  color: pedal.color, borderRadius: BorderRadius.circular(7)),
              child: Icon(pedal.icon, size: 16, color: const Color(0xff04101f)),
            ),
            const SizedBox(width: 10),
            Text('${pedal.title} PARAMETERS',
                style: TextStyle(
                    color: pedal.color,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .9)),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                  pending
                      ? 'ENTER applies the outlined change · '
                          'other controls set as you let go'
                      : 'Controls set as you let go',
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 11, color: Color(0xff8fa6c4))),
            ),
            TextButton(
              key: const ValueKey('command-bar-preview-switch'),
              onPressed: onSwitch,
              style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 10)),
              child: Text(on ? 'ON' : 'BYPASS',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: on ? LostChrome.lime : LostChrome.ice)),
            ),
          ]),
          const SizedBox(height: 8),
          Expanded(
            child: Opacity(
              opacity: on ? 1 : .55,
              child: _DeckKnobBank(
                controls: pedal._controls,
                values: {...command.preview ?? pedal.values, ...edits},
                highlight: pending ? command.highlight : const {},
                onChanged: (c, v) => onChanged(c.keyName, v),
                onChangeEnd: (c, v) async => onChangeEnd(c.keyName, v),
                // TIGHT and the cab's cuts turn off at 0, as on the deck.
                onToggle: (c) => onToggleControl(c.keyName),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A request as the bar embeds it whole (lowercase, plain words).
String barNormalText(String text) => _barNormal(text);
