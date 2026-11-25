part of 'main.dart';

Color get _pickerCell => Aero.c.surfaceAlt;
Color get _pickerPad => Aero.c.surface;

double _snapDefinition(_ControlDefinition d, double actual) {
  if (d.divisions <= 0) return actual.clamp(d.minimum, d.maximum).toDouble();
  final lo = d.sliderValue(d.minimum);
  final hi = d.sliderValue(d.maximum);
  final step = (hi - lo) / d.divisions;
  final slider = d.sliderValue(actual);
  final snapped = lo + ((slider - lo) / step).round() * step;
  return d.actualValue(snapped.clamp(lo, hi).toDouble());
}

/// Modulation rate (x, logarithmic) and depth (y, linear) in one drag.
class _DeckXYPad extends StatefulWidget {
  const _DeckXYPad({
    required this.x,
    required this.y,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  final _ControlDefinition x;
  final _ControlDefinition y;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final void Function(_ControlDefinition, double) onChangeEnd;

  @override
  State<_DeckXYPad> createState() => _DeckXYPadState();
}

class _DeckXYPadState extends State<_DeckXYPad> {
  double? _dragX;
  double? _dragY;

  double get _xValue =>
      _dragX ?? widget.values[widget.x.keyName] ?? widget.x.minimum;
  double get _yValue =>
      _dragY ?? widget.values[widget.y.keyName] ?? widget.y.minimum;

  double _lnMin() => math.log(math.max(widget.x.minimum, 1e-6));
  double _lnMax() => math.log(math.max(widget.x.maximum, 1e-6));

  double _xPos(double v) {
    final span = _lnMax() - _lnMin();
    if (span <= 0) return 0;
    return ((math.log(math.max(v, 1e-6)) - _lnMin()) / span).clamp(0.0, 1.0);
  }

  double _yPos(double v) {
    final span = widget.y.maximum - widget.y.minimum;
    if (span <= 0) return 0;
    return ((v - widget.y.minimum) / span).clamp(0.0, 1.0);
  }

  void _move(Offset p, double side) {
    final nx = (p.dx / side).clamp(0.0, 1.0);
    final ny = (1 - p.dy / side).clamp(0.0, 1.0);
    final xv = _snapDefinition(
        widget.x, math.exp(_lnMin() + nx * (_lnMax() - _lnMin())));
    final yv = _snapDefinition(widget.y,
        widget.y.minimum + ny * (widget.y.maximum - widget.y.minimum));
    setState(() {
      _dragX = xv;
      _dragY = yv;
    });
    widget.onChanged(widget.x, xv);
    widget.onChanged(widget.y, yv);
  }

  void _end() {
    final xv = _dragX;
    final yv = _dragY;
    setState(() {
      _dragX = null;
      _dragY = null;
    });
    if (xv != null) widget.onChangeEnd(widget.x, xv);
    if (yv != null) widget.onChangeEnd(widget.y, yv);
  }

  String _strip(String s) => s.startsWith('+') ? s.substring(1) : s;

  @override
  Widget build(BuildContext context) {
    final px = _xPos(_xValue);
    final py = _yPos(_yValue);
    final readout =
        '${_strip(widget.x.format(_xValue))} · ${_strip(widget.y.format(_yValue))}';
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: _pickerCell,
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final side = math.max(20.0, math.min(box.maxWidth, box.maxHeight));
        final wide = box.maxWidth > box.maxHeight * 1.4;
        final pad = SizedBox(
          key: ValueKey('deck-xy-${widget.x.keyName}'),
          width: side,
          height: side,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _move(d.localPosition, side),
            onTapUp: (_) => _end(),
            onPanStart: (d) => _move(d.localPosition, side),
            onPanUpdate: (d) => _move(d.localPosition, side),
            onPanEnd: (_) => _end(),
            onPanCancel: _end,
            child: CustomPaint(
              painter: _XYPadPainter(
                px: px,
                py: py,
                xLabel: '${widget.x.label} →',
                yLabel: '${widget.y.label} ↑',
              ),
            ),
          ),
        );
        if (!wide) return Center(child: pad);
        return Row(children: [
          pad,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: _pickerPad,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: _WavePreviewPainter(rate: px, depth: py),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                SizedBox(
                  height: 18,
                  width: double.infinity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      readout,
                      key: const ValueKey('deck-xy-readout'),
                      style: TextStyle(
                        color: Aero.c.ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ]);
      }),
    );
  }
}

