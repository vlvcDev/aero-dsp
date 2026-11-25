part of 'main.dart';

/// Graph node types that show on the board as effect or utility pedals.
const pedalNodeTypes = <String, EffectKind>{
  'gate': EffectKind.gate,
  'dehiss': EffectKind.dehiss,
  'demud': EffectKind.demud,
  'compressor': EffectKind.compressor,
  'octaver': EffectKind.octaver,
  'harmony': EffectKind.harmonizer,
  'eq': EffectKind.eq,
  'chorus': EffectKind.chorus,
  'flanger': EffectKind.flanger,
  'tremolo': EffectKind.tremolo,
  'echo': EffectKind.delay,
  'reverb': EffectKind.reverb,
};

enum RackKind { drive, amp, cab }

/// A pedal on the board, standing for one graph node.
class BoardPedalView {
  const BoardPedalView({
    required this.nodeId,
    required this.effect,
    required this.enabled,
    required this.params,
    this.number,
    this.position,
  });

  final int nodeId;
  final EffectKind effect;
  final bool enabled;

  /// The node's settings, as in the document.
  final Map<String, dynamic> params;

  /// #1, #2… when the patch has more than one of this pedal.
  final int? number;

  /// Where it sits relative to the amps ("BEFORE AMP 1"), when that's not
  /// obvious (several amps, duplicates or splits).
  final String? position;

  String get item => 'node:$nodeId';
}

/// A NAM drive or amp, or a cab IR, in the board's rack column.
class BoardRackView {
  const BoardRackView({
    required this.nodeId,
    required this.kind,
    required this.enabled,
    required this.params,
    this.number,
  });

  final int nodeId;
  final RackKind kind;
  final bool enabled;
  final Map<String, dynamic> params;

  /// 1, 2… when the patch has more than one of this kind.
  final int? number;

  String? get path => params['path'] as String?;

  /// "AMP 2", "DRIVE", "CAB 1"…
  String get label => '${switch (kind) {
        RackKind.drive => 'DRIVE',
        RackKind.amp => 'AMP',
        RackKind.cab => 'CAB',
      }}${number == null ? '' : ' $number'}';

  String get item => 'node:$nodeId';
}

/// What the board shows for a graph document: pedals and rack units for
/// the nodes it can represent, and a count of the rest (mixers, splits,
/// creative effects) for the PATCH LAB tile.
class BoardView {
  const BoardView({
    required this.pedals,
    required this.rack,
    required this.extras,
    required this.splits,
  });

  final List<BoardPedalView> pedals;
  final List<BoardRackView> rack;

  /// Labels of nodes only Patch Lab can show.
  final List<String> extras;

  /// The signal splits into parallel paths somewhere.
  final bool splits;

  bool get isEmpty => pedals.isEmpty && rack.isEmpty && extras.isEmpty;

  /// Needs Patch Lab to see everything (the PATCH LAB tile shows).
  bool get custom => extras.isNotEmpty || splits;

