part of 'main.dart';

const Color _graphBackground = Color(0xff061b40);
const Color _graphCell = Color(0xff0d2c5e);

void _paintGraphText(Canvas canvas, String text, Offset at,
    {double size = 9, Color? color, bool rightAlign = false}) {
  final painter = TextPainter(
    text: TextSpan(
        text: text,
        style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w800,
            color: color ?? LostChrome.ice.withValues(alpha: .6))),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  painter.paint(canvas, rightAlign ? at - Offset(painter.width, 0) : at);
}

double _snapLinear(_ControlDefinition d, double v) {
  final lo = d.minimum;
  final hi = d.maximum;
  if (d.divisions <= 0) return v.clamp(lo, hi).toDouble();
  final step = (hi - lo) / d.divisions;
  return (lo + ((v - lo) / step).round() * step).clamp(lo, hi).toDouble();
}

/// A threshold set by dragging a line over the live input level.
class _DeckThresholdMeter extends StatefulWidget {
  const _DeckThresholdMeter({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    this.meters,
    this.shadeAbove = false,
    this.zoneLabel,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final Stream<MeterSnapshot>? meters;
  final bool shadeAbove;
  final String? zoneLabel;

  @override
  State<_DeckThresholdMeter> createState() => _DeckThresholdMeterState();
}

class _DeckThresholdMeterState extends State<_DeckThresholdMeter> {
  static const _keep = 60;
  final List<double> _history = [];
  StreamSubscription<MeterSnapshot>? _sub;
  double? _dragValue;

  _ControlDefinition get _d => widget.definition;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant _DeckThresholdMeter old) {
    super.didUpdateWidget(old);
    if (old.meters != widget.meters) {
      _sub?.cancel();
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = widget.meters?.listen((m) {
      if (!mounted) return;
      setState(() {
        _history.add(m.inputDb.isFinite ? m.inputDb : _d.minimum);
        if (_history.length > _keep) {
          _history.removeRange(0, _history.length - _keep);
        }
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  double _valueAt(double dy, double height) {
    final frac = (1 - dy / math.max(height, 1)).clamp(0.0, 1.0);
    return _snapLinear(_d, _d.minimum + frac * (_d.maximum - _d.minimum));
  }

  void _move(double dy, double height) {
    final v = _valueAt(dy, height);
    setState(() => _dragValue = v);
    widget.onChanged(v);
  }

  void _end() {
    final v = _dragValue;
    setState(() => _dragValue = null);
    if (v != null) widget.onChangeEnd(v);
  }

  @override
  Widget build(BuildContext context) {
    final value = _dragValue ?? widget.value;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: _graphCell,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: Text('${_d.label} · drag the line',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.ice)),
            ),
            const SizedBox(width: 6),
            Text(_d.format(value),
                maxLines: 1,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: LostChrome.lime)),
          ]),
          const SizedBox(height: 4),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final h = box.maxHeight;
              return GestureDetector(
                key: ValueKey('deck-threshold-${_d.keyName}'),
                behavior: HitTestBehavior.opaque,
                onTapDown: (t) => _move(t.localPosition.dy, h),
                onTap: _end,
                onTapCancel: () => setState(() => _dragValue = null),
                onVerticalDragStart: (t) => _move(t.localPosition.dy, h),
                onVerticalDragUpdate: (t) => _move(t.localPosition.dy, h),
                onVerticalDragEnd: (_) => _end(),
                onVerticalDragCancel: _end,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _ThresholdPainter(
                      history: List.of(_history),
                      min: _d.minimum,
                      max: _d.maximum,
                      value: value,
                      shadeAbove: widget.shadeAbove,
                      zoneLabel: widget.zoneLabel,
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }
}

class _ThresholdPainter extends CustomPainter {
  _ThresholdPainter({
    required this.history,
    required this.min,
    required this.max,
    required this.value,
    required this.shadeAbove,
    required this.zoneLabel,
  });

  final List<double> history;
  final double min;
  final double max;
  final double value;
  final bool shadeAbove;
  final String? zoneLabel;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _graphBackground);
    double yOf(double db) =>
        size.height * (1 - ((db - min) / (max - min)).clamp(0.0, 1.0));

    final grid = Paint()
      ..color = LostChrome.ice.withValues(alpha: .12)
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final ty = yOf(value);
    final zone = shadeAbove
        ? Rect.fromLTRB(0, 0, size.width, ty)
        : Rect.fromLTRB(0, ty, size.width, size.height);
    canvas.drawRect(
        zone, Paint()..color = const Color(0xffff7892).withValues(alpha: .12));
    if (zoneLabel != null && zone.height > 12) {
      _paintGraphText(canvas, zoneLabel!,
          Offset(6, shadeAbove ? zone.top + 3 : zone.bottom - 13));
    }

    final path = Path();
    if (history.isEmpty) {
      path
        ..moveTo(0, size.height)
        ..lineTo(size.width, size.height);
    } else {
      final dx = size.width / (_DeckThresholdMeterState._keep - 1);
      final startX = size.width - (history.length - 1) * dx;
      for (var i = 0; i < history.length; i++) {
        final p = Offset(startX + i * dx, yOf(history[i]));
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..color = LostChrome.electric);

    canvas.drawLine(
        Offset(0, ty),
        Offset(size.width, ty),
        Paint()
          ..color = LostChrome.lime
          ..strokeWidth = 2);
    canvas.drawCircle(
        Offset(size.width - 10, ty), 7, Paint()..color = LostChrome.lime);
    canvas.drawCircle(
        Offset(size.width - 10, ty),
        7,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = _graphBackground);
  }

  @override
  bool shouldRepaint(_ThresholdPainter old) => true;
}

enum _FilterKind { highPass, lowPass, dip }

class _FilterHandle {
  const _FilterHandle(this.kind, this.frequency, {this.depth});

  final _FilterKind kind;
  final _ControlDefinition frequency;
  final _ControlDefinition? depth;
}

/// Frequency controls as handles on a response curve.
class _DeckFilterCurve extends StatefulWidget {
  const _DeckFilterCurve({
    required this.handles,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
    super.key,
  });

  final List<_FilterHandle> handles;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final void Function(_ControlDefinition, double) onChangeEnd;
  final void Function(_ControlDefinition)? onToggle;

  @override
  State<_DeckFilterCurve> createState() => _DeckFilterCurveState();
}

class _DeckFilterCurveState extends State<_DeckFilterCurve> {
  static const _fMin = 20.0;
  static const _fMax = 20000.0;
  static const _dbTop = 6.0;
  static const _dbBottom = -24.0;

  final Map<String, double> _live = {};
  final Map<String, double> _lastOn = {};
  int? _active;
  Offset _doubleTapAt = Offset.zero;

  double _raw(_ControlDefinition d) =>
      _live[d.keyName] ?? widget.values[d.keyName] ?? d.minimum;

  bool _isOff(_FilterHandle h) =>
      widget.onToggle != null && _raw(h.frequency) == 0;

  double _freq(_FilterHandle h) {
    final d = h.frequency;
    final v = _raw(d);
    if (_isOff(h)) {
      return _lastOn[d.keyName] ??
          (h.kind == _FilterKind.lowPass
              ? d.maximum
              : math.max(d.minimum, _fMin));
    }
    return math.max(v, d.minimum);
  }

  double _depth(_FilterHandle h) =>
      h.depth == null ? 0 : _raw(h.depth!).clamp(0.0, 24.0).toDouble();

  double _xOf(double hz, double w) =>
      w * (math.log(hz.clamp(_fMin, _fMax) / _fMin) / math.log(_fMax / _fMin));
  double _hzOf(double x, double w) =>
      _fMin * math.pow(_fMax / _fMin, (x / math.max(w, 1)).clamp(0.0, 1.0));
  double _yOf(double db, double h) =>
      h * ((_dbTop - db.clamp(_dbBottom, _dbTop)) / (_dbTop - _dbBottom));
  double _dbOf(double y, double h) =>
      _dbTop - (y / math.max(h, 1)).clamp(0.0, 1.0) * (_dbTop - _dbBottom);

  double _gain(double hz) {
    var db = 0.0;
    for (final h in widget.handles) {
      if (_isOff(h)) continue;
      final f = _freq(h);
      switch (h.kind) {
        case _FilterKind.highPass:
          db -= 10 * math.log(1 + math.pow(f / hz, 4)) / math.ln10;
        case _FilterKind.lowPass:
          db -= 10 * math.log(1 + math.pow(hz / f, 4)) / math.ln10;
        case _FilterKind.dip:
          final oct = math.log(hz / f) / math.ln2;
          db -= _depth(h) * math.exp(-0.5 * math.pow(oct / 0.5, 2));
      }
    }
    return db;
  }

  Offset _handlePoint(_FilterHandle h, Size s) {
    final f = _freq(h);
    final db = h.kind == _FilterKind.dip ? -_depth(h) : _gain(f);
    return Offset(_xOf(f, s.width), _yOf(db, s.height));
  }

  int? _nearest(Offset p, Size s) {
    int? best;
    var bestDist = 24.0;
    for (var i = 0; i < widget.handles.length; i++) {
      final d = (_handlePoint(widget.handles[i], s) - p).distance;
      if (d <= bestDist) {
        bestDist = d;
        best = i;
      }
    }
    return best;
  }

  void _drag(Offset p, Size s) {
    final i = _active;
    if (i == null) return;
    final h = widget.handles[i];
    final fd = h.frequency;
    final hz = _hzOf(p.dx, s.width);
    final snapped = fd.actualValue(_snapLinear(
        _SliderView(fd), fd.sliderValue(hz.clamp(fd.minimum, fd.maximum))));
    _set(fd, snapped);
    final dd = h.depth;
    if (h.kind == _FilterKind.dip && dd != null) {
      final depth = (-_dbOf(p.dy, s.height)).clamp(dd.minimum, dd.maximum);
      _set(dd, _snapLinear(dd, depth.toDouble()));
    }
  }

  void _set(_ControlDefinition d, double v) {
    setState(() => _live[d.keyName] = v);
    widget.onChanged(d, v);
  }

  void _end() {
    final changed = Map.of(_live);
    setState(() {
      _live.clear();
      _active = null;
    });
    for (final h in widget.handles) {
      for (final d in [h.frequency, if (h.depth != null) h.depth!]) {
        final v = changed[d.keyName];
        if (v != null) widget.onChangeEnd(d, v);
      }
    }
  }

  String _hz(double v) =>
      v >= 1000 ? '${(v / 1000).toStringAsFixed(1)} kHz' : '${v.round()} Hz';

  String get _summary => [
        for (final h in widget.handles)
          '${h.frequency.label.toUpperCase()} '
              '${_isOff(h) ? 'OFF' : _hz(_raw(h.frequency))}',
      ].join(' · ');

  @override
  Widget build(BuildContext context) {
    for (final h in widget.handles) {
      final v = _raw(h.frequency);
      if (v > 0) _lastOn[h.frequency.keyName] = v;
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: _graphCell,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              flex: 3,
              child: Text(_summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.ice)),
            ),
            if (widget.onToggle != null) ...[
              const SizedBox(width: 6),
              Flexible(
                flex: 2,
                child: Text('double-click a handle to turn it off',
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: LostChrome.ice.withValues(alpha: .6))),
              ),
            ],
          ]),
          const SizedBox(height: 4),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final size = Size(box.maxWidth, box.maxHeight);
              return GestureDetector(
                key: const ValueKey('deck-filter-curve'),
                behavior: HitTestBehavior.opaque,
                onPanDown: (d) {
                  final i = _nearest(d.localPosition, size);
                  _active = i != null && !_isOff(widget.handles[i]) ? i : null;
                },
                onPanUpdate: (d) => _drag(d.localPosition, size),
                onPanEnd: (_) => _end(),
                onPanCancel: () {
                  if (_live.isNotEmpty) {
                    _end();
                  } else {
                    _active = null;
                  }
                },
                onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
                onDoubleTap: () {
                  final toggle = widget.onToggle;
                  final i = _nearest(_doubleTapAt, size);
                  if (toggle != null && i != null) {
                    toggle(widget.handles[i].frequency);
                  }
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _FilterCurvePainter(
                      gain: _gain,
                      xOf: _xOf,
                      yOf: _yOf,
                      handles: [
                        for (final h in widget.handles)
                          (_handlePoint(h, size), _isOff(h)),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }
}

/// Lets [_snapLinear] work on the slider (possibly logarithmic) scale.
class _SliderView extends _ControlDefinition {
  _SliderView(_ControlDefinition d)
      : super(d.keyName, d.label, d.sliderValue(d.minimum),
            d.sliderValue(d.maximum), d.divisions, d.unit);
}

class _FilterCurvePainter extends CustomPainter {
  _FilterCurvePainter({
    required this.gain,
    required this.xOf,
    required this.yOf,
    required this.handles,
  });

  final double Function(double hz) gain;
  final double Function(double hz, double w) xOf;
  final double Function(double db, double h) yOf;
  final List<(Offset, bool)> handles;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _graphBackground);
    final grid = Paint()
      ..color = LostChrome.ice.withValues(alpha: .12)
      ..strokeWidth = 1;
    for (final (hz, label) in [
      (50.0, '50'),
      (200.0, '200'),
      (1000.0, '1k'),
      (4000.0, '4k'),
      (12000.0, '12k'),
    ]) {
      final x = xOf(hz, size.width);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      _paintGraphText(canvas, label, Offset(x + 2, size.height - 12), size: 8);
    }
    final zeroY = yOf(0, size.height);
    canvas.drawLine(Offset(0, zeroY), Offset(size.width, zeroY), grid);

    final curve = Path();
    final steps = math.max(40, size.width ~/ 3);
    for (var i = 0; i <= steps; i++) {
      final hz = 20 * math.pow(1000, i / steps);
      final p =
          Offset(size.width * i / steps, yOf(gain(hz.toDouble()), size.height));
      i == 0 ? curve.moveTo(p.dx, p.dy) : curve.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(curve)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        fill, Paint()..color = LostChrome.electric.withValues(alpha: .15));
    canvas.drawPath(
        curve,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..color = LostChrome.electric);

    for (final (p, off) in handles) {
      if (off) {
        canvas.drawCircle(
            p,
            7,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = LostChrome.lime.withValues(alpha: .7));
      } else {
        canvas.drawCircle(p, 7, Paint()..color = LostChrome.lime);
        canvas.drawCircle(
            p,
            7,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5
              ..color = _graphBackground);
      }
    }
  }

  @override
  bool shouldRepaint(_FilterCurvePainter old) => true;
}

@visibleForTesting
Widget debugDeckThreshold({
  required double value,
  required ValueChanged<double> onChanged,
  required ValueChanged<double> onChangeEnd,
  Stream<MeterSnapshot>? meters,
  double minimum = -80,
  double maximum = 0,
  int divisions = 80,
  bool shadeAbove = false,
  String? zoneLabel,
}) =>
    _DeckThresholdMeter(
      definition: _ControlDefinition(
          'threshold', 'Gate', minimum, maximum, divisions, 'dB'),
      value: value,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
      meters: meters,
      shadeAbove: shadeAbove,
      zoneLabel: zoneLabel,
    );

/// Handles: low cut (`low_cut`, 20-500 Hz), high cut (`high_cut`, 1k-20k Hz)
/// and a dip (`dip_freq` 200-8k Hz with `dip_depth` 0-18 dB).
@visibleForTesting
Widget debugDeckFilterCurve({
  required Map<String, double> values,
  required void Function(String key, double value) onChanged,
  required void Function(String key, double value) onChangeEnd,
  void Function(String key)? onToggle,
}) {
  const low = _ControlDefinition('low_cut', 'Low cut', 20, 500, 48, 'Hz',
      logarithmic: true);
  const high = _ControlDefinition('high_cut', 'High cut', 1000, 20000, 48, 'Hz',
      logarithmic: true);
  const dipF = _ControlDefinition('dip_freq', 'Dip', 200, 8000, 48, 'Hz',
      logarithmic: true);
  const dipD = _ControlDefinition('dip_depth', 'Dip depth', 0, 18, 36, 'dB');
  return _DeckFilterCurve(
    handles: const [
      _FilterHandle(_FilterKind.highPass, low),
      _FilterHandle(_FilterKind.lowPass, high),
      _FilterHandle(_FilterKind.dip, dipF, depth: dipD),
    ],
    values: values,
    onChanged: (d, v) => onChanged(d.keyName, v),
    onChangeEnd: (d, v) => onChangeEnd(d.keyName, v),
    onToggle: onToggle == null ? null : (d) => onToggle(d.keyName),
  );
}
