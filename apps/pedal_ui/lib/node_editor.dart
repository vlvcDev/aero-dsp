part of 'main.dart';

/// Editable offline document. Layout is deliberately not part of the DSP schema.
class PatchDocument extends ChangeNotifier {
  void changed() => notifyListeners();

  /// True while [loadRig] notifies: listeners that send edits to the engine
  /// skip these, since they came from it.
  bool loading = false;

  /// Nodes the last [loadRig] renamed (old id -> new id): the engine keeps
  /// the pedalboard's own ids, so a node added here can come back under
  /// another one. Selections follow it.
  Map<int, int> renamed = const {};

  /// What kind of node it is, for matching a node across a rename.
  static String _kind(Map node, Map processors) {
    final graph = node['processor']['type'] as String;
    if (graph != 'external') return graph;
    final p = (processors['${node['id']}'] as Map?) ?? const {};
    final role = p['amp'] != null
        ? ':amp'
        : p['drive'] != null
            ? ':drive'
            : '';
    return '${p['type']}$role';
  }

  /// Shows what the engine plays, without counting as an edit. Canvas
  /// positions stay for nodes that still exist (or come back renamed);
  /// new ones are laid out. Returns false (and notifies nothing) when
  /// nothing changed.
  bool loadRig(Map<String, dynamic> document, String directory) {
    if (directory == assetDirectory &&
        jsonEncode(document) == jsonEncode(data)) {
      return false;
    }
    final before = [for (final n in nodes) n as Map];
    final beforeProcessors = processors;
    data = document;
    assetDirectory = directory;
    final ids = {for (final n in nodes) n['id'] as int};
    // Renamed nodes: gone ids and new ids of the same kind, in signal-list
    // order, pair up and keep their place on the canvas.
    final gone = [
      for (final n in before)
        if (!ids.contains(n['id'])) n
    ];
    final oldIds = {for (final n in before) n['id'] as int};
    final renames = <int, int>{};
    for (final n in nodes) {
      final id = n['id'] as int;
      if (oldIds.contains(id)) continue;
      final kind = _kind(n as Map, processors);
      final match = gone.indexWhere((g) =>
          !renames.containsKey(g['id']) && _kind(g, beforeProcessors) == kind);
      if (match < 0) continue;
      final from = gone[match]['id'] as int;
      renames[from] = id;
      if (positions[from] case final at?) positions[id] = at;
    }
    renamed = renames;
    positions.removeWhere((id, _) => !ids.contains(id));
    if (ids.any((id) => !positions.containsKey(id))) {
      final arranged = arrangePatchNodes(nodes);
      // Only Input/Output placed so far (the empty starting document): lay
      // the rig out in signal order; otherwise new nodes go in among the
      // ones already placed.
      final placedOnlyEnds = positions.keys.every((id) {
        final type =
            nodes.firstWhere((n) => n['id'] == id)['processor']['type'];
        return type == 'input' || type == 'output';
      });
      if (placedOnlyEnds) positions.clear();
      for (final id in ids) {
        if (arranged[id] case final at?) positions.putIfAbsent(id, () => at);
      }
    }
    loading = true;
    try {
      notifyListeners();
    } finally {
      loading = false;
    }
    return true;
  }