  factory BoardView.fromDocument(Map<String, dynamic> document) {
    final graph = (document['graph'] as Map?)?.cast<String, dynamic>() ?? {};
    final nodes = [
      for (final n in (graph['nodes'] as List? ?? const []))
        (n as Map).cast<String, dynamic>()
    ];
    final processors =
        (document['processors'] as Map?)?.cast<String, dynamic>() ?? {};
    final calibration = (document['calibration'] as Map?) ?? const {};
    // The compiled pedalboard's calibration gain stages aren't pedals.
    final hidden = {calibration['input_gain'], calibration['handoff_gain']};

    // Signal order: inputs before the nodes they feed (keys too).
    int idOf(Map<String, dynamic> n) => (n['id'] as num).toInt();
    List<int> sources(Map<String, dynamic> n) => [
          for (final i in (n['inputs'] as List? ?? const []))
            (i as num).toInt(),
          if (n['key'] is num) (n['key'] as num).toInt(),
        ];
    final order = <Map<String, dynamic>>[];
    final placed = <int>{};
    while (order.length < nodes.length) {
      final next = nodes.firstWhere(
        (n) => !placed.contains(idOf(n)) && sources(n).every(placed.contains),
        orElse: () => const {},
      );
      if (next.isEmpty) break; // a cycle: Patch Lab reports it
      order.add(next);
      placed.add(idOf(next));
    }

    // Splits: a node feeding more than one other, or a mixer joining paths.
    final consumers = <int, int>{};
    for (final n in nodes) {
      for (final i in (n['inputs'] as List? ?? const [])) {
        final id = (i as num).toInt();
        consumers[id] = (consumers[id] ?? 0) + 1;
      }
    }
    final splits = consumers.values.any((c) => c > 1) ||
        nodes.any((n) => (n['processor'] as Map?)?['type'] == 'mixer');

    final pedals = <({
      int id,
      int index,
      EffectKind effect,
      Map<String, dynamic> params
    })>[];
    final rack =
        <({int id, int index, RackKind kind, Map<String, dynamic> params})>[];
    final extras = <String>[];
    for (final (index, n) in order.indexed) {
      final id = idOf(n);
      final kind = (n['processor'] as Map?)?['type'] as String?;
      if (kind == 'input' || kind == 'output' || hidden.contains(id)) continue;
      if (kind != 'external') {
        extras
            .add(kind == 'delay' ? 'DELAY LINE' : (kind ?? '?').toUpperCase());
        continue;
      }
      final params = (processors['$id'] as Map?)?.cast<String, dynamic>() ?? {};
      final type = params['type'] as String?;
      final effect = pedalNodeTypes[type];
      if (effect != null) {
        pedals.add((id: id, index: index, effect: effect, params: params));
      } else if (type == 'nam') {
        rack.add((
          id: id,
          index: index,
          kind: params['drive'] != null ? RackKind.drive : RackKind.amp,
          params: params
        ));
      } else if (type == 'cabinet') {
        rack.add((id: id, index: index, kind: RackKind.cab, params: params));
      } else {
        extras.add((type ?? '?').replaceAll('_', ' ').toUpperCase());
      }
    }

    // Numbers only where there's more than one.
    int? numberIn<T>(List<T> all, T item, bool Function(T) same) {
      final group = all.where(same).toList();
      return group.length > 1 ? group.indexOf(item) + 1 : null;
    }

    final amps = [
      for (final r in rack)
        if (r.kind == RackKind.amp) r.index
    ];
    final duplicates =
        pedals.any((p) => pedals.where((q) => q.effect == p.effect).length > 1);
    final showPositions =
        amps.isNotEmpty && (amps.length > 1 || duplicates || splits);
    String? positionOf(int index) {
      if (!showPositions) return null;
      final after = amps.where((a) => a < index).length;
      final name = amps.length > 1 ? (int n) => 'AMP $n' : (int _) => 'AMP';
      return after == 0 ? 'BEFORE ${name(1)}' : 'AFTER ${name(after)}';
    }

    return BoardView(
      pedals: [
        for (final p in pedals)
          BoardPedalView(
            nodeId: p.id,
            effect: p.effect,
            enabled: p.params['enabled'] != false,
            params: p.params,
            number: numberIn(pedals, p, (q) => q.effect == p.effect),
            position: positionOf(p.index),
          ),
      ],
      rack: [
        for (final r in rack)
          BoardRackView(
            nodeId: r.id,
            kind: r.kind,
            enabled: r.params['enabled'] != false,
            params: r.params,
            number: numberIn(rack, r, (q) => q.kind == r.kind),
          ),
      ],
      extras: extras,
      splits: splits,
    );
  }
}

/// Graph node type for each pedal the board can add.
String nodeTypeOf(EffectKind effect) =>
    pedalNodeTypes.entries.firstWhere((e) => e.value == effect).key;

