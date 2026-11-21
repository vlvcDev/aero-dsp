part of 'main.dart';

double _deckSnap(_ControlDefinition d, double slider) {
  final lo = d.sliderValue(d.minimum);
  final hi = d.sliderValue(d.maximum);
  if (d.divisions <= 0 || hi <= lo) return slider;
  final step = (hi - lo) / d.divisions;
  return lo + ((slider - lo) / step).round() * step;
}

/// A fader for a level in dB, built for the deck; see [debugDeckFader].
@visibleForTesting
Widget debugDeckFader({
  required String key,
  required String label,
  required double min,
  required double max,
  required int divisions,
  required String unit,
  required double value,
  required ValueChanged<double> onChanged,
  required ValueChanged<double> onChangeEnd,
}) =>
    _DeckFader(
      definition: _ControlDefinition(key, label, min, max, divisions, unit),
      value: value,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    );

@visibleForTesting
Widget debugDeckBlend({
  required String key,
  required String label,
  required double min,
  required double max,
  required int divisions,
  required String unit,
  required bool percent,
  required double value,
  required ValueChanged<double> onChanged,
  required ValueChanged<double> onChangeEnd,
}) =>
    _DeckBlend(
      definition: _ControlDefinition(key, label, min, max, divisions, unit,
          percent: percent),
      value: value,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    );

@visibleForTesting
Widget debugDeckBlendStack(List<String> keys) => _DeckBlendStack(
      controls: [
        for (final k in keys)
          _ControlDefinition(k, 'MIX', 0, 1, 100, '%', percent: true),
      ],
      values: const {},
      onChanged: (_, __) {},
      onChangeEnd: (_, __) {},
    );