  String assetDirectory = Directory.current.absolute.path;
  String previewPath = '';
  final positions = <int, Offset>{};
  Map<String, dynamic> data = {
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
          'id': 2,
          'inputs': [1],
          'processor': {'type': 'output'}
        },
      ],
    },
    'processors': <String, dynamic>{},
  };
  List<dynamic> get nodes => data['graph']['nodes'] as List<dynamic>;
  Map<String, dynamic> get processors =>
      data['processors'] as Map<String, dynamic>;
  String encode() => const JsonEncoder.withIndent('  ').convert(data);

  /// Everything needed to pick the draft up again after a restart.
  Map<String, dynamic> toDraft() => {
        'document': data,
        'asset_directory': assetDirectory,
        'preview_path': previewPath,
        'positions': {
          for (final entry in positions.entries)
            '${entry.key}': [entry.value.dx, entry.value.dy]
        },
      };

  /// Restores [toDraft]; an invalid draft is ignored and false returned.
  bool loadDraft(Map<String, dynamic> draft) {
    try {
      final document = draft['document'] as Map<String, dynamic>;
      final candidate = PatchDocument()..data = document;
      if (candidate.validate() != null) return false;
      data = document;
      assetDirectory = draft['asset_directory'] as String? ?? assetDirectory;
      previewPath = draft['preview_path'] as String? ?? previewPath;
      positions.clear();
      for (final entry
          in (draft['positions'] as Map<String, dynamic>? ?? {}).entries) {
        final xy = entry.value as List;
        positions[int.parse(entry.key)] =
            Offset((xy[0] as num).toDouble(), (xy[1] as num).toDouble());
      }
      changed();
      return true;
    } catch (_) {
      return false;
    }
  }

  void importJson(String text) {
    final candidate = PatchDocument()
      ..data = jsonDecode(text) as Map<String, dynamic>;
    final error = candidate.validate();
    if (error != null) throw FormatException(error);
    data = candidate.data;
    positions.clear();
  }

  /// Check a single new cable even while the rest of a draft is incomplete.
  String? connectionError(int source, int destination) {
    final byId = {for (final n in nodes) n['id'] as int: n as Map};
    if (!byId.containsKey(source) || !byId.containsKey(destination)) {
      return 'That node no longer exists.';
    }
    if (byId[source]!['processor']['type'] == 'output' ||
        byId[destination]!['processor']['type'] == 'input') {
      return 'Connect an output socket to an input socket.';
    }
    final inputs = byId[destination]!['inputs'] as List;
    if (inputs.contains(source)) return 'These nodes are already connected.';
    if (byId[destination]!['processor']['type'] == 'mixer' &&
        inputs.length >= 8) {
      return 'A mixer supports at most eight inputs.';
    }
    final seen = <int>{};
    bool reaches(int id) {
      if (id == destination) return true;
      if (!seen.add(id)) return false;
      return (byId[id]?['inputs'] as List? ?? []).any((v) => reaches(v as int));
    }

    return reaches(source) ? 'Feedback connections are not supported.' : null;
  }

  static bool _inRange(Object? v, num lo, num hi) =>
      v is num && v.isFinite && v >= lo && v <= hi;

  static String? _checkCabinet(Map native) {
    for (final e in {
      'gain_db': [-24, 12],
    }.entries) {
      if (native.containsKey(e.key) &&
          !_inRange(native[e.key], e.value[0], e.value[1])) {
        return 'Cabinet ${e.key} is outside its supported range.';
      }
    }
    final low = native['low_cut_hz'], high = native['high_cut_hz'];
    if (native.containsKey('low_cut_hz') &&
        !(low == 0 || _inRange(low, 20, 500))) {
      return 'Cabinet low cut must be off or 20–500 Hz.';
    }
    if (native.containsKey('high_cut_hz') &&
        !(high == 0 || _inRange(high, 1000, 20000))) {
      return 'Cabinet high cut must be off or 1000–20000 Hz.';
    }
    return null;
  }

  static String? _checkNam(Map native) {
    if (native.containsKey('amp') && native.containsKey('drive')) {
      return 'A NAM node cannot be both an amp and a drive.';
    }
    if (native.containsKey('normalize') && native['normalize'] is! bool) {
      return 'NAM normalize must be on or off.';
    }
    if (native.containsKey('eq') && native['eq'] is! Map) {
      return 'NAM EQ must be an object.';
    }
    final amp = native['amp'];
    if (native.containsKey('amp')) {
      if (amp is! Map ||
          amp.keys.any((k) => ![
                'bass_db',
                'mid_db',
                'treble_db',
                'volume_db',
                'tight_hz'
              ].contains(k))) {
        return 'Invalid NAM amp settings.';
      }
      for (final k in ['bass_db', 'mid_db', 'treble_db']) {
        if (!_inRange(amp[k], -12, 12)) return 'NAM amp $k is out of range.';
      }
      if (!_inRange(amp['volume_db'], -24, 24)) {
        return 'NAM amp volume_db is out of range.';
      }
      final tight = amp['tight_hz'];
      if (!(tight == 0 || _inRange(tight, 20, 300))) {
        return 'NAM tight must be off or 20–300 Hz.';
      }
    }
    final drive = native['drive'];
    if (native.containsKey('drive')) {
      if (drive is! Map ||
          drive.keys.any(
              (k) => !['drive_db', 'mix', 'level_db', 'align'].contains(k))) {
        return 'Invalid NAM drive settings.';
      }
      if (!_inRange(drive['drive_db'], -24, 24) ||
          !_inRange(drive['mix'], 0, 1) ||
          !_inRange(drive['level_db'], -24, 24)) {
        return 'NAM drive settings are out of range.';
      }
      if (drive.containsKey('align') && drive['align'] is! bool) {
        return 'NAM drive align must be on or off.';
      }
    }
    return null;
  }

  /// Native processors that can be switched off (`enabled`) in place.
  static const _switchable = {
    'nam',
    'cabinet',
    'reverb',
    'compressor',
    'eq',
    'gate',
    'dehiss',
    'demud',
    'harmony',
    'echo',
    'chorus',
    'flanger',
    'tremolo',
    'octaver'
  };

  String? validate({int depth = 0, List<int>? budget, int? expectedRate}) {
    budget ??= [0, 0];
    try {
      if (depth > 4) {
        return 'Custom nodes support at most four levels of nesting.';
      }
      void keys(Map value, Set<String> allowed) {
        if (value.keys.any((key) => !allowed.contains(key))) {
          throw const FormatException('Unsupported document fields.');
        }
      }

      keys(data,
          {'version', 'sample_rate', 'graph', 'processors', 'calibration'});
      keys(data['graph'] as Map, {'version', 'nodes'});
      final rate = data['sample_rate'];
      if (data['version'] != 1 ||
          data['graph']['version'] != 1 ||
          rate is! int ||
          rate < 8000 ||
          rate > 192000) {
        return 'Use version 1 and a sample rate between 8000 and 192000 Hz.';
      }
      if (expectedRate != null && rate != expectedRate) {
        return 'Custom nodes must use the same sample rate.';
      }
      budget[0] += nodes.length;
      if (budget[0] > 64) return 'A patch supports up to 64 nodes in total.';
      final byId = <int, Map>{};
      var delays = 0;
      for (final raw in nodes) {
        final node = raw as Map;
        keys(node, {'id', 'inputs', 'processor', 'key'});
        final id = node['id'] as int;
        if (id < 0 || id > 0xffffffff || byId.containsKey(id)) {
          return 'Node IDs must be unique unsigned integers.';
        }
        byId[id] = node;
        final inputs = List<int>.from(node['inputs'] as List);
        if (inputs.toSet().length != inputs.length) {
          return 'Remove duplicate connections on node $id.';
        }
        final p = node['processor'] as Map;
        final type = p['type'];
        if (!['input', 'output', 'gain', 'mixer', 'delay', 'external']
            .contains(type)) {
          return 'Unsupported processor on node $id.';
        }
        keys(p,
            {'type', if (type == 'gain') 'db', if (type == 'delay') 'samples'});
        final required = type == 'input' ? 0 : 1;
        if (type == 'mixer'
            ? inputs.length < 2 || inputs.length > 8
            : inputs.length != required) {
          return 'Node $id needs ${type == 'mixer' ? '2–8 inputs' : '$required input(s)'}.';
        }
        if (type == 'gain') {
          final db = p['db'] as num;
          if (!db.isFinite || db < -80 || db > 24) {
            return 'Gain must be −80 to +24 dB.';
          }
        }
        if (type == 'delay') {
          final samples = p['samples'] as int;
          if (samples < 0) return 'Delay cannot be negative.';
          delays += samples;
        }
        if (type == 'external') {
          final native = processors['$id'] as Map?;
          if (native == null) {
            return 'Node $id needs native processor settings.';
          }
          final kind = native['type'];
          if (![
            'nam',
            'cabinet',
            'reverb',
            'custom',
            'fuzz',
            'overdrive',
            'edge_amp',
            'chorus',
            'flanger',
            'tremolo',
            'octaver',
            'transpose',
            'envelope_filter',
            'ring_mod',
            'slicer',
            'bitcrusher',
            'compressor',
            'eq',
            'gate',
            'echo',
            'dehiss',
            'demud',
            'harmony'
          ].contains(kind)) {
            return 'Unsupported native processor.';
          }
          keys(native, {
            'type',
            if (kind == 'nam' || kind == 'cabinet') 'path',
            if (kind == 'custom') ...[
              'name',
              'library_id',
              'revision',
              'asset_directory',
              'macros',
              'document'
            ],
            if (_switchable.contains(kind)) 'enabled',
            if (kind == 'nam') ...[
              'input',
              'amp',
              'drive',
              'eq',
              'normalize',
              'oversampling',
              'lite'
            ],
            if (kind == 'gate') 'extra_hold_frames',
            if (kind == 'cabinet') ...[
              'duration_seconds',
              'gain_db',
              'low_cut_hz',
              'high_cut_hz'
            ],
            if (kind == 'dehiss' || kind == 'demud') ...[
              'threshold_db',
              'frequency_hz',
              'range_db'
            ],
            if (kind == 'harmony') ...['key', 'scale', 'steps', 'mix'],
            if (kind == 'reverb') ...['decay_seconds', 'mix', 'duck'],
            if (kind == 'compressor') ...[
              'threshold_db',
              'ratio',
              'attack_ms',
              'release_ms',
              'level_db',
              'mix',
              'auto_makeup'
            ],
            if (kind == 'eq') ...['low_db', 'mid_db', 'high_db'],
            if (kind == 'gate') ...[
              'threshold_db',
              'hysteresis_db',
              'hold_ms',
              'release_ms',
              'range_db'
            ],
            if (kind == 'echo') ...['time_ms', 'feedback', 'mix', 'duck'],
            if (kind == 'fuzz' || kind == 'overdrive') ...[
              'drive_db',
              if (kind == 'fuzz') 'bias',
              'tone',
              'mix',
              'output_db'
            ],
            if (kind == 'edge_amp') ...[
              'drive_db',
              'tone',
              'touch',
              'master_db'
            ],
            if (kind == 'chorus' || kind == 'flanger' || kind == 'tremolo') ...[
              'rate_hz',
              'depth'
            ],
            if (kind == 'chorus' || kind == 'flanger' || kind == 'octaver')
              'mix',
            if (kind == 'flanger') 'feedback',
            if (kind == 'octaver') 'clean_mode',
            if (kind == 'transpose') ...['semitones', 'quality'],
            if (kind == 'envelope_filter') ...[
              'sensitivity',
              'base_hz',
              'resonance',
              'decay_ms',
              'mix'
            ],
            if (kind == 'ring_mod') ...['frequency_hz', 'mix'],
            if (kind == 'slicer') ...['bpm', 'division', 'pattern', 'depth'],
            if (kind == 'bitcrusher') ...['bits', 'rate_hz', 'mix'],
          });
          if (native.containsKey('enabled') && native['enabled'] is! bool) {
            return 'Node $id must be switched on or off.';
          }
          if (kind == 'nam' &&
              ((native.containsKey('oversampling') &&
                      ![1, 2, 4, 8].contains(native['oversampling'])) ||
                  (native.containsKey('lite') && native['lite'] is! bool))) {
            return 'Invalid NAM quality settings.';
          }
          if (kind == 'gate' &&
              native.containsKey('extra_hold_frames') &&
              (native['extra_hold_frames'] is! int ||
                  (native['extra_hold_frames'] as int) < 0)) {
            return 'Invalid gate hold.';
          }
          if (kind == 'fuzz') {
            for (final entry in {
              'drive_db': [0.0, 36.0],
              'bias': [-1.0, 1.0],
              'tone': [0.0, 1.0],
              'mix': [0.0, 1.0],
              'output_db': [-36.0, 6.0],
            }.entries) {
              final value = native[entry.key];
              if (value is! num ||
                  !value.isFinite ||
                  value < entry.value[0] ||
                  value > entry.value[1]) {
                return 'Fuzz ${entry.key} is outside its supported range.';
              }
            }
          }
          final effectRanges = <String, Map<String, List<double>>>{
            'compressor': {
              'threshold_db': [-48, 0],
              'ratio': [1, 20],
              'attack_ms': [.5, 50],
              'release_ms': [30, 500],
              'level_db': [-12, 24],
              'mix': [0, 1]
            },
            'eq': {
              'low_db': [-12, 12],
              'mid_db': [-12, 12],
              'high_db': [-12, 12]
            },
            'gate': {
              'threshold_db': [-120, -10],
              'hysteresis_db': [0, 30],
              'hold_ms': [0, 500],
              'release_ms': [5, 1000],
              'range_db': [0, 90]
            },
            'dehiss': {
              'threshold_db': [-100, -30],
              'frequency_hz': [1500, 8000],
              'range_db': [0, 40]
            },
            'demud': {
              'threshold_db': [-12, 6],
              'frequency_hz': [120, 500],
              'range_db': [0, 12]
            },
            'harmony': {
              'key': [0, 11],
              'scale': [0, 5],
              'steps': [-7, 7],
              'mix': [0, 1]
            },
            'echo': {
              'time_ms': [20, 1800],
              'feedback': [0, .92],
              'mix': [0, 1],
              'duck': [0, 1]
            },
            'transpose': {
              'semitones': [-12, 12]
            },
            'envelope_filter': {
              'sensitivity': [0, 1],
              'base_hz': [80, 2000],
              'resonance': [.5, 8],
              'decay_ms': [20, 1000],
              'mix': [0, 1]
            },
            'ring_mod': {
              'frequency_hz': [1, 4000],
              'mix': [0, 1]
            },
            'slicer': {
              'bpm': [30, 300],
              'depth': [0, 1]
            },
            'bitcrusher': {
              'bits': [4, 16],
              'rate_hz': [1000, 48000],
              'mix': [0, 1]
            },
            'edge_amp': {
              'drive_db': [0, 30],
              'tone': [0, 1],
              'touch': [0, 1],
              'master_db': [-36, 6]
            },
            'chorus': {
              'rate_hz': [.05, 8],
              'depth': [0, 1],
              'mix': [0, 1]
            },
            'flanger': {
              'rate_hz': [.05, 5],
              'depth': [0, 1],
              'feedback': [-.85, .85],
              'mix': [0, 1]
            },
            'tremolo': {
              'rate_hz': [.1, 18],
              'depth': [0, 1]
            },
            'octaver': {
              'mix': [0, 1]
            },
            'overdrive': {
              'drive_db': [0, 24],
              'tone': [0, 1],
              'mix': [0, 1],
              'output_db': [-24, 6]
            },
          };
          for (final entry in (effectRanges[kind] ?? {}).entries) {
            final value = native[entry.key];
            if (value is! num ||
                !value.isFinite ||
                value < entry.value[0] ||
                value > entry.value[1]) {
              return '$kind ${entry.key} is outside its supported range.';
            }
          }
          if (kind == 'transpose' &&
              (native['semitones'] is! int ||
                  !['fast', 'smooth'].contains(native['quality']))) {
            return 'Choose whole semitones and a transpose quality.';
          }
          if (kind == 'bitcrusher' && native['bits'] is! int) {
            return 'Bit depth must be a whole number.';
          }
          if (kind == 'slicer' &&
              (native['division'] is! int ||
                  ![1, 2, 4].contains(native['division']) ||
                  !['pulse', 'offbeat', 'gallop']
                      .contains(native['pattern']))) {
            return 'Choose a valid slicer division and pattern.';
          }
          if (kind == 'reverb') {
            for (final key in ['mix', 'duck']) {
              if (!native.containsKey(key)) continue;
              final value = native[key];
              if (value is! num || !value.isFinite || value < 0 || value > 1) {
                return 'reverb $key is outside its supported range.';
              }
            }
          }
          if (kind == 'harmony' &&
              (native['key'] is! int ||
                  native['scale'] is! int ||
                  native['steps'] is! int)) {
            return 'Harmony key, scale and steps must be whole numbers.';
          }
          if (kind == 'cabinet') {
            final cabError = _checkCabinet(native);
            if (cabError != null) return cabError;
          }
          if (kind == 'nam') {
            final namError = _checkNam(native);
            if (namError != null) return namError;
          }
          if (kind == 'compressor' && native['auto_makeup'] is! bool) {
            return 'Select a compressor makeup mode.';
          }
          if (kind == 'octaver' && native['clean_mode'] is! bool) {
            return 'Select an octaver mode.';
          }
          if (kind == 'custom') {
            if (native['name'] is! String ||
                (native['name'] as String).trim().isEmpty ||
                native['library_id'] is! String ||
                !RegExp(r'^[a-zA-Z0-9_-]{1,80}$')
                    .hasMatch(native['library_id'] as String) ||
                native['revision'] is! int ||
                native['revision'] < 1 ||
                native['asset_directory'] is! String ||
                !(native['asset_directory'] as String).startsWith('/')) {
              return 'Invalid custom node metadata.';
            }
            final child = PatchDocument()
              ..data = Map<String, dynamic>.from(native['document'] as Map);
            final error = child.validate(
                depth: depth + 1, budget: budget, expectedRate: rate);
            if (error != null) return error;
            readNodeMacros(native, child);
          }
          if (kind == 'reverb' || kind == 'cabinet') {
            final v =
                native[kind == 'reverb' ? 'decay_seconds' : 'duration_seconds']
                    as num;
            if (!v.isFinite ||
                v < (kind == 'reverb' ? .3 : .02) ||
                v > (kind == 'reverb' ? 12 : 1)) {
              return 'Native processor duration is outside its supported range.';
            }
          }
          if (kind == 'nam' || kind == 'cabinet') {
            final path = native['path'] as String;
            if (path.trim().isEmpty ||
                path.startsWith('/') ||
                path.split('/').contains('..')) {
              return 'Use an asset path relative to the saved rig folder.';
            }
          }
          if (kind == 'nam' &&
              !['left', 'right', 'average'].contains(native['input'])) {
            return 'Select a NAM input channel.';
          }
        }
      }
      for (final raw in nodes) {
        final node = raw as Map;
        if (!node.containsKey('key')) continue;
        final key = node['key'];
        if (key is! int ||
            node['processor']['type'] != 'external' ||
            key == node['id'] ||
            !byId.containsKey(key) ||
            byId[key]!['processor']['type'] == 'output') {
          return 'Node ${node['id']} listens to a node that cannot be used as a key.';
        }
      }
      final calibration = data['calibration'];
      if (calibration != null) {
        if (calibration is! Map) return 'Invalid calibration settings.';
        keys(calibration, {
          'enabled',
          'reference_dbu',
          'trim_db',
          'input_gain',
          'handoff_gain',
          'drive',
          'amp'
        });
        for (final key in ['input_gain', 'handoff_gain']) {
          if (byId[calibration[key]]?['processor']['type'] != 'gain') {
            return 'Calibration needs its gain nodes.';
          }
        }
      }
      budget[1] += delays;
      if (budget[1] > 192000) {
        return 'Combined delays exceed the 192000-frame budget.';
      }
      for (final key in processors.keys) {
        final id = int.tryParse(key);
        if (id == null ||
            '$id' != key ||
            byId[id]?['processor']['type'] != 'external') {
          return 'Native settings must belong to an external node.';
        }
      }
      for (final type in ['input', 'output']) {
        if (byId.values.where((n) => n['processor']['type'] == type).length !=
            1) {
          return 'A patch needs exactly one $type node.';
        }
      }
      final visiting = <int>{}, visited = <int>{};
      String? walk(int id) {
        if (visiting.contains(id)) {
          return 'Feedback connections are not supported.';
        }
        if (visited.contains(id)) return null;
        visiting.add(id);
        for (final source in byId[id]!['inputs'] as List) {
          if (!byId.containsKey(source)) {
            return 'A connection points to a missing node.';
          }
          if (byId[source]!['processor']['type'] == 'output') {
            return 'Output cannot feed another node.';
          }
          final error = walk(source as int);
          if (error != null) return error;
        }
        visiting.remove(id);
        visited.add(id);
        return null;
      }

      final output = byId.entries
          .where((e) => e.value['processor']['type'] == 'output')
          .firstOrNull
          ?.key;
      if (output == null) return 'The rig needs an OUTPUT node.';
      final error = walk(output);
      if (error != null) return error;
      if (visited.length != nodes.length) {
        return 'Connect every node to the output, or remove unused nodes.';
      }
      return null;
    } catch (_) {
      return 'Invalid or incomplete rig document.';
    }
  }
}