/// The deck panel's snapshot control for each pedal node setting: the
/// mirror of the engine's pedalboard compiler (`pedalboard::document`).
const effectNodeControls = <EffectKind, Map<String, String>>{
  EffectKind.compressor: {
    'compressor_threshold_db': 'threshold_db',
    'compressor_ratio': 'ratio',
    'compressor_attack_ms': 'attack_ms',
    'compressor_release_ms': 'release_ms',
    'compressor_level_db': 'level_db',
    'compressor_mix': 'mix',
    'compressor_auto_makeup': 'auto_makeup',
  },
  EffectKind.octaver: {'octaver_clean': 'clean_mode', 'octaver_mix': 'mix'},
  EffectKind.demud: {
    'demud_threshold_db': 'threshold_db',
    'demud_frequency_hz': 'frequency_hz',
    'demud_range_db': 'range_db',
  },
  EffectKind.dehiss: {
    'dehiss_threshold_db': 'threshold_db',
    'dehiss_frequency_hz': 'frequency_hz',
    'dehiss_range_db': 'range_db',
  },
  EffectKind.gate: {
    'gate_threshold_db': 'threshold_db',
    'gate_hysteresis_db': 'hysteresis_db',
    'gate_hold_ms': 'hold_ms',
    'gate_release_ms': 'release_ms',
    'gate_range_db': 'range_db',
  },
  EffectKind.harmonizer: {
    'harmonizer_key': 'key',
    'harmonizer_scale': 'scale',
    'harmonizer_interval': 'steps',
    'harmonizer_mix': 'mix',
  },
  EffectKind.eq: {
    'eq_low_db': 'low_db',
    'eq_mid_db': 'mid_db',
    'eq_high_db': 'high_db',
  },
  EffectKind.chorus: {
    'chorus_rate_hz': 'rate_hz',
    'chorus_depth': 'depth',
    'chorus_mix': 'mix',
  },
  EffectKind.flanger: {
    'flanger_rate_hz': 'rate_hz',
    'flanger_depth': 'depth',
    'flanger_feedback': 'feedback',
    'flanger_mix': 'mix',
  },
  EffectKind.tremolo: {'tremolo_rate_hz': 'rate_hz', 'tremolo_depth': 'depth'},
  EffectKind.delay: {
    'delay_time_ms': 'time_ms',
    'delay_feedback': 'feedback',
    'delay_mix': 'mix',
    'delay_duck': 'duck',
  },
  EffectKind.reverb: {
    'reverb_decay_seconds': 'decay_seconds',
    'reverb_mix': 'mix',
    'reverb_duck': 'duck',
  },
};

/// What a node setting the document leaves out means (the engine's
/// defaults for omitted fields).
const _nodeParamDefaults = <String, Map<String, Object>>{
  'reverb': {'mix': 1.0, 'duck': 0.0},
  'echo': {'duck': 0.0},
  'compressor': {'auto_makeup': false},
};

const _boolNodeParams = {'auto_makeup', 'clean_mode'};
const _intNodeParams = {
  'harmony': {'key', 'scale', 'steps'}
};

/// The snapshot's `<effect>_enabled` control.
String effectEnabledControl(EffectKind effect) => '${effect.name}_enabled';

/// [base] with [effect]'s settings taken from a node's [params], so the
/// deck's panel for that effect shows (and edits) the node.
EngineSnapshot nodeSnapshot(
    EngineSnapshot base, EffectKind effect, Map params) {
  final json = Map<String, dynamic>.from(base.audioSettings);
  final defaults = _nodeParamDefaults[params['type']] ?? const {};
  for (final MapEntry(key: control, value: param)
      in (effectNodeControls[effect] ?? const {}).entries) {
    final value = params[param] ?? defaults[param];
    if (value != null) json[control] = value;
  }
  json[effectEnabledControl(effect)] = params['enabled'] != false;
  return EngineSnapshot.fromJson(json);
}

/// Edits the board makes to the rig document; they go live through
/// [RigSync] like any Patch Lab edit.
extension BoardPatchEdits on PatchDocument {
  Map? _nodeById(int id) =>
      nodes.cast<Map>().where((n) => n['id'] == id).firstOrNull;