/// A vertical mixer fader: label on top, value at the bottom, a cap you drag
/// along a slim track. Click the track to jump, double-click for 0 dB.
class _DeckFader extends StatefulWidget {
  const _DeckFader({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_DeckFader> createState() => _DeckFaderState();
}

class _DeckFaderState extends State<_DeckFader> {
  static const _capH = 14.0;
  static const _capW = 36.0;

  double? _last;

  _ControlDefinition get _d => widget.definition;
  double get _lo => _d.sliderValue(_d.minimum);
  double get _hi => _d.sliderValue(_d.maximum);

  double _fraction(double value) => _hi <= _lo
      ? 0
      : ((_d.sliderValue(value) - _lo) / (_hi - _lo)).clamp(0, 1);

  void _setFromDy(double dy, double height) {
    final travel = math.max(1.0, height - _capH);
    final f = (1 - (dy - _capH / 2) / travel).clamp(0.0, 1.0);
    final v = _d.actualValue(_deckSnap(_d, _lo + f * (_hi - _lo)));
    _last = v;
    widget.onChanged(v);
  }

  void _end() {
    final v = _last;
    _last = null;
    if (v != null) widget.onChangeEnd(v);
  }

  double get _resetValue =>
      (_d.minimum <= 0 && _d.maximum >= 0) ? 0 : _d.minimum;

  void _reset() {
    _last = null;
    widget.onChanged(_resetValue);
    widget.onChangeEnd(_resetValue);
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    final steps = _d.divisions > 0 ? _d.divisions : 100;
    final step = (_hi - _lo) / steps;
    final dir = event.scrollDelta.dy < 0 ? 1 : -1;
    final next = (_d.sliderValue(widget.value) + dir * step).clamp(_lo, _hi);
    final v = _d.actualValue(_deckSnap(_d, next.toDouble()));
    widget.onChanged(v);
    widget.onChangeEnd(v);
  }

  @override
  Widget build(BuildContext context) {
    final f = _fraction(widget.value);
    final unity = (_d.minimum < 0 && _d.maximum > 0) ? _fraction(0) : null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xff0d2c5e),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(_d.label,
                style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .5,
                    color: LostChrome.ice)),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final h = box.maxHeight;
              final travel = math.max(0.0, h - _capH);
              final capTop = (1 - f) * travel;
              return Tooltip(
                message: '${_d.label}: drag up or down, double-click for 0 dB',
                waitDuration: const Duration(milliseconds: 800),
                child: Listener(
                  onPointerSignal: _wheel,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeUpDown,
                    child: GestureDetector(
                      key: ValueKey('deck-fader-${_d.keyName}'),
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (t) => _setFromDy(t.localPosition.dy, h),
                      onTapUp: (_) => _end(),
                      onTapCancel: _end,
                      onDoubleTap: _reset,
                      onVerticalDragStart: (t) =>
                          _setFromDy(t.localPosition.dy, h),
                      onVerticalDragUpdate: (t) =>
                          _setFromDy(t.localPosition.dy, h),
                      onVerticalDragEnd: (_) => _end(),
                      onVerticalDragCancel: _end,
                      child: SizedBox(
                        width: double.infinity,
                        height: h,
                        child: Stack(
                          alignment: Alignment.topCenter,
                          children: [
                            Positioned(
                              top: _capH / 2,
                              bottom: _capH / 2,
                              child: Container(
                                width: 6,
                                decoration: BoxDecoration(
                                  color: const Color(0xff061b40),
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(
                                      color: const Color(0xff3f7fb8)),
                                ),
                              ),
                            ),
                            if (unity != null)
                              Positioned(
                                top: _capH / 2 + (1 - unity) * travel - .5,
                                child: Container(
                                  width: _capW - 4,
                                  height: 1,
                                  color: LostChrome.lime,
                                ),
                              ),
                            Positioned(
                              top: capTop,
                              child: Container(
                                width: _capW,
                                height: _capH,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(
                                      color: const Color(0xffbff3ff)),
                                  gradient: const LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      LostChrome.pearl,
                                      Color(0xff7fc4ee),
                                    ],
                                  ),
                                ),
                                child: Center(
                                  child: Container(
                                      height: 2,
                                      color: const Color(0xff082456)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(_d.format(widget.value),
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
  }
}

/// A horizontal blend slider for mix-type controls (dry/wet, duck depth).
class _DeckBlend extends StatefulWidget {
  const _DeckBlend({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_DeckBlend> createState() => _DeckBlendState();
}

class _DeckBlendState extends State<_DeckBlend> {
  static const _capW = 14.0;
  static const _capH = 24.0;

  double? _last;

  _ControlDefinition get _d => widget.definition;
  bool get _duck => _d.keyName.endsWith('_duck');
  double get _lo => _d.sliderValue(_d.minimum);
  double get _hi => _d.sliderValue(_d.maximum);

  (String, String) get _ends => switch (_d.keyName) {
        final k when k.endsWith('_duck') => ('OFF', 'STRONG'),
        'octaver_mix' => ('DRY', 'OCTAVE'),
        'harmonizer_mix' => ('DRY', 'HARMONY'),
        'compressor_mix' => ('DRY', 'SQUASHED'),
        _ => ('DRY', 'WET'),
      };

  void _setFromDx(double dx, double width) {
    final travel = math.max(1.0, width - _capW);
    final f = ((dx - _capW / 2) / travel).clamp(0.0, 1.0);
    final v = _d.actualValue(_deckSnap(_d, _lo + f * (_hi - _lo)));
    _last = v;
    widget.onChanged(v);
  }

  void _end() {
    final v = _last;
    _last = null;
    if (v != null) widget.onChangeEnd(v);
  }

  void _reset() {
    _last = null;
    final v = _duck
        ? 0.0.clamp(_d.minimum, _d.maximum).toDouble()
        : (_d.minimum + _d.maximum) / 2;
    widget.onChanged(v);
    widget.onChangeEnd(v);
  }

  @override
  Widget build(BuildContext context) {
    final f = _hi <= _lo
        ? 0.0
        : ((_d.sliderValue(widget.value) - _lo) / (_hi - _lo)).clamp(0.0, 1.0);
    final (left, right) = _ends;
    const small = TextStyle(
        fontSize: 9,
        fontWeight: FontWeight.w900,
        letterSpacing: .5,
        color: LostChrome.ice);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          Text(left, style: small),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              // "HARMONY 50%" beside a HARMONY end label would say it twice.
              child: Text(
                  _d.label == _ends.$2
                      ? _d.format(widget.value)
                      : '${_d.label} ${_d.format(widget.value)}',
                  style: const TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w900)),
            ),
          ),
          Text(right, style: small),
        ]),
        const SizedBox(height: 3),
        LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          final travel = math.max(0.0, w - _capW);
          return MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              key: ValueKey('deck-blend-${_d.keyName}'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (t) => _setFromDx(t.localPosition.dx, w),
              onTapUp: (_) => _end(),
              onTapCancel: _end,
              onDoubleTap: _reset,
              onHorizontalDragStart: (t) => _setFromDx(t.localPosition.dx, w),
              onHorizontalDragUpdate: (t) => _setFromDx(t.localPosition.dx, w),
              onHorizontalDragEnd: (_) => _end(),
              onHorizontalDragCancel: _end,
              child: SizedBox(
                height: _capH,
                width: double.infinity,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Positioned(
                      left: _capW / 2,
                      right: _capW / 2,
                      child: Container(
                        height: 10,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(5),
                          color: _duck ? const Color(0xff061b40) : null,
                          gradient: _duck
                              ? null
                              : const LinearGradient(colors: [
                                  LostChrome.pearl,
                                  LostChrome.electric,
                                ]),
                          border: Border.all(color: const Color(0xff3f7fb8)),
                        ),
                      ),
                    ),
                    Positioned(
                      left: f * travel,
                      child: Container(
                        width: _capW,
                        height: _capH,
                        decoration: BoxDecoration(
                          color: LostChrome.lime,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ],
    );
  }
}

/// Several [_DeckBlend]s stacked in one cell.
class _DeckBlendStack extends StatelessWidget {
  const _DeckBlendStack({
    required this.controls,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  final List<_ControlDefinition> controls;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final void Function(_ControlDefinition, double) onChangeEnd;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xff0d2c5e),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final c in controls)
              _DeckBlend(
                key: ValueKey('deck-blend-cell-${c.keyName}'),
                definition: c,
                value: values[c.keyName] ?? c.minimum,
                onChanged: (v) => onChanged(c, v),
                onChangeEnd: (v) => onChangeEnd(c, v),
              ),
          ],
        ),
      );
}