class PatchEditor extends StatefulWidget {
  const PatchEditor(
      {super.key,
      required this.document,
      this.client,
      this.library,
      this.sync,
      this.legacyDraft,
      this.onSimple});
  final PatchDocument document;

  /// Shows the ADVANCED toggle (on here); back to the simple pedalboard.
  final VoidCallback? onSimple;

  /// Shared with the board, which edits the same rig; this editor leaves it
  /// running when it closes. Made here when [client] is given without one.
  final RigSync? sync;
  final ControlClient? client;
  final CustomNodeLibrary? library;

  /// The draft Patch Lab autosaved before it edited the rig itself.
  final LegacyPatchDraft? legacyDraft;
  @override
  State<PatchEditor> createState() => _PatchEditorState();
}

class _PatchEditorState extends State<PatchEditor> {
  late final CustomNodeLibrary library =
      widget.library ?? CustomNodeLibrary.defaultLibrary();
  final _toolbarScroll = ScrollController();
  late final RigSync? _sync = widget.sync ??
      (widget.client == null ? null : RigSync(widget.document, widget.client!));
  late LegacyPatchDraft? _legacy = widget.legacyDraft;
  bool _openingLegacy = false;

  @override
  void didUpdateWidget(PatchEditor old) {
    super.didUpdateWidget(old);
    if (widget.legacyDraft != old.legacyDraft) _legacy = widget.legacyDraft;
  }

  @override
  void dispose() {
    if (widget.sync == null) _sync?.dispose();
    _toolbarScroll.dispose();
    super.dispose();
  }