class _XYPadPainter extends CustomPainter {
  _XYPadPainter({
    required this.px,
    required this.py,
    required this.xLabel,
    required this.yLabel,
  });

  final double px;
  final double py;
  final String xLabel;
  final String yLabel;

  void _text(Canvas canvas, String s, Offset at) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          color: Aero.c.inkSoft.withValues(alpha: .7),
          fontSize: 9,
          fontWeight: FontWeight.w900,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 200);
    tp.paint(canvas, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)),
        Paint()..color = _pickerPad);
    final grid = Paint()
      ..color = Aero.c.inkSoft.withValues(alpha: .12)
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final f = i / 4;
      canvas.drawLine(
          Offset(size.width * f, 0), Offset(size.width * f, size.height), grid);
      canvas.drawLine(Offset(0, size.height * f),
          Offset(size.width, size.height * f), grid);
    }
    _text(canvas, xLabel, Offset(4, size.height - 13));
    _text(canvas, yLabel, const Offset(4, 3));
    final dot = Offset(px * size.width, (1 - py) * size.height);
    canvas.drawCircle(
        dot, 11, Paint()..color = Aero.c.highlight.withValues(alpha: .25));
    canvas.drawCircle(dot, 5, Paint()..color = Aero.c.highlight);
  }

  @override
  bool shouldRepaint(_XYPadPainter old) =>
      old.px != px ||
      old.py != py ||
      old.xLabel != xLabel ||
      old.yLabel != yLabel;
}

class _WavePreviewPainter extends CustomPainter {
  _WavePreviewPainter({required this.rate, required this.depth});

  final double rate;
  final double depth;

  @override
  void paint(Canvas canvas, Size size) {
    final cycles = 1 + 5 * rate;
    final amp = (0.08 + 0.87 * depth) * size.height / 2;
    final mid = size.height / 2;
    final path = Path();
    for (var i = 0; i <= 48; i++) {
      final t = i / 48;
      final p = Offset(
          t * size.width, mid - amp * math.sin(t * cycles * 2 * math.pi));
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Aero.c.accent);
  }

  @override
  bool shouldRepaint(_WavePreviewPainter old) =>
      old.rate != rate || old.depth != depth;
}

