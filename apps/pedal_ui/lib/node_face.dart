part of 'main.dart';

/// What a node shows on the advanced canvas: its kind (colour and a big
/// icon, as on the board), a name, a one-line summary of its settings, its
/// on/off light, and #n when the rig has more than one.
class NodeFace {
  const NodeFace({
    required this.icon,
    required this.color,
    required this.title,
    required this.summary,
    this.number,
    this.switchable = false,
    this.on = true,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String summary;
  final int? number;

  /// Has an on/off switch (shows a light).
  final bool switchable;
  final bool on;
}

class NodeColors {
  static const utility = Color(0xff13a39a);
  static const capture = Color(0xffd9822b);
  static const drive = Color(0xffd9603a);
  static const cabinet = Color(0xffb7792f);
  static const routing = Color(0xff5d6f8a);
  static const creative = Color(0xffc0479a);
  static const custom = Color(0xff5f8f3a);
}

const _utilities = {'gate', 'dehiss', 'demud', 'compressor'};
const _switchable = {
  'reverb', 'compressor', 'eq', 'gate', 'dehiss', 'demud', 'harmony', //
  'echo', 'chorus', 'flanger', 'tremolo', 'octaver', 'nam', 'cabinet',
};

String _db(num? v) {
  final x = (v ?? 0).toDouble();
  final s = x.abs() >= 10 ? x.toStringAsFixed(0) : x.toStringAsFixed(1);
  return '${x > 0 ? '+' : ''}${s.replaceAll(RegExp(r'\.0$'), '')} dB';
}

String _pct(num? v) => '${((v ?? 0) * 100).round()}%';
String _num(num? v, [int places = 1]) =>
    (v ?? 0).toStringAsFixed(places).replaceAll(RegExp(r'\.0+$'), '');

/// A capture or IR file's name as the rack shows it.
String _assetName(Object? path) {
  if (path is! String || path.isEmpty) return 'no file';
  final file = path.split('/').last;
  final dot = file.lastIndexOf('.');
  return lcdName(dot > 0 ? file.substring(0, dot) : file);
}

NodeFace nodeFace(PatchDocument doc, Map node, {BoardView? view}) {
  final id = node['id'] as int;
  final processor = node['processor'] as Map;
  final graphType = processor['type'] as String;
  final p = graphType == 'external'
      ? ((doc.processors['$id'] as Map?) ?? const {})
      : processor;
  final type = (p['type'] as String?) ?? graphType;
  final on = p['enabled'] != false;
  final calibration = (doc.data['calibration'] as Map?) ?? const {};
  int? keyOf() => node['key'] is num ? (node['key'] as num).toInt() : null;
  String nameOf(int other) {
    for (final n in doc.nodes) {
      if (n['id'] == other) return nodeFace(doc, n as Map).title;
    }
    return '#$other';
  }

  final listens = keyOf() == null ? '' : ' · listens to ${nameOf(keyOf()!)}';
  int? number() {
    final v = view;
    if (v == null) return null;
    for (final pedal in v.pedals) {
      if (pedal.nodeId == id) return pedal.number;
    }
    for (final unit in v.rack) {
      if (unit.nodeId == id) return unit.number;
    }
    return null;
  }

  final effect = pedalNodeTypes[type];
  if (graphType == 'external' && effect != null) {
    final summary = switch (type) {
      'reverb' =>
        '${_num(p['decay_seconds'])} s · mix ${_pct(p['mix'] ?? 1.0)}',
      'echo' => '${_num(p['time_ms'], 0)} ms · feedback ${_pct(p['feedback'])}',
      'chorus' ||
      'flanger' ||
      'tremolo' =>
        '${_num(p['rate_hz'], 2)} Hz · depth ${_pct(p['depth'])}',
      'compressor' =>
        '${_db(p['threshold_db'])} · ${_num(p['ratio'])}:1$listens',
      'gate' => '${_db(p['threshold_db'])}$listens',
      'dehiss' ||
      'demud' =>
        '${_db(p['threshold_db'])} · ${_num(p['frequency_hz'], 0)} Hz',
      'eq' =>
        'L ${_num(p['low_db'])} · M ${_num(p['mid_db'])} · H ${_num(p['high_db'])}',
      'octaver' =>
        '${p['clean_mode'] == true ? 'clean' : 'analog'} · mix ${_pct(p['mix'])}',
      'harmony' => '${p['steps']} steps · mix ${_pct(p['mix'])}$listens',
      _ => '',
    };
    return NodeFace(
      icon: effect.icon,
      color: _utilities.contains(type) ? NodeColors.utility : effect.color,
      title: effect.label,
      summary: summary,
      number: number(),
      switchable: true,
      on: on,
    );
  }

  return switch (type) {
    'input' => const NodeFace(
        icon: Icons.input,
        color: NodeColors.routing,
        title: 'INPUT',
        summary: 'your guitar'),
    'output' => const NodeFace(
        icon: Icons.output,
        color: NodeColors.routing,
        title: 'OUTPUT',
        summary: 'to rig level and the speakers'),
    'gain' when id == calibration['input_gain'] => NodeFace(
        icon: Icons.tune,
        color: NodeColors.routing,
        title: 'INPUT LEVEL',
        summary: 'calibration into the captures'),
    'gain' when id == calibration['handoff_gain'] => NodeFace(
        icon: Icons.tune,
        color: NodeColors.routing,
        title: 'HAND-OFF',
        summary: 'calibration from drive to amp'),
    'gain' => NodeFace(
        icon: Icons.tune,
        color: NodeColors.routing,
        title: 'GAIN',
        summary: _db(p['db'])),
    'mixer' => NodeFace(
        icon: Icons.call_merge,
        color: NodeColors.routing,
        title: 'MIXER',
        summary: '${(node['inputs'] as List).length} inputs'),
    'delay' => NodeFace(
        icon: Icons.timer_outlined,
        color: NodeColors.routing,
        title: 'DELAY LINE',
        summary:
            '${_num((p['samples'] as num? ?? 0) * 1000 / ((doc.data['sample_rate'] as num?) ?? 48000), 1)} ms'),
    'nam' when p['amp'] is Map => NodeFace(
        icon: Icons.speaker_group,
        color: NodeColors.capture,
        title: 'AMP',
        summary: '${_assetName(p['path'])} · '
            'B ${_num((p['amp'] as Map)['bass_db'])} '
            'M ${_num((p['amp'] as Map)['mid_db'])} '
            'T ${_num((p['amp'] as Map)['treble_db'])}',
        number: number(),
        switchable: true,
        on: on),
    'nam' when p['drive'] is Map => NodeFace(
        icon: Icons.bolt,
        color: NodeColors.drive,
        title: 'DRIVE',
        summary: '${_assetName(p['path'])} · '
            '${_db((p['drive'] as Map)['drive_db'])}',
        number: number(),
        switchable: true,
        on: on),
    'nam' => NodeFace(
        icon: Icons.memory,
        color: NodeColors.capture,
        title: 'CAPTURE',
        summary: _assetName(p['path']),
        switchable: true,
        on: on),
    'cabinet' => NodeFace(
        icon: Icons.speaker,
        color: NodeColors.cabinet,
        title: 'CAB',
        summary: _assetName(p['path']),
        number: number(),
        switchable: true,
        on: on),
    'fuzz' => NodeFace(
        icon: Icons.flash_on,
        color: NodeColors.creative,
        title: 'FUZZ',
        summary: '${_db(p['drive_db'])} · tone ${_pct(p['tone'])}'),
    'overdrive' => NodeFace(
        icon: Icons.local_fire_department_outlined,
        color: NodeColors.creative,
        title: 'OVERDRIVE',
        summary: '${_db(p['drive_db'])} · tone ${_pct(p['tone'])}'),
    'edge_amp' => NodeFace(
        icon: Icons.whatshot_outlined,
        color: NodeColors.creative,
        title: 'EDGE AMP',
        summary: '${_db(p['drive_db'])} · touch ${_pct(p['touch'])}'),
    'transpose' => NodeFace(
        icon: Icons.swap_vert,
        color: NodeColors.creative,
        title: 'TRANSPOSE',
        summary:
            '${(p['semitones'] as num? ?? 0) > 0 ? '+' : ''}${p['semitones']} semitones'),
    'envelope_filter' => NodeFace(
        icon: Icons.ssid_chart,
        color: NodeColors.creative,
        title: 'ENVELOPE FILTER',
        summary:
            '${_num(p['base_hz'], 0)} Hz · sensitivity ${_pct(p['sensitivity'])}'),
    'ring_mod' => NodeFace(
        icon: Icons.radio_button_checked,
        color: NodeColors.creative,
        title: 'RING MOD',
        summary: '${_num(p['frequency_hz'], 0)} Hz · mix ${_pct(p['mix'])}'),
    'slicer' => NodeFace(
        icon: Icons.content_cut,
        color: NodeColors.creative,
        title: 'SLICER',
        summary: '${_num(p['bpm'], 0)} bpm · 1/${p['division']}'),
    'bitcrusher' => NodeFace(
        icon: Icons.grain,
        color: NodeColors.creative,
        title: 'BITCRUSHER',
        summary: '${p['bits']} bits · ${_num(p['rate_hz'], 0)} Hz'),
    'custom' => NodeFace(
        icon: Icons.hub_outlined,
        color: NodeColors.custom,
        title: ((p['name'] as String?) ?? 'CUSTOM').toUpperCase(),
        summary: 'your custom node'),
    _ => NodeFace(
        icon: Icons.extension_outlined,
        color: NodeColors.routing,
        title: type.replaceAll('_', ' ').toUpperCase(),
        summary: '',
        switchable: _switchable.contains(type),
        on: on),
  };
}