  /// Switches a pedal or rack unit on or off.
  void toggleNode(int id) {
    final settings = processors['$id'];
    if (settings is! Map) return;
    settings['enabled'] = settings['enabled'] == false;
    changed();
  }

  /// Sets one setting; amp and drive knobs live inside the node's `amp` /
  /// `drive` object.
  void setNodeParam(int id, String key, double value) {
    final settings = processors['$id'];
    if (settings is! Map) return;
    final nested = settings['amp'] ?? settings['drive'];
    final target = nested is Map &&
            const {
              'bass_db',
              'mid_db',
              'treble_db',
              'volume_db',
              'drive_db',
              'mix',
              'level_db'
            }.contains(key) &&
            settings['type'] == 'nam'
        ? nested
        : settings;
    target[key] = value;
    changed();
  }

  /// Sets one of [effect]'s deck controls (`reverb_mix`…) on node [id].
  void setNodeControl(int id, EffectKind effect, String control, double value) {
    final param = effectNodeControls[effect]?[control];
    final settings = processors['$id'];
    if (param == null || settings is! Map) return;
    settings[param] = _boolNodeParams.contains(param)
        ? value >= .5
        : _intNodeParams[settings['type']]?.contains(param) == true
            ? value.round()
            : value;
    changed();
  }

  /// Switches node [id] on or off.
  void setNodeEnabled(int id, bool on) {
    final settings = processors['$id'];
    if (settings is! Map) return;
    settings['enabled'] = on;
    changed();
  }

  /// True when removing [id] would change the signal flow beyond a plain
  /// chain: it joins several inputs, or its input feeds more than one node.
  bool onSplit(int id) {
    final node = _nodeById(id);
    if (node == null) return false;
    final inputs = node['inputs'] as List;
    if (inputs.length > 1) return true;
    if (inputs.isEmpty) return false;
    final feeds = nodes
        .cast<Map>()
        .where((n) => (n['inputs'] as List).contains(inputs.first))
        .length;
    return feeds > 1;
  }

  /// Deletes a chain node and joins its consumers to its input. Returns
  /// false (changing nothing) when the node is on a split.
  bool removeChainNode(int id) {
    final node = _nodeById(id);
    if (node == null || onSplit(id)) return false;
    final inputs = [...(node['inputs'] as List)];
    nodes.remove(node);
    processors.remove('$id');
    for (final other in nodes.cast<Map>()) {
      final list = other['inputs'] as List;
      final at = list.indexOf(id);
      if (at >= 0) {
        list.removeAt(at);
        for (final input in inputs.reversed) {
          if (!list.contains(input)) list.insert(at, input);
        }
      }
      if (other['key'] == id) other.remove('key');
    }
    changed();
    return true;
  }

  /// Adds [effect] to the main chain: utilities just before the first NAM
  /// amp, anything else just before Output. Returns the new node's id.
  int insertChainNode(EffectKind effect) {
    final type = nodeTypeOf(effect);
    final id = nodes.fold<int>(0, (v, n) => math.max(v, n['id'] as int)) + 1;
    final output =
        nodes.cast<Map>().where((n) => n['processor']['type'] == 'output');
    final input =
        nodes.cast<Map>().where((n) => n['processor']['type'] == 'input');
    // The main chain, walked back from Output along first inputs.
    final chain = <int>[];
    var at = output.firstOrNull;
    while (at != null && chain.length <= nodes.length) {
      chain.add(at['id'] as int);
      final inputs = at['inputs'] as List;
      at = inputs.isEmpty ? null : _nodeById(inputs.first as int);
    }
    Map? target = output.firstOrNull;
    if (_isUtility(effect)) {
      for (final nodeId in chain.reversed) {
        final settings = processors['$nodeId'];
        if (settings is Map &&
            settings['type'] == 'nam' &&
            settings['drive'] == null) {
          target = _nodeById(nodeId);
          break;
        }
      }
    }
    final sources =
        target == null ? <int>[] : [...(target['inputs'] as List).cast<int>()];
    if (sources.isEmpty && input.isNotEmpty) sources.add(input.first['id']);
    nodes.add({
      'id': id,
      'inputs': sources,
      'processor': {'type': 'external'},
    });
    processors['$id'] = nativeNodeDefaults(type);
    target?['inputs'] = <int>[id];
    changed();
    return id;
  }
}