  /// BACK TO PEDALBOARD: the custom patch goes; the board plays again.
  Future<void> _backToBoard() async {
    final sync = _sync;
    if (sync == null) return;
    final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Discard the custom patch?'),
              content: const Text(
                  "This rig can't be shown as simple pedals. Discarding it plays your last simple pedalboard again; save it as a preset first to keep it."),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel')),
                FilledButton(
                    key: const Key('confirm-back-to-board'),
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Discard custom patch')),
              ],
            ));
    if (ok != true || !mounted) return;
    try {
      await sync.backToBoard();
      if (mounted) setState(() => _selected = null);
    } catch (e) {
      if (mounted) message('$e');
    }
  }

  /// OPEN IT on the old-draft banner: plays the draft, then retires it.
  Future<void> _openLegacy() async {
    final legacy = _legacy, sync = _sync;
    if (legacy == null || sync == null) return;
    setState(() => _openingLegacy = true);
    try {
      doc.positions
        ..clear()
        ..addAll(legacy.positions);
      await sync.play(legacy.document, legacy.directory);
      await legacy.retire();
      if (!mounted) return;
      setState(() {
        _legacy = null;
        _selected = null;
      });
      message('Your old draft is playing. Save it as a preset to keep it.');
    } catch (e) {
      if (mounted) message('Could not open the old draft: $e');
    } finally {
      if (mounted) setState(() => _openingLegacy = false);
    }
  }

  Future<void> _dismissLegacy() async {
    final legacy = _legacy;
    if (legacy == null) return;
    setState(() => _legacy = null);
    await legacy.retire();
  }

  Widget _legacyBanner(LegacyPatchDraft legacy) => MaterialBanner(
        key: const Key('legacy-draft-banner'),
        backgroundColor: Aero.c.surfaceHigh,
        content: Text(
            'Your advanced-mode draft from before is saved. Open it to play it, then save it as a preset to keep it.',
            style: TextStyle(color: Aero.c.ink)),
        actions: [
          TextButton(
              onPressed: _openingLegacy ? null : _openLegacy,
              child: const Text('OPEN IT')),
          TextButton(
              onPressed: _openingLegacy ? null : _dismissLegacy,
              child: const Text('DISMISS')),
        ],
      );

  /// CUSTOM PATCH / PEDALBOARD, the live status, and BACK TO PEDALBOARD.
  Widget _rigStatus(RigSync sync) => ListenableBuilder(
      listenable: sync,
      builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Chip(
                    key: const Key('rig-kind-chip'),
                    visualDensity: VisualDensity.compact,
                    label:
                        Text(sync.custom ? 'CUSTOM PATCH' : 'SIMPLE PEDALS'))),
            if (sync.custom)
              TextButton.icon(
                  key: const Key('back-to-board'),
                  onPressed: _backToBoard,
                  icon: const Icon(Icons.dashboard_outlined),
                  label: const Text('DISCARD CUSTOM PATCH')),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(sync.status,
                    key: const Key('rig-status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: sync.error == null && sync.online != false
                            ? Aero.c.highlight
                            : Aero.c.ink))),
            if (sync.held)
              TextButton(
                  key: const Key('rig-revert'),
                  onPressed: sync.revert,
                  child: const Text('REVERT')),
          ]));

  bool _canvasMode = true;
  int? _selected;
  final _undo = <String>[];
  final _redo = <String>[];
  PatchDocument get doc => widget.document;
  String snapshot() => jsonEncode({
        'document': doc.data,
        'asset_directory': doc.assetDirectory,
        'positions': {
          for (final entry in doc.positions.entries)
            '${entry.key}': [entry.value.dx, entry.value.dy]
        },
      });
  void connect(int source, int destination) {
    // Either end can be gone or renamed by a reload from the engine.
    bool there(int id) => doc.nodes.any((n) => n['id'] == id);
    if (!there(source) || !there(destination)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That node just changed. Connect it again.')));
      return;
    }
    final error = doc.connectionError(source, destination);
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    edit(() {
      final node = doc.nodes.firstWhere((n) => n['id'] == destination);
      final inputs = node['inputs'] as List;
      if (node['processor']['type'] != 'mixer') inputs.clear();
      inputs.add(source);
    });
  }

  /// Adds [node] already wired in: after the selected node, or just before
  /// OUTPUT when nothing (or OUTPUT itself) is selected. Whatever was fed by
  /// that point is fed by the new node instead, so it is heard straight away.
  void _spliceIn(int id, Map<String, Object> node) {
    final byId = {for (final n in doc.nodes) n['id'] as int: n as Map};
    final selected = _selected == null ? null : byId[_selected];
    final output = doc.nodes
        .cast<Map>()
        .where((n) => n['processor']['type'] == 'output')
        .firstOrNull;
    int? anchor;
    if (selected != null && selected['processor']['type'] != 'output') {
      anchor = selected['id'] as int;
    } else if (output != null && (output['inputs'] as List).isNotEmpty) {
      anchor = (output['inputs'] as List).first as int;
    }
    doc.nodes.add(node);
    if (anchor == null) return;
    for (final other in doc.nodes.cast<Map>()) {
      if (other['id'] == id) continue;
      final inputs = other['inputs'] as List;
      final at = inputs.indexOf(anchor);
      if (at >= 0) inputs[at] = id;
    }
    node['inputs'] = <int>[anchor];
  }

  void edit(VoidCallback action) {
    setState(() {
      _undo.add(snapshot());
      if (_undo.length > 50) _undo.removeAt(0);
      _redo.clear();
      action();
      doc.changed();
    });
  }

  void history(List<String> from, List<String> to) => setState(() {
        to.add(snapshot());
        final saved = jsonDecode(from.removeLast()) as Map<String, dynamic>;
        doc.data = saved['document'] as Map<String, dynamic>;
        doc.assetDirectory = saved['asset_directory'] as String;
        doc.positions.clear();
        doc.changed();
        for (final entry
            in (saved['positions'] as Map<String, dynamic>).entries) {
          doc.positions[int.parse(entry.key)] = Offset(
              (entry.value[0] as num).toDouble(),
              (entry.value[1] as num).toDouble());
        }
      });
  String label(Map n) {
    final processor = n['processor'] as Map;
    final native = processor['type'] == 'external'
        ? doc.processors['${n['id']}'] as Map
        : null;
    final kind = (native ?? processor)['type'] as String;
    final name = kind == 'custom'
        ? native!['name'] as String
        : switch (kind) {
            'ring_mod' => 'Ring modulator',
            'slicer' => 'Rhythmic slicer',
            'echo' => 'Delay',
            'demud' => 'De-mud',
            _ => kind.replaceAll('_', ' '),
          };
    return "${n['id']} · $name".toUpperCase();
  }

  String transposeHint(Map native) {
    final shift = native['semitones'] as int;
    final rate = doc.data['sample_rate'] as int;
    final base = native['quality'] == 'fast' ? 2048 : 4096;
    var window = 512;
    final target = rate * base ~/ 48000;
    while (window < target) {
      window *= 2;
    }
    final latency = shift == 0 ? 0.0 : window * 1000 / rate;
    const notes = [
      'E',
      'F',
      'F♯',
      'G',
      'G♯',
      'A',
      'B♭',
      'B',
      'C',
      'C♯',
      'D',
      'E♭'
    ];
    final tuning = notes[(shift % 12 + 12) % 12];
    return 'Shifts the whole tuning; with standard tuning, low E becomes $tuning. Place before drive or NAM. Zero is exact dry. Estimated latency: ${latency.toStringAsFixed(1)} ms at $rate Hz; live status is authoritative.';
  }

  void add(String type) => edit(() {
        final id =
            doc.nodes.fold<int>(0, (v, n) => math.max(v, n['id'] as int)) + 1;
        final external = [
          'nam',
          'cabinet',
          'reverb',
          'fuzz',
          'overdrive',
          'edge_amp',
          'chorus',
          'flanger',
          'tremolo',
          'octaver',
          'transpose',
          'envelope_filter',
          'ring_mod',
          'slicer',
          'bitcrusher',
          'compressor',
          'eq',
          'gate',
          'echo',
          'dehiss',
          'demud',
          'harmony'
        ].contains(type);
        _spliceIn(id, {
          'id': id,
          'inputs': <int>[],
          'processor': {
            'type': external ? 'external' : type,
            if (type == 'gain') 'db': 0.0,
            if (type == 'delay') 'samples': 4800,
          }
        });
        if (external) {
          doc.processors['$id'] = nativeNodeDefaults(type);
        }
      });

  void message(String value) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(value)));

  Future<void> saveCustom() async {
    var macros = <NodeMacro>[];
    final name = TextEditingController();
    String? existing;
    String? error;
    List<CustomNodeRevision> latest;
    try {
      latest = library.latest();
    } catch (e) {
      message('$e');
      return;
    }
    await showDialog<void>(
        context: context,
        builder: (context) => _OwnsControllers(
            controllers: [name],
            child: StatefulBuilder(
                builder: (context, refresh) => AlertDialog(
                      title: const Text('Save as Custom Node'),
                      content: SizedBox(
                          width: 480,
                          child: SingleChildScrollView(
                              child:
                                  Column(mainAxisSize: MainAxisSize.min, children: [
                            TextField(
                                controller: name,
                                decoration: InputDecoration(
                                    labelText: 'Name', errorText: error)),
                            DropdownButton<String>(
                                value: existing ?? '',
                                isExpanded: true,
                                items: [
                                  const DropdownMenuItem(
                                      value: '', child: Text('Create new node')),
                                  for (final item in latest)
                                    DropdownMenuItem(
                                        value: item.id,
                                        child:
                                            Text('New revision of ${item.name}')),
                                ],
                                onChanged: (v) => refresh(() {
                                      existing = v == '' ? null : v;
                                      macros = existing == null
                                          ? []
                                          : compatibleMacros(
                                              doc,
                                              latest
                                                  .firstWhere(
                                                      (r) => r.id == existing)
                                                  .macros);
                                      if (existing != null) {
                                        name.text = latest
                                            .firstWhere((r) => r.id == existing)
                                            .name;
                                      }
                                    })),
                            MacroPicker(
                                key: ValueKey(existing),
                                document: doc,
                                macros: macros,
                                onChanged: (value) =>
                                    refresh(() => macros = value)),
                          ]))),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Cancel')),
                        FilledButton(
                            onPressed: () {
                              try {
                                library.save(doc, name.text,
                                    id: existing, macros: macros);
                                Navigator.pop(context);
                                message('Custom node saved.');
                              } catch (e) {
                                refresh(() => error = '$e');
                              }
                            },
                            child: const Text('Save'))
                      ],
                    ))));
  }

  Future<void> openWorkbench() async {
    final choice = await showAeroControlBay<ToneWorkbenchResult>(context,
        title: 'Tone Workbench',
        icon: Icons.compare_arrows,
        child: ToneWorkbench(
            document: doc, client: widget.client!, showHeader: false));
    if (!mounted || choice == null) return;
    edit(() {
      doc.data = choice.document;
      doc.assetDirectory = choice.assetDirectory;
      doc.positions.clear();
      _selected = null;
    });
  }

  Future<void> loadStarter(String file) async {
    try {
      final preset = PatchDocument()
        ..importJson(await rootBundle.loadString('assets/patches/$file.json'));
      if (!mounted) return;
      preset.data['sample_rate'] = doc.data['sample_rate'];
      edit(() {
        doc.data = preset.data;
        doc.positions.clear();
        _selected = null;
      });
    } catch (e) {
      if (mounted) message('Could not load starter rig: $e');
    }
  }

  Future<void> browseCustom() async {
    List<CustomNodeRevision> latest;
    try {
      latest = library.latest();
    } catch (e) {
      message('$e');
      return;
    }
    final chosen = await showDialog<CustomNodeRevision>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('My Nodes'),
              content: SizedBox(
                  width: 400,
                  child: latest.isEmpty
                      ? const Text('No saved nodes yet.')
                      : SingleChildScrollView(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                          for (final r in latest)
                            ListTile(
                                title: Text(r.name),
                                subtitle: Text('Revision ${r.revision}'),
                                trailing: const Icon(Icons.add),
                                onTap: () => Navigator.pop(context, r)),
                        ]))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'))
              ],
            ));
    if (chosen == null || !mounted) return;
    if (chosen.document['sample_rate'] != doc.data['sample_rate']) {
      message('Custom node has a different sample rate.');
      return;
    }
    edit(() {
      final id =
          doc.nodes.fold<int>(0, (v, n) => math.max(v, n['id'] as int)) + 1;
      _spliceIn(id, {
        'id': id,
        'inputs': <int>[],
        'processor': {'type': 'external'}
      });
      doc.processors['$id'] = chosen.toProcessor();
      _selected = id;
    });
  }

  Future<void> editEmbedded(int id) async {
    final native = doc.processors['$id'] as Map;
    final child = PatchDocument()
      ..data =
          jsonDecode(jsonEncode(native['document'])) as Map<String, dynamic>
      ..assetDirectory = native['asset_directory'] as String;
    final committed = await showDialog<bool>(
        context: context,
        builder: (context) => Dialog(
            child: SizedBox(
                width: 1100,
                height: 750,
                child: Column(children: [
                  Row(children: [
                    Expanded(child: Text('  Edit ${native['name']}')),
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () {
                          final error = child.validate();
                          if (error != null) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(error)));
                            return;
                          }
                          Navigator.pop(context, true);
                        },
                        child: const Text('Apply changes'))
                  ]),
                  Expanded(
                      child: PatchEditor(document: child, library: library)),
                ]))));
    if (committed != true || !mounted) return;
    final previous = native['document'];
    final oldMacros = native['macros'];
    final retained = compatibleMacros(
            child,
            readNodeMacros(native,
                PatchDocument()..data = previous as Map<String, dynamic>))
        .map((m) => m.toJson())
        .toList();
    if (oldMacros != null) native['macros'] = retained;
    native['document'] = child.data;
    final error = doc.validate();
    native['document'] = previous;
    if (oldMacros != null) native['macros'] = oldMacros;
    if (error != null) {
      message(error);
      return;
    }
    edit(() {
      native['document'] = jsonDecode(jsonEncode(child.data));
      if (oldMacros != null) native['macros'] = retained;
      native['asset_directory'] = child.assetDirectory;
    });
  }

  void updateCustom(int id) {
    try {
      final current = doc.processors['$id'] as Map;
      final matches =
          library.latest().where((r) => r.id == current['library_id']);
      if (matches.isEmpty) {
        message('This node is no longer in the library.');
        return;
      }
      final replacement = matches.first.toProcessor();
      doc.processors['$id'] = replacement;
      final error = doc.validate();
      doc.processors['$id'] = current;
      if (error != null) {
        message(error);
        return;
      }
      edit(() => doc.processors['$id'] = replacement);
      message('Updated from library.');
    } catch (e) {
      message('$e');
    }
  }

  Future<void> jsonDialog(bool importing) async {
    final controller =
        TextEditingController(text: importing ? '' : doc.encode());
    String? error;
    await showDialog<void>(
        context: context,
        builder: (context) => _OwnsControllers(
            controllers: [controller],
            child: StatefulBuilder(
                builder: (context, refresh) => AlertDialog(
                      title:
                          Text(importing ? 'Import rig JSON' : 'Export rig JSON'),
                      content: SizedBox(
                          width: 640,
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const Text(
                                'Save JSON beside its NAM / IR assets. Asset paths are relative to that folder. The native renderer checks files and model compatibility.'),
                            const SizedBox(height: 12),
                            TextField(
                                controller: controller,
                                readOnly: !importing,
                                minLines: 5,
                                maxLines: 10,
                                decoration: InputDecoration(
                                    border: const OutlineInputBorder(),
                                    errorText: error)),
                          ])),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Close')),
                        FilledButton(
                            onPressed: () async {
                              if (importing) {
                                try {
                                  final candidate = PatchDocument()
                                    ..importJson(controller.text);
                                  edit(() {
                                    doc.data = candidate.data;
                                    doc.positions.clear();
                                    _selected = null;
                                  });
                                  Navigator.pop(context);
                                } catch (e) {
                                  refresh(() => error = e.toString());
                                }
                              } else {
                                await Clipboard.setData(
                                    ClipboardData(text: controller.text));
                                if (context.mounted) Navigator.pop(context);
                              }
                            },
                            child: Text(importing ? 'Import' : 'Copy JSON'))
                      ],
                    ))));
  }

  Widget number(Map target, String key, String title, double min, double max,
      {bool integer = false, bool percent = false, double? fallback}) {
    final value = ((target[key] ?? fallback) as num).toDouble();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          '$title: ${percent ? '${(value * 100).round()}%' : integer ? value.round() : value.toStringAsFixed(1)}'),
      Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChangeStart: (_) {
            _undo.add(snapshot());
            if (_undo.length > 50) _undo.removeAt(0);
            _redo.clear();
          },
          onChanged: (v) => setState(() {
                target[key] = integer ? v.round() : v;
                doc.changed();
              })),
    ]);
  }

  Widget nodeCard(Map node) {
    final id = node['id'];
    final p = node['processor'] as Map;
    final type = p['type'];
    final native = doc.processors['$id'] as Map?;
    final inputs = node['inputs'] as List;
    return Container(
        width: 280,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Aero.c.inkSoft),
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Aero.c.surfaceHigh, Aero.c.surface]),
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Expanded(
                    child: Text(label(node),
                        style: TextStyle(
                            color: Aero.c.ink,
                            fontWeight: FontWeight.bold))),
                if (type != 'input' && type != 'output')
                  IconButton(
                      tooltip: 'Remove node',
                      icon: const Icon(Icons.close),
                      onPressed: () => edit(() {
                            doc.nodes.remove(node);
                            doc.processors.remove('$id');
                            for (final n in doc.nodes) {
                              (n['inputs'] as List).remove(id);
                              if (n['key'] == id) n.remove('key');
                            }
                          })),
              ]),
              if (type != 'input') ...[
                Text('INPUT CONNECTIONS',
                    style: TextStyle(color: Aero.c.inkSoft)),
                Wrap(spacing: 4, children: [
                  for (final source in doc.nodes)
                    if (source['id'] != id &&
                        source['processor']['type'] != 'output')
                      FilterChip(
                          label: Text(label(source as Map)),
                          selected: inputs.contains(source['id']),
                          onSelected: (selected) {
                            if (selected) {
                              connect(source['id'] as int, id as int);
                            } else {
                              edit(() => inputs.remove(source['id']));
                            }
                          }),
                ]),
              ],
              if (type == 'gain') number(p, 'db', 'Gain · dB', -80, 24),
              if (type == 'delay')
                number(p, 'samples', 'Delay · samples', 0, 192000,
                    integer: true),
              if (native?['type'] == 'reverb') ...[
                number(native!, 'decay_seconds', 'Decay · seconds', .3, 12),
                number(native, 'mix', 'Mix · wet', 0, 1,
                    percent: true, fallback: 1.0),
                number(native, 'duck', 'Duck · under playing', 0, 1,
                    percent: true, fallback: 0.0),
              ],
              if (native?['type'] == 'compressor') ...[
                number(native!, 'threshold_db', 'Threshold · dB', -48, 0),
                number(native, 'ratio', 'Ratio · :1', 1, 20),
                number(native, 'attack_ms', 'Attack · ms', .5, 50),
                number(native, 'release_ms', 'Release · ms', 30, 500),
                number(native, 'level_db', 'Level · dB', -12, 24),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
                SwitchListTile(
                  title: const Text('Auto makeup gain'),
                  value: native['auto_makeup'] as bool,
                  onChanged: (value) =>
                      edit(() => native['auto_makeup'] = value),
                ),
              ],
              if (native?['type'] == 'eq') ...[
                number(native!, 'low_db', 'Low · dB', -12, 12),
                number(native, 'mid_db', 'Mid · dB', -12, 12),
                number(native, 'high_db', 'High · dB', -12, 12),
              ],
              if (native?['type'] == 'gate') ...[
                number(native!, 'threshold_db', 'Threshold · dB', -120, -10),
                number(native, 'hysteresis_db', 'Hysteresis · dB', 0, 30),
                number(native, 'hold_ms', 'Hold · ms', 0, 500),
                number(native, 'release_ms', 'Release · ms', 5, 1000),
                number(native, 'range_db', 'Range · dB', 0, 90),
              ],
              if (native?['type'] == 'dehiss' ||
                  native?['type'] == 'demud') ...[
                number(
                    native!,
                    'threshold_db',
                    'Threshold · dB',
                    native['type'] == 'dehiss' ? -100 : -12,
                    native['type'] == 'dehiss' ? -30 : 6),
                number(
                    native,
                    'frequency_hz',
                    'Frequency · Hz',
                    native['type'] == 'dehiss' ? 1500 : 120,
                    native['type'] == 'dehiss' ? 8000 : 500),
                number(native, 'range_db', 'Range · dB', 0,
                    native['type'] == 'dehiss' ? 40 : 12),
              ],
              if (native?['type'] == 'harmony') ...[
                DropdownButton<int>(
                    value: native!['key'] as int,
                    items: [
                      for (var i = 0; i < scaleKeyNames.length; i++)
                        DropdownMenuItem(
                            value: i, child: Text('Key: ${scaleKeyNames[i]}'))
                    ],
                    onChanged: (v) => edit(() => native['key'] = v)),
                DropdownButton<int>(
                    value: native['scale'] as int,
                    items: [
                      for (var i = 0; i < harmonizerScaleNames.length; i++)
                        DropdownMenuItem(
                            value: i,
                            child: Text('Scale: ${harmonizerScaleNames[i]}'))
                    ],
                    onChanged: (v) => edit(() => native['scale'] = v)),
                DropdownButton<int>(
                    value: native['steps'] as int,
                    items: [
                      for (var i = 0; i < harmonizerIntervalNames.length; i++)
                        DropdownMenuItem(
                            value: i - 7,
                            child:
                                Text('Interval: ${harmonizerIntervalNames[i]}'))
                    ],
                    onChanged: (v) => edit(() => native['steps'] = v)),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
              ],
              if (native?['type'] == 'gate' || native?['type'] == 'harmony')
                DropdownButton<int?>(
                    key: ValueKey('listens-$id'),
                    isExpanded: true,
                    value: node['key'] as int?,
                    items: [
                      const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Listens to: Its own input')),
                      for (final other in doc.nodes)
                        if (other['id'] != id &&
                            other['processor']['type'] != 'output')
                          DropdownMenuItem<int?>(
                              value: other['id'] as int,
                              child: Text(
                                  'Listens to: ${other['processor']['type'] == 'input' ? 'Clean guitar (Input)' : label(other as Map)}',
                                  overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => edit(() {
                          if (v == null) {
                            node.remove('key');
                          } else {
                            node['key'] = v;
                          }
                        })),
              if (native?['type'] == 'echo') ...[
                number(native!, 'time_ms', 'Time · ms', 20, 1800),
                number(native, 'feedback', 'Feedback', 0, .92, percent: true),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
                number(native, 'duck', 'Duck · under playing', 0, 1,
                    percent: true),
              ],
              if (native?['type'] == 'fuzz') ...[
                number(native!, 'drive_db', 'Drive · dB', 0, 36),
                number(native, 'bias', 'Bias · asymmetry', -1, 1),
                number(native, 'tone', 'Tone · darker to brighter', 0, 1,
                    percent: true),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
                number(native, 'output_db', 'Output · dB', -36, 6),
              ],
              if (native?['type'] == 'overdrive') ...[
                number(native!, 'drive_db', 'Drive · dB', 0, 24),
                number(native, 'tone', 'Tone · darker to brighter', 0, 1,
                    percent: true),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
                number(native, 'output_db', 'Output · dB', -24, 6),
              ],
              if (native?['type'] == 'edge_amp') ...[
                number(native!, 'drive_db', 'Preamp drive · dB', 0, 30),
                number(native, 'tone', 'Tone', 0, 1, percent: true),
                number(native, 'touch', 'Touch compression', 0, 1,
                    percent: true),
                number(native, 'master_db', 'Master · dB', -36, 6),
              ],
              if (native != null &&
                  ['chorus', 'flanger', 'tremolo']
                      .contains(native['type'])) ...[
                number(
                    native,
                    'rate_hz',
                    'Rate · Hz',
                    native['type'] == 'tremolo' ? .1 : .05,
                    native['type'] == 'chorus'
                        ? 8
                        : native['type'] == 'flanger'
                            ? 5
                            : 18),
                number(native, 'depth', 'Depth', 0, 1, percent: true),
                if (native['type'] == 'flanger')
                  number(native, 'feedback', 'Feedback', -.85, .85,
                      percent: true),
              ],
              if (native != null &&
                  ['chorus', 'flanger', 'octaver'].contains(native['type']))
                number(
                    native,
                    'mix',
                    native['type'] == 'octaver' ? 'Octave mix' : 'Mix · wet',
                    0,
                    1,
                    percent: true),
              if (native?['type'] == 'octaver')
                SwitchListTile(
                  title: const Text('Clean mode'),
                  value: native!['clean_mode'] as bool,
                  onChanged: (value) =>
                      edit(() => native['clean_mode'] = value),
                ),
              if (native?['type'] == 'transpose') ...[
                number(native!, 'semitones', 'Shift · semitones', -12, 12,
                    integer: true),
                DropdownButton<String>(
                    value: native['quality'] as String,
                    items: const [
                      DropdownMenuItem(value: 'fast', child: Text('Fast')),
                      DropdownMenuItem(value: 'smooth', child: Text('Smooth'))
                    ],
                    onChanged: (v) => edit(() => native['quality'] = v)),
                Text(transposeHint(native)),
              ],
              if (native?['type'] == 'envelope_filter') ...[
                number(native!, 'sensitivity', 'Sensitivity', 0, 1,
                    percent: true),
                number(native, 'base_hz', 'Base frequency · Hz', 80, 2000),
                number(native, 'resonance', 'Resonance', .5, 8),
                number(native, 'decay_ms', 'Decay · ms', 20, 1000),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true),
              ],
              if (native?['type'] == 'ring_mod') ...[
                number(native!, 'frequency_hz', 'Frequency · Hz', 1, 4000),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true)
              ],
              if (native?['type'] == 'slicer') ...[
                number(native!, 'bpm', 'Tempo · BPM', 30, 300),
                DropdownButton<int>(
                    value: native['division'] as int,
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('Quarter notes')),
                      DropdownMenuItem(value: 2, child: Text('Eighth notes')),
                      DropdownMenuItem(value: 4, child: Text('Sixteenth notes'))
                    ],
                    onChanged: (v) => edit(() => native['division'] = v)),
                DropdownButton<String>(
                    value: native['pattern'] as String,
                    items: const [
                      DropdownMenuItem(value: 'pulse', child: Text('Pulse')),
                      DropdownMenuItem(
                          value: 'offbeat', child: Text('Offbeat')),
                      DropdownMenuItem(value: 'gallop', child: Text('Gallop'))
                    ],
                    onChanged: (v) => edit(() => native['pattern'] = v)),
                number(native, 'depth', 'Depth', 0, 1, percent: true),
                const Text('Free-running; not synchronized to transport.'),
              ],
              if (native?['type'] == 'bitcrusher') ...[
                number(native!, 'bits', 'Bit depth · bits', 4, 16,
                    integer: true),
                number(native, 'rate_hz', 'Sample rate · Hz', 1000, 48000),
                number(native, 'mix', 'Mix · wet', 0, 1, percent: true)
              ],
              if (native?['type'] == 'custom') ...[
                Text('Revision ${native!['revision']}'),
                ...macroSliders(native, number),
                TextButton(
                    onPressed: () => editEmbedded(id as int),
                    child: const Text('Inspect / edit custom node')),
                TextButton(
                    onPressed: () => updateCustom(id as int),
                    child: const Text('Update from library')),
              ],
              if (native != null &&
                  (native['type'] == 'nam' || native['type'] == 'cabinet')) ...[
                Row(children: [
                  Expanded(
                    child: TextFormField(
                        key: ValueKey('$id-${native['path']}'),
                        initialValue: native['path'] as String,
                        decoration: const InputDecoration(
                            labelText: 'Relative asset path',
                            helperText:
                                'Choose a file, or type a path and press Enter'),
                        onFieldSubmitted: (v) =>
                            edit(() => native['path'] = v.trim())),
                  ),
                  TextButton(
                    key: ValueKey('choose-asset-$id'),
                    onPressed: () async {
                      final nam = native['type'] == 'nam';
                      final chosen = await pickSystemFile(
                          title: nam
                              ? 'Choose a NAM capture'
                              : 'Choose a cabinet IR',
                          filter: nam
                              ? 'NAM capture | *.nam'
                              : 'Wave audio | *.wav *.WAV');
                      if (chosen == null || !mounted) return;
                      // Stored relative to the asset folder when inside it.
                      final root = doc.assetDirectory.endsWith('/')
                          ? doc.assetDirectory
                          : '${doc.assetDirectory}/';
                      edit(() => native['path'] = chosen.startsWith(root)
                          ? chosen.substring(root.length)
                          : chosen);
                    },
                    child: const Text('CHOOSE…'),
                  ),
                ]),
                if (native['type'] == 'nam')
                  DropdownButton<String>(
                      isExpanded: true,
                      value: native['input'] as String,
                      items: [
                        for (final v in ['left', 'right', 'average'])
                          DropdownMenuItem(value: v, child: Text('Input: $v'))
                      ],
                      onChanged: (v) => edit(() => native['input'] = v)),
                if (native['type'] == 'nam') ...[
                  const Text('ROLE'),
                  SegmentedButton<String>(
                      key: ValueKey('nam-role-$id'),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 'raw', label: Text('RAW')),
                        ButtonSegment(value: 'amp', label: Text('AMP')),
                        ButtonSegment(value: 'drive', label: Text('DRIVE')),
                      ],
                      selected: {
                        native['amp'] is Map
                            ? 'amp'
                            : native['drive'] is Map
                                ? 'drive'
                                : 'raw'
                      },
                      onSelectionChanged: (v) => edit(() {
                            native.remove('amp');
                            native.remove('drive');
                            if (v.first == 'amp') {
                              native['amp'] = {
                                'bass_db': 0.0,
                                'mid_db': 0.0,
                                'treble_db': 0.0,
                                'volume_db': 0.0,
                                'tight_hz': 0.0
                              };
                            } else if (v.first == 'drive') {
                              native['drive'] = {
                                'drive_db': 0.0,
                                'mix': 1.0,
                                'level_db': 0.0,
                                'align': true
                              };
                            }
                          })),
                  if (native['amp'] is Map) ...[
                    number(
                        native['amp'] as Map, 'bass_db', 'Bass · dB', -12, 12),
                    number(native['amp'] as Map, 'mid_db', 'Mid · dB', -12, 12),
                    number(native['amp'] as Map, 'treble_db', 'Treble · dB',
                        -12, 12),
                    number(native['amp'] as Map, 'volume_db', 'Volume · dB',
                        -24, 24),
                    number(native['amp'] as Map, 'tight_hz',
                        'Tight · Hz (0 = off)', 0, 300),
                  ],
                  if (native['drive'] is Map) ...[
                    number(native['drive'] as Map, 'drive_db', 'Drive · dB',
                        -24, 24),
                    number(native['drive'] as Map, 'mix', 'Mix · wet', 0, 1,
                        percent: true),
                    number(native['drive'] as Map, 'level_db', 'Level · dB',
                        -24, 24),
                    SwitchListTile(
                      title: const Text('Align to capture'),
                      value: (native['drive'] as Map)['align'] != false,
                      onChanged: (value) =>
                          edit(() => (native['drive'] as Map)['align'] = value),
                    ),
                  ],
                  SwitchListTile(
                    title: const Text('Normalize level'),
                    value: native['normalize'] == true,
                    onChanged: (value) =>
                        edit(() => native['normalize'] = value),
                  ),
                ],
                if (native['type'] == 'cabinet') ...[
                  number(native, 'duration_seconds', 'IR length · seconds', .02,
                      1),
                  number(native, 'gain_db', 'Gain · dB', -24, 12,
                      fallback: 0.0),
                  SwitchListTile(
                    title: const Text('Low cut'),
                    value: ((native['low_cut_hz'] ?? 0) as num) > 0,
                    onChanged: (on) =>
                        edit(() => native['low_cut_hz'] = on ? 80.0 : 0.0),
                  ),
                  if (((native['low_cut_hz'] ?? 0) as num) > 0)
                    number(native, 'low_cut_hz', 'Low cut · Hz', 20, 500),
                  SwitchListTile(
                    title: const Text('High cut'),
                    value: ((native['high_cut_hz'] ?? 0) as num) > 0,
                    onChanged: (on) =>
                        edit(() => native['high_cut_hz'] = on ? 8000.0 : 0.0),
                  ),
                  if (((native['high_cut_hz'] ?? 0) as num) > 0)
                    number(native, 'high_cut_hz', 'High cut · Hz', 1000, 20000),
                ],
              ],
              if (type == 'input')
                const Text('Stereo source • native sample rate'),
              if (type == 'mixer')
                const Text('Sums 2–8 inputs. Use gain nodes for headroom.'),
            ]));
  }

  @override
  Widget build(BuildContext context) {
    // The engine can hand a node back under another id (see
    // PatchDocument.renamed): the selection follows it, or clears.
    if (_selected case final id? when !doc.nodes.any((n) => n['id'] == id)) {
      _selected = doc.renamed[id];
    }
    final error = doc.validate();
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxHeight < 350;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_legacy != null && _sync != null) _legacyBanner(_legacy!),
        if (!compact || widget.onSimple != null)
          Padding(
              padding: EdgeInsets.fromLTRB(
                  12, compact ? 4 : 10, 12, compact ? 4 : 10),
              child: Row(children: [
                Expanded(
                  child: compact
                      ? const SizedBox.shrink()
                      : Text(
                          widget.client == null
                              ? 'OFFLINE — export JSON to keep your draft.'
                              : 'Every node of your rig: every edit plays on the guitar. Save a preset to keep it.',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Aero.c.inkSoft)),
                ),
                if (widget.onSimple != null)
                  AdvancedToggle(
                      value: true, onChanged: (_) => widget.onSimple!()),
              ])),
        Scrollbar(
            controller: _toolbarScroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
                controller: _toolbarScroll,
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  PopupMenuButton<String>(
                      tooltip: 'Add node',
                      onSelected: (value) =>
                          value == 'my_nodes' ? browseCustom() : add(value),
                      itemBuilder: (_) => [
                            for (final category in <String, List<String>>{
                              'Mixing': ['gain', 'mixer', 'delay'],
                              'Dynamics & EQ': [
                                'compressor',
                                'gate',
                                'eq',
                                'dehiss',
                                'demud'
                              ],
                              'Drive': ['overdrive', 'fuzz'],
                              'Modulation': [
                                'chorus',
                                'flanger',
                                'tremolo',
                                'ring_mod',
                                'slicer'
                              ],
                              'Filter & texture': [
                                'envelope_filter',
                                'bitcrusher'
                              ],
                              'Pitch': ['transpose', 'octaver', 'harmony'],
                              'Amp & cabinet': ['edge_amp', 'nam', 'cabinet'],
                              'Space': ['reverb', 'echo'],
                              'Library': ['my_nodes'],
                            }.entries) ...[
                              PopupMenuItem<String>(
                                  enabled: false, child: Text(category.key)),
                              for (final type in category.value)
                                PopupMenuItem(
                                    value: type,
                                    child: Text(type == 'my_nodes'
                                        ? 'My Nodes'
                                        : type == 'demud'
                                            ? 'DE-MUD'
                                            : type == 'slicer'
                                                ? 'RHYTHMIC SLICER'
                                                : type == 'ring_mod'
                                                    ? 'RING MODULATOR'
                                                    : type == 'echo'
                                                        ? 'DELAY'
                                                        : type == 'delay'
                                                            ? 'DELAY LINE'
                                                            : type
                                                                .replaceAll(
                                                                    '_', ' ')
                                                                .toUpperCase())),
                            ],
                          ],
                      child: const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('+ ADD NODE'))),
                  // The two things you reach for most come first, so a
                  // narrow Patch Lab doesn't hide them past the edge.
                  if (widget.client != null)
                    TextButton.icon(
                        onPressed: openWorkbench,
                        icon: const Icon(Icons.compare_arrows),
                        label: const Text('Compare rigs')),
                  if (widget.client != null)
                    TextButton.icon(
                      icon: const Icon(Icons.play_circle_outline),
                      label: const Text('Preview'),
                      onPressed: () => showAeroControlBay<void>(context,
                          title: 'PREVIEW',
                          icon: Icons.graphic_eq,
                          child: SingleChildScrollView(
                              child: PatchAudioControls(
                                  document: doc, client: widget.client!))),
                    ),
                  if (_sync != null) _rigStatus(_sync),
                  IconButton(
                      tooltip: 'Undo',
                      onPressed:
                          _undo.isEmpty ? null : () => history(_undo, _redo),
                      icon: const Icon(Icons.undo)),
                  IconButton(
                      tooltip: 'Redo',
                      onPressed:
                          _redo.isEmpty ? null : () => history(_redo, _undo),
                      icon: const Icon(Icons.redo)),
                  IconButton(
                      tooltip: _canvasMode
                          ? 'Show connection cards'
                          : 'Show node canvas',
                      onPressed: () =>
                          setState(() => _canvasMode = !_canvasMode),
                      icon: Icon(_canvasMode
                          ? Icons.view_agenda_outlined
                          : Icons.account_tree_outlined)),
                  TextButton(
                      onPressed: error == null ? saveCustom : null,
                      child: const Text('Save as Custom Node')),
                  TextButton(
                      onPressed: browseCustom, child: const Text('My Nodes')),
                  PopupMenuButton<String>(
                      tooltip: 'Load starter rig',
                      onSelected: loadStarter,
                      itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'glass_arpeggios',
                                child: Text(
                                    'Glass Arpeggios · clean chorus and room')),
                            PopupMenuItem(
                                value: 'split_drive',
                                child: Text('Split Drive · parallel crunch')),
                            PopupMenuItem(
                                value: 'octave_motion',
                                child:
                                    Text('Octave Motion · fuzz and tremolo')),
                          ],
                      icon: const Icon(Icons.library_music_outlined)),
                  TextButton(
                      onPressed: () => jsonDialog(true),
                      child: const Text('Import JSON')),
                  TextButton(
                      onPressed: error == null ? () => jsonDialog(false) : null,
                      child: const Text('Export JSON')),
                  Text('${doc.data['sample_rate']} Hz'),
                ]))),
        Padding(
            padding: EdgeInsets.symmetric(
                horizontal: 12, vertical: compact ? 2 : 12),
            child: Text(error ?? 'Routing valid',
                maxLines: compact ? 1 : null,
                overflow: compact ? TextOverflow.ellipsis : null,
                style: TextStyle(
                    color:
                        error == null ? Aero.c.highlight : Aero.c.ink))),
        Expanded(
            child: _canvasMode
                ? LayoutBuilder(builder: (context, constraints) {
                    final selected = doc.nodes
                        .where((n) => n['id'] == _selected)
                        .firstOrNull;
                    final canvas = PatchCanvas(
                      document: doc,
                      selected: _selected,
                      label: label,
                      onSelect: (id) => setState(() => _selected = id),
                      onConnect: connect,
                      onMoveStart: () => edit(() {}),
                    );
                    if (selected == null) return canvas;
                    final inspector = SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        TextButton.icon(
                            onPressed: () => setState(() => _selected = null),
                            icon: const Icon(Icons.close),
                            label: const Text('Close controls')),
                        nodeCard(selected as Map),
                      ]),
                    );
                    if (constraints.maxWidth >= 800) {
                      return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: canvas),
                            SizedBox(width: 300, child: inspector)
                          ]);
                    }
                    // On short/touch displays, controls replace the canvas until closed.
                    return Center(child: inspector);
                  })
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Wrap(spacing: 16, runSpacing: 16, children: [
                      for (final node in doc.nodes) nodeCard(node as Map)
                    ]))),
      ]);
    });
  }
}