/// Delay time by tap tempo or note value.
class _DeckTapTime extends StatefulWidget {
  const _DeckTapTime({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    this.now,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final DateTime Function()? now;

  @override
  State<_DeckTapTime> createState() => _DeckTapTimeState();
}

class _DeckTapTimeState extends State<_DeckTapTime> {
  static const _notes = <(String, String, double)>[
    ('♩', 'quarter', 1),
    ('♪.', 'dotted', 0.75),
    ('♪', 'eighth', 0.5),
    ('♪³', 'triplet', 1 / 3),
  ];

  double _bpm = 120;
  double? _note; // null = FREE
  final _taps = <DateTime>[];
  double? _dragMs;

  _ControlDefinition get _d => widget.definition;

  @override
  void initState() {
    super.initState();
    final saved = PracticeMemory.instance.get<num>('delay:bpm');
    if (saved != null) _bpm = saved.toDouble().clamp(40.0, 300.0);
    for (final n in _notes) {
      if ((_timeFor(n.$3) - widget.value).abs() <= 3) {
        _note = n.$3;
        break;
      }
    }
  }

  double _timeFor(double note) =>
      (60000 / _bpm * note).clamp(_d.minimum, _d.maximum).toDouble();

  void _commit(double ms) {
    widget.onChanged(ms);
    widget.onChangeEnd(ms);
  }

  void _setBpm(double bpm) {
    setState(() => _bpm = bpm.clamp(40.0, 300.0).toDouble());
    PracticeMemory.instance.set('delay:bpm', _bpm);
    final note = _note;
    if (note != null) _commit(_timeFor(note));
  }

  void _setNote(double? note) {
    setState(() => _note = note);
    if (note != null) _commit(_timeFor(note));
  }

  void _tap() {
    final now = (widget.now ?? DateTime.now)();
    if (_taps.isNotEmpty && now.difference(_taps.last).inMilliseconds > 2000) {
      _taps.clear();
    }
    _taps.add(now);
    while (_taps.length > 4) {
      _taps.removeAt(0);
    }
    if (_taps.length < 2) return;
    var total = 0;
    for (var i = 1; i < _taps.length; i++) {
      total += _taps[i].difference(_taps[i - 1]).inMilliseconds;
    }
    final interval = total / (_taps.length - 1);
    if (interval <= 0) return;
    final bpm = (60000 / interval).clamp(40.0, 300.0).toDouble();
    setState(() => _bpm = bpm);
    PracticeMemory.instance.set('delay:bpm', _bpm);
    final note = _note;
    _commit(note != null
        ? _timeFor(note)
        : interval.clamp(_d.minimum, _d.maximum).toDouble());
  }

  void _dragUpdate(double dy) {
    final from = _dragMs ?? widget.value;
    final next = (from - dy * 5).clamp(_d.minimum, _d.maximum).toDouble();
    _dragMs = next;
    widget.onChanged(_snapDefinition(_d, next));
    setState(() {});
  }

  void _dragEnd() {
    final v = _dragMs;
    setState(() => _dragMs = null);
    if (v != null) widget.onChangeEnd(_snapDefinition(_d, v));
  }

  Widget _bpmButton(String key, IconData icon, double delta) => InkWell(
        key: ValueKey(key),
        borderRadius: BorderRadius.circular(6),
        onTap: () => _setBpm(_bpm + delta),
        child: SizedBox(
          width: 24,
          height: 24,
          child: Icon(icon, size: 16, color: Aero.c.inkSoft),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final free = _note == null;
    final ms =
        free ? _snapDefinition(_d, _dragMs ?? widget.value) : _timeFor(_note!);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _pickerCell,
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final button = math.max(40.0, math.min(box.maxHeight, 96.0));
        return Row(children: [
          SizedBox(
            width: button,
            height: button,
            child: Material(
              color: Aero.c.accent,
              shape: const CircleBorder(),
              child: InkWell(
                key: const ValueKey('deck-tap'),
                customBorder: const CircleBorder(),
                onTap: _tap,
                child: Center(
                  child: Text('TAP',
                      style: TextStyle(
                        color: Aero.c.surface,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      )),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GestureDetector(
                    key: const ValueKey('deck-tap-time'),
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragUpdate:
                        free ? (d) => _dragUpdate(d.delta.dy) : null,
                    onVerticalDragEnd: free ? (_) => _dragEnd() : null,
                    child: Text(
                      '${ms.round()} ms',
                      style: TextStyle(
                        color: Aero.c.ink,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  Row(
                    key: const ValueKey('deck-tap-bpm'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _bpmButton('deck-tap-bpm-minus', Icons.remove, -1),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          '${_bpm.round()} BPM',
                          style: TextStyle(
                            color: Aero.c.inkSoft,
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      _bpmButton('deck-tap-bpm-plus', Icons.add, 1),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final n in _notes) ...[
                      SizedBox(
                        width: 36,
                        child: RailChip(
                          key: ValueKey('deck-note-${n.$2}'),
                          label: n.$1,
                          selected: _note == n.$3,
                          onTap: () => _setNote(n.$3),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    SizedBox(
                      width: 48,
                      child: RailChip(
                        key: const ValueKey('deck-note-free'),
                        label: 'FREE',
                        selected: free,
                        onTap: () => _setNote(null),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ]);
      }),
    );
  }
}

/// Discrete choices: a piano strip for musical keys, chips otherwise.
class _DeckChoice extends StatelessWidget {
  const _DeckChoice({
    required this.definition,
    required this.value,
    required this.onChangeEnd,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChangeEnd;

  static const _whites = [0, 2, 4, 5, 7, 9, 11];
  static const _blacks = {1: 1, 3: 2, 6: 4, 8: 5, 10: 6};

  @override
  Widget build(BuildContext context) {
    final labels = definition.labels ?? const <String>[];
    final selected = (value - definition.minimum).round();
    final piano =
        labels.length == 12 && definition.keyName.toLowerCase().contains('key');
    final current =
        selected >= 0 && selected < labels.length ? labels[selected] : '';
    void pick(int i) => onChangeEnd(definition.minimum + i);

    Widget body;
    if (piano) {
      body = LayoutBuilder(builder: (context, box) {
        final ww = box.maxWidth / 7;
        final bw = ww * 0.6;
        final bh = box.maxHeight * 0.6;
        return Stack(children: [
          for (var w = 0; w < 7; w++)
            Positioned(
              left: w * ww,
              top: 0,
              width: ww,
              height: box.maxHeight,
              child: GestureDetector(
                key:
                    ValueKey('deck-choice-${definition.keyName}-${_whites[w]}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => pick(_whites[w]),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: .5),
                  alignment: Alignment.bottomCenter,
                  padding: const EdgeInsets.only(bottom: 2),
                  decoration: BoxDecoration(
                    color: selected == _whites[w]
                        ? Aero.c.highlight
                        : Aero.c.isLight
                            ? const Color(0xffffffff)
                            : Aero.c.ink,
                    borderRadius:
                        const BorderRadius.vertical(bottom: Radius.circular(4)),
                  ),
                  child: Text(labels[_whites[w]],
                      style: TextStyle(
                        color: Aero.c.isLight && selected != _whites[w]
                            ? Aero.c.inkMuted
                            : Aero.c.surface,
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                      )),
                ),
              ),
            ),
          for (final e in _blacks.entries)
            Positioned(
              left: e.value * ww - bw / 2,
              top: 0,
              width: bw,
              height: bh,
              child: GestureDetector(
                key: ValueKey('deck-choice-${definition.keyName}-${e.key}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => pick(e.key),
                child: Container(
                  decoration: BoxDecoration(
                    color:
                        selected == e.key
                            ? Aero.c.highlight
                            : Aero.c.isLight
                                ? Aero.c.ink
                                : Aero.c.surface,
                    border: Border.all(color: Aero.c.canvas),
                    borderRadius:
                        const BorderRadius.vertical(bottom: Radius.circular(3)),
                  ),
                ),
              ),
            ),
        ]);
      });
    } else {
      body = SingleChildScrollView(
        child: Wrap(spacing: 4, runSpacing: 4, children: [
          for (var i = 0; i < labels.length; i++)
            SizedBox(
              width: labels[i].length * 7.0 + 22,
              child: RailChip(
                key: ValueKey('deck-choice-${definition.keyName}-$i'),
                label: labels[i],
                selected: i == selected,
                onTap: () => pick(i),
              ),
            ),
        ]),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: _pickerCell,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 14,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                piano ? '${definition.label}  $current' : definition.label,
                style: TextStyle(
                  color: Aero.c.inkSoft,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Expanded(child: body),
        ],
      ),
    );
  }
}

@visibleForTesting
Widget debugDeckXYPad({
  required Map<String, double> values,
  required void Function(String key, double value) onChanged,
  required void Function(String key, double value) onChangeEnd,
}) =>
    _DeckXYPad(
      x: const _ControlDefinition('rate', 'RATE', 0.05, 18, 0, 'Hz',
          logarithmic: true),
      y: const _ControlDefinition('depth', 'DEPTH', 0, 1, 100, '%',
          percent: true),
      values: values,
      onChanged: (d, v) => onChanged(d.keyName, v),
      onChangeEnd: (d, v) => onChangeEnd(d.keyName, v),
    );

@visibleForTesting
Widget debugDeckTapTime({
  required double value,
  required ValueChanged<double> onChanged,
  required ValueChanged<double> onChangeEnd,
  DateTime Function()? now,
}) =>
    _DeckTapTime(
      definition:
          const _ControlDefinition('time', 'TIME', 20, 1800, 1780, 'ms'),
      value: value,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
      now: now,
    );

@visibleForTesting
Widget debugDeckChoice({
  required String keyName,
  required List<String> labels,
  required double value,
  required ValueChanged<double> onChangeEnd,
  double minimum = 0,
}) =>
    _DeckChoice(
      definition: _ControlDefinition(keyName, keyName.toUpperCase(), minimum,
          minimum + labels.length - 1, labels.length - 1, '',
          labels: labels),
      value: value,
      onChangeEnd: onChangeEnd,
    );