/// A pedal setting the deck can edit: key, label, range, format.
typedef NodeParam = (String key, String label, double min, double max);

/// Settings the board's deck offers per node type, with the ranges Patch
/// Lab's node card uses.
const nodeParams = <String, List<NodeParam>>{
  'reverb': [
    ('decay_seconds', 'Decay · seconds', .3, 12),
    ('mix', 'Mix · wet', 0, 1),
    ('duck', 'Duck · under playing', 0, 1),
  ],
  'compressor': [
    ('threshold_db', 'Threshold · dB', -48, 0),
    ('ratio', 'Ratio · :1', 1, 20),
    ('attack_ms', 'Attack · ms', .5, 50),
    ('release_ms', 'Release · ms', 30, 500),
    ('level_db', 'Level · dB', -12, 24),
    ('mix', 'Mix · wet', 0, 1),
  ],
  'eq': [
    ('low_db', 'Low · dB', -12, 12),
    ('mid_db', 'Mid · dB', -12, 12),
    ('high_db', 'High · dB', -12, 12),
  ],
  'gate': [
    ('threshold_db', 'Threshold · dB', -120, -10),
    ('hysteresis_db', 'Hysteresis · dB', 0, 30),
    ('hold_ms', 'Hold · ms', 0, 500),
    ('release_ms', 'Release · ms', 5, 1000),
    ('range_db', 'Range · dB', 0, 90),
  ],
  'dehiss': [
    ('threshold_db', 'Threshold · dB', -100, -30),
    ('frequency_hz', 'Frequency · Hz', 1500, 8000),
    ('range_db', 'Range · dB', 0, 40),
  ],
  'demud': [
    ('threshold_db', 'Threshold · dB', -12, 6),
    ('frequency_hz', 'Frequency · Hz', 120, 500),
    ('range_db', 'Range · dB', 0, 12),
  ],
  'harmony': [('mix', 'Mix · wet', 0, 1)],
  'echo': [
    ('time_ms', 'Time · ms', 20, 1800),
    ('feedback', 'Feedback', 0, .92),
    ('mix', 'Mix · wet', 0, 1),
    ('duck', 'Duck · under playing', 0, 1),
  ],
  'chorus': [
    ('rate_hz', 'Rate · Hz', .05, 8),
    ('depth', 'Depth', 0, 1),
    ('mix', 'Mix · wet', 0, 1),
  ],
  'flanger': [
    ('rate_hz', 'Rate · Hz', .05, 5),
    ('depth', 'Depth', 0, 1),
    ('feedback', 'Feedback', -.85, .85),
    ('mix', 'Mix · wet', 0, 1),
  ],
  'tremolo': [
    ('rate_hz', 'Rate · Hz', .1, 18),
    ('depth', 'Depth', 0, 1),
  ],
  'octaver': [('mix', 'Octave mix', 0, 1)],
  'cabinet': [('gain_db', 'Level · dB', -24, 12)],
};

const _ampParams = <NodeParam>[
  ('bass_db', 'Bass · dB', -12, 12),
  ('mid_db', 'Mid · dB', -12, 12),
  ('treble_db', 'Treble · dB', -12, 12),
  ('volume_db', 'Volume · dB', -24, 24),
];
const _driveParams = <NodeParam>[
  ('drive_db', 'Drive · dB', -24, 24),
  ('mix', 'Mix · wet', 0, 1),
  ('level_db', 'Level · dB', -24, 24),
];