/// A new native node's settings, as Patch Lab's + ADD NODE creates it.
Map<String, dynamic> nativeNodeDefaults(String type) => {
      'type': type,
      if (type == 'nam' || type == 'cabinet') 'path': '',
      if (type == 'fuzz') ...{
        'drive_db': 18.0,
        'bias': 0.0,
        'tone': .5,
        'mix': 1.0,
        'output_db': -12.0,
      },
      if (type == 'overdrive') ...{
        'drive_db': 9.0,
        'tone': .5,
        'mix': 1.0,
        'output_db': -6.0
      },
      if (type == 'edge_amp') ...{
        'drive_db': 12.0,
        'tone': .55,
        'touch': .55,
        'master_db': -6.0
      },
      if (type == 'chorus') ...{'rate_hz': .8, 'depth': .5, 'mix': .35},
      if (type == 'flanger') ...{
        'rate_hz': .3,
        'depth': .55,
        'feedback': .25,
        'mix': .4
      },
      if (type == 'tremolo') ...{'rate_hz': 4.0, 'depth': .55},
      if (type == 'octaver') ...{'mix': .45, 'clean_mode': false},
      if (type == 'transpose') ...{'semitones': -2, 'quality': 'fast'},
      if (type == 'envelope_filter') ...{
        'sensitivity': .5,
        'base_hz': 300.0,
        'resonance': 2.0,
        'decay_ms': 200.0,
        'mix': 1.0
      },
      if (type == 'ring_mod') ...{'frequency_hz': 80.0, 'mix': .5},
      if (type == 'slicer') ...{
        'bpm': 120.0,
        'division': 2,
        'pattern': 'pulse',
        'depth': 1.0
      },
      if (type == 'bitcrusher') ...{'bits': 8, 'rate_hz': 12000.0, 'mix': .5},
      if (type == 'nam') 'input': 'average',
      if (type == 'cabinet') 'duration_seconds': .2,
      if (type == 'reverb') 'decay_seconds': 2.5,
      if (type == 'compressor') ...{
        'threshold_db': -24.0,
        'ratio': 4.0,
        'attack_ms': 10.0,
        'release_ms': 150.0,
        'level_db': 0.0,
        'mix': 1.0,
        'auto_makeup': true
      },
      if (type == 'eq') ...{'low_db': 0.0, 'mid_db': 0.0, 'high_db': 0.0},
      if (type == 'gate') ...{
        'threshold_db': -50.0,
        'hysteresis_db': 6.0,
        'hold_ms': 30.0,
        'release_ms': 200.0,
        'range_db': 25.0
      },
      if (type == 'dehiss') ...{
        'threshold_db': -58.0,
        'frequency_hz': 4000.0,
        'range_db': 18.0
      },
      if (type == 'demud') ...{
        'threshold_db': -3.0,
        'frequency_hz': 250.0,
        'range_db': 6.0
      },
      if (type == 'harmony') ...{'key': 0, 'scale': 0, 'steps': 2, 'mix': .5},
      if (type == 'echo') ...{
        'time_ms': 375.0,
        'feedback': .4,
        'mix': .3,
        'duck': 0.0
      },
    };