/// The deck's controls for one graph node of a custom patch (NAM and cab units): an
/// ON switch and a slider per setting, editing the document (so changes go
/// live through RigSync).
class NodeParamsPanel extends StatefulWidget {
  const NodeParamsPanel({
    required this.document,
    required this.nodeId,
    required this.title,
    required this.onRemove,
    this.onClose,
    super.key,
  });

  final PatchDocument document;
  final int nodeId;
  final String title;
  final VoidCallback onRemove;
  final VoidCallback? onClose;

  @override
  State<NodeParamsPanel> createState() => _NodeParamsPanelState();
}

class _NodeParamsPanelState extends State<NodeParamsPanel> {
  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    final settings = doc.processors['${widget.nodeId}'];
    if (settings is! Map) return const SizedBox.shrink();
    final type = settings['type'] as String?;
    final Map holder;
    final List<NodeParam> params;
    if (type == 'nam') {
      final drive = settings['drive'] is Map;
      holder = (drive ? settings['drive'] : settings['amp'] ?? {}) as Map;
      params = drive ? _driveParams : _ampParams;
    } else {
      holder = settings;
      params = nodeParams[type] ?? const [];
    }
    final on = settings['enabled'] != false;
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Text(widget.title,
                style: TextStyle(
                    color: Aero.c.inkSoft,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.2)),
            const Spacer(),
            Switch(
              key: const ValueKey('node-enabled'),
              value: on,
              onChanged: (_) {
                doc.toggleNode(widget.nodeId);
                setState(() {});
              },
            ),
            TextButton.icon(
              key: const ValueKey('node-remove'),
              onPressed: widget.onRemove,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('REMOVE'),
            ),
            if (widget.onClose != null)
              IconButton(
                  tooltip: 'Close',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, size: 18)),
          ]),
          Expanded(
            child: ListView(children: [
              for (final (key, label, min, max) in params)
                if (holder[key] is num || type == 'nam')
                  Row(children: [
                    SizedBox(
                        width: 170,
                        child: Text(
                            '$label: ${((holder[key] as num?) ?? 0).toStringAsFixed(max <= 1 ? 2 : 1)}',
                            style: const TextStyle(fontSize: 12))),
                    Expanded(
                      child: Slider(
                        key: ValueKey('node-param-$key'),
                        value: ((holder[key] as num?)?.toDouble() ?? 0)
                            .clamp(min, max),
                        min: min,
                        max: max,
                        onChanged: (value) {
                          holder[key] = value;
                          doc.changed();
                          setState(() {});
                        },
                      ),
                    ),
                  ]),
              if (params.isEmpty)
                const Text('Turn on ADVANCED to edit this node.'),
            ]),
          ),
        ],
      ),
    );
  }
}

/// ADVANCED on the pedals screen: the board's simple pedals, or every node
/// of the same rig (the graph editor). Same place in both views.
class AdvancedToggle extends StatelessWidget {
  const AdvancedToggle(
      {super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  // No hover tooltip: clicking hides the view the toggle sits in, and a
  // tooltip fading out in a hidden (paused) view freezes on screen.
  Widget build(BuildContext context) => Semantics(
        toggled: value,
        label: value
            ? 'Advanced: every node of your rig. Tap for the simple pedals.'
            : 'Advanced: show every node of your rig',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const Key('advanced-toggle'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => onChanged(!value),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: value ? Aero.c.highlight : Aero.c.highlight.withAlpha(0x22),
                border: Border.all(color: Aero.c.highlight),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('ADVANCED',
                    style: TextStyle(
                        color: value ? Aero.c.surface : Aero.c.highlight,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2)),
                const SizedBox(width: 6),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 26,
                  height: 14,
                  alignment:
                      value ? Alignment.centerRight : Alignment.centerLeft,
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(7),
                    color: value ? Aero.c.surface : const Color(0x55000000),
                  ),
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: value ? Aero.c.highlight : Aero.c.inkSoft,
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
}
