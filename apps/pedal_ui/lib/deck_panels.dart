part of 'main.dart';

/// A pedal's controls shown in the deck rather than a window: what the rail
/// at the left needs to label and close it.
typedef DeckRail = ({String title, IconData icon, VoidCallback onClose});

/// The deck's control panel: a narrow rail (title, close, on/off, options)
/// beside a row of large knobs that fills the rest. Built for a deck about
/// 150–300 px tall, without scrolling.
class DeckRailLayout extends StatelessWidget {
  const DeckRailLayout({
    required this.rail,
    required this.railItems,
    required this.body,
    this.railFooter,
    super.key,
  });

  final DeckRail rail;

  /// On/off, presets, tabs: stacked under the title; they scroll if the
  /// deck is very short.
  final List<Widget> railItems;

  /// Pinned to the bottom of the rail (REMOVE).
  final Widget? railFooter;
  final Widget body;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('deck-controls'),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Aero.c.surfaceAlt,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Aero.c.lineStrong),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 150,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(rail.icon, size: 15, color: Aero.c.inkSoft),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(rail.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontFamily: AeroType.display, fontVariations: AeroType.black, 
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                              letterSpacing: .6)),
                    ),
                    IconButton(
                      tooltip: 'Close (show the input scope)',
                      onPressed: rail.onClose,
                      constraints:
                          const BoxConstraints.tightFor(width: 24, height: 24),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.close, size: 16),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final item in railItems)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: item,
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (railFooter != null) railFooter!,
                ],
              ),
            ),
            Container(
              width: 1,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: Aero.c.lineStrong,
            ),
            Expanded(child: body),
          ],
        ),
      );
}

/// ON/BYPASS switch with the help button, the first thing in a rail.
class RailPower extends StatelessWidget {
  const RailPower(
      {required this.on, required this.onChanged, this.help, super.key});

  final bool on;
  final ValueChanged<bool>? onChanged;
  final Widget? help;

  @override
  Widget build(BuildContext context) => Row(children: [
        SizedBox(
          height: 28,
          child: FittedBox(
            child: Switch(
              key: const ValueKey('effect-on-switch'),
              value: on,
              onChanged: onChanged,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(on ? 'ON' : 'BYPASS',
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: on ? Aero.c.highlight : Aero.c.inkSoft)),
        const Spacer(),
        if (help != null) help!,
      ]);
}

/// A compact rail button: a preset, a tab, or an action.
class RailChip extends StatelessWidget {
  const RailChip({
    required this.label,
    required this.onTap,
    this.selected = false,
    this.icon,
    super.key,
  });

  final String label;
  final VoidCallback? onTap;
  final bool selected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? Aero.c.highlight : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                  color: selected
                      ? Aero.c.highlight
                      : Aero.c.inkSoft
                          .withValues(alpha: onTap == null ? .3 : .8)),
            ),
            child: Row(children: [
              if (icon != null) ...[
                Icon(icon,
                    size: 13,
                    color: selected ? Aero.c.surfaceAlt : Aero.c.inkSoft),
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: .4,
                        color: selected
                            ? Aero.c.surfaceAlt
                            : Aero.c.inkSoft
                                .withValues(alpha: onTap == null ? .5 : 1))),
              ),
            ]),
          ),
        ),
      );
}

/// A rail switch that waits for the engine: shows the new state once the
/// change is accepted, and stays put if it fails.
class RailToggleChip extends StatefulWidget {
  const RailToggleChip({
    required this.label,
    required this.initial,
    required this.onChanged,
    this.tooltip,
    super.key,
  });

  final String label;
  final bool initial;
  final Future<void> Function(bool on) onChanged;
  final String? tooltip;

  @override
  State<RailToggleChip> createState() => _RailToggleChipState();
}

class _RailToggleChipState extends State<RailToggleChip> {
  late bool _on = widget.initial;
  bool _busy = false;

  Future<void> _toggle() async {
    setState(() => _busy = true);
    try {
      await widget.onChanged(!_on);
      if (mounted) setState(() => _on = !_on);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Tooltip(
        message: widget.tooltip ?? widget.label,
        waitDuration: const Duration(milliseconds: 800),
        child: RailChip(
          label: widget.label,
          icon: _on ? Icons.check : null,
          selected: _on,
          onTap: _busy ? null : _toggle,
        ),
      );
}

/// The deck's knob row: one cell per control with its name, a large knob
/// (drag up or down) and its value. Same contract as the window's slider
/// bank, so a sheet can show either.
/// One cell of the deck's control row: a fixed width, or a share of the
/// leftover width (never narrower than [minWidth]).
class _DeckCell {
  _DeckCell(this.child, {this.flex = 1, this.minWidth = 78, this.fixed});
  final Widget child;
  final int flex;
  final double minWidth;
  final double? fixed;

  /// The controls this cell shows.
  Set<String> keys = const {};
}

/// The deck's control row. Each parameter gets the control that fits it:
/// knobs for tone and character, faders for levels, a line on the live
/// meter for thresholds, a filter curve for cut frequencies, an XY pad for
/// rate × depth, dry/wet sliders for mixes, tap tempo for delay time and a
/// note strip or chips for choices. Same contract as the window's bank.
class _DeckKnobBank extends StatelessWidget {
  const _DeckKnobBank({
    required this.controls,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
    this.meters,
    this.highlight = const {},
  });

  /// Controls to mark (the command bar's preview of a change).
  final Set<String> highlight;

  final List<_ControlDefinition> controls;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final Future<void> Function(_ControlDefinition, double) onChangeEnd;
  final void Function(_ControlDefinition)? onToggle;

  /// Live input level, drawn behind threshold lines.
  final Stream<MeterSnapshot>? meters;

  static const _faders = {
    'amp_volume_db',
    'pedal_level_db',
    'cabinet_gain_db',
    'compressor_level_db',
    'gate_range_db',
    'dehiss_range_db',
    'demud_range_db',
    'eq_low_db',
    'eq_mid_db',
    'eq_high_db',
  };

  /// (shade above the line, what the shaded zone means)
  static const _thresholds = {
    'gate_threshold_db': (false, 'MUTED BELOW THE LINE'),
    'dehiss_threshold_db': (false, 'HISS CUT BELOW THE LINE'),
    'compressor_threshold_db': (true, 'SQUEEZED ABOVE THE LINE'),
  };

  static const _filters = {
    'cabinet_low_cut_hz': _FilterKind.highPass,
    'amp_tight_hz': _FilterKind.highPass,
    'cabinet_high_cut_hz': _FilterKind.lowPass,
    'demud_frequency_hz': _FilterKind.dip,
  };

  bool _toggles(_ControlDefinition c) =>
      onToggle != null &&
      ((c.keyName.startsWith('cabinet_') && c.keyName.endsWith('_cut_hz')) ||
          c.keyName == 'amp_tight_hz');

  double _value(_ControlDefinition c) => values[c.keyName] ?? c.minimum;
  void _end(_ControlDefinition c, double v) => unawaited(onChangeEnd(c, v));

  _ControlDefinition? _find(String key) =>
      controls.where((c) => c.keyName == key).firstOrNull;

  List<_DeckCell> _cells() {
    final cells = <_DeckCell>[];
    final used = <String>{};
    // Each iteration adds at most one cell; it shows the keys it used.
    var mark = 0;
    var had = <String>{};
    void settle() {
      if (cells.length > mark) cells[mark].keys = used.difference(had);
      mark = cells.length;
      had = used.toSet();
    }

    for (final c in controls) {
      settle();
      final key = c.keyName;
      if (used.contains(key)) continue;
      used.add(key);

      // Rate and depth of the same effect: one XY pad.
      final depth = key.endsWith('_rate_hz')
          ? _find(key.replaceFirst('_rate_hz', '_depth'))
          : null;
      if (depth != null) {
        used.add(depth.keyName);
        cells.add(_DeckCell(
            _DeckXYPad(
                key: ValueKey('deck-cell-$key'),
                x: c,
                y: depth,
                values: values,
                onChanged: onChanged,
                onChangeEnd: _end),
            flex: 3,
            minWidth: 220));
        continue;
      }

      final threshold = _thresholds[key];
      if (threshold != null) {
        cells.add(_DeckCell(
            _DeckThresholdMeter(
              key: ValueKey('deck-cell-$key'),
              definition: c,
              value: _value(c),
              onChanged: (v) => onChanged(c, v),
              onChangeEnd: (v) => _end(c, v),
              meters: meters,
              shadeAbove: threshold.$1,
              zoneLabel: threshold.$2,
            ),
            flex: 3,
            minWidth: 200));
        continue;
      }

      if (_filters.containsKey(key)) {
        // Every cut frequency on the panel shares one curve.
        final handles = <_FilterHandle>[];
        for (final f in controls) {
          final kind = _filters[f.keyName];
          if (kind == null) continue;
          used.add(f.keyName);
          final dipDepth =
              kind == _FilterKind.dip ? _find('demud_range_db') : null;
          if (dipDepth != null) used.add(dipDepth.keyName);
          handles.add(_FilterHandle(kind, f, depth: dipDepth));
        }
        cells.add(_DeckCell(
            _DeckFilterCurve(
              key: const ValueKey('deck-cell-filters'),
              handles: handles,
              values: values,
              onChanged: onChanged,
              onChangeEnd: _end,
              onToggle: controls.any(_toggles) ? onToggle : null,
            ),
            flex: 4,
            minWidth: 260));
        continue;
      }

      if (key == 'delay_time_ms') {
        cells.add(_DeckCell(
            _DeckTapTime(
                key: ValueKey('deck-cell-$key'),
                definition: c,
                value: _value(c),
                onChanged: (v) => onChanged(c, v),
                onChangeEnd: (v) => _end(c, v)),
            flex: 3,
            minWidth: 260));
        continue;
      }

      if (c.labels != null) {
        final piano = c.labels!.length == 12;
        cells.add(_DeckCell(
            _DeckChoice(
                key: ValueKey('deck-cell-$key'),
                definition: c,
                value: _value(c),
                onChangeEnd: (v) {
                  onChanged(c, v);
                  _end(c, v);
                }),
            flex: piano ? 3 : 2,
            minWidth: piano ? 220 : 160));
        continue;
      }

      if (key.endsWith('_mix') || key.endsWith('_duck')) {
        // All the blends of a pedal stack in one cell.
        final blends = [
          for (final b in controls)
            if (b.keyName.endsWith('_mix') || b.keyName.endsWith('_duck')) b
        ];
        used.addAll(blends.map((b) => b.keyName));
        cells.add(_DeckCell(
            _DeckBlendStack(
                key: const ValueKey('deck-cell-blends'),
                controls: blends,
                values: values,
                onChanged: onChanged,
                onChangeEnd: _end),
            flex: 2,
            minWidth: 180));
        continue;
      }

      if (_faders.contains(key)) {
        cells.add(_DeckCell(
            _DeckFader(
                key: ValueKey('deck-cell-$key'),
                definition: c,
                value: _value(c),
                onChanged: (v) => onChanged(c, v),
                onChangeEnd: (v) => _end(c, v)),
            fixed: 76));
        continue;
      }

      cells.add(_DeckCell(_DeckKnobCell(
        key: ValueKey('deck-knob-$key'),
        definition: c,
        value: _value(c),
        onChanged: (v) => onChanged(c, v),
        onChangeEnd: (v) => _end(c, v),
        onToggle: _toggles(c) ? () => onToggle!(c) : null,
      )));
    }
    settle();
    if (highlight.isEmpty) return cells;
    return [
      for (final cell in cells)
        if (cell.keys.any(highlight.contains))
          (_DeckCell(
            DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Aero.c.accent, width: 2),
              ),
              child: cell.child,
            ),
            flex: cell.flex,
            minWidth: cell.minWidth,
            fixed: cell.fixed,
          )..keys = cell.keys)
        else
          cell,
    ];
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const gap = 6.0;
        final cells = _cells();
        final needed = cells.fold<double>(
                0, (sum, cell) => sum + (cell.fixed ?? cell.minWidth)) +
            gap * (cells.length - 1);
        if (cells.every((cell) => cell.fixed != null) &&
            needed <= box.maxWidth) {
          // Only faders (a graphic EQ): give them room, centred like a
          // mixer, instead of bunching them at the left.
          final width = math.min(
              140.0, (box.maxWidth - gap * (cells.length - 1)) / cells.length);
          return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cells.length; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  SizedBox(width: width, child: cells[i].child),
                ],
              ]);
        }
        if (needed <= box.maxWidth) {
          return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < cells.length; i++) ...[
              if (i > 0) const SizedBox(width: gap),
              if (cells[i].fixed != null)
                SizedBox(width: cells[i].fixed, child: cells[i].child)
              else
                Expanded(flex: cells[i].flex, child: cells[i].child),
            ],
          ]);
        }
        // Too many for the width (the 6-band EQ): fixed cells that scroll.
        return ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: cells.length,
          separatorBuilder: (_, __) => const SizedBox(width: gap),
          itemBuilder: (_, i) => SizedBox(
              width: cells[i].fixed ?? cells[i].minWidth,
              child: cells[i].child),
        );
      });
}

class _DeckKnobCell extends StatefulWidget {
  const _DeckKnobCell({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
    super.key,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback? onToggle;

  @override
  State<_DeckKnobCell> createState() => _DeckKnobCellState();
}

class _DeckKnobCellState extends State<_DeckKnobCell> {
  double? _dragValue;

  _ControlDefinition get _d => widget.definition;
  double get _lo => _d.sliderValue(_d.minimum);
  double get _hi => _d.sliderValue(_d.maximum);

  double _snap(double slider) {
    final steps = _d.divisions;
    if (steps <= 0) return slider;
    final step = (_hi - _lo) / steps;
    return _lo + ((slider - _lo) / step).round() * step;
  }

  void _drag(double dy, double travel) {
    final from = _dragValue ?? _d.sliderValue(widget.value);
    final next = (from - dy / travel * (_hi - _lo)).clamp(_lo, _hi);
    setState(() => _dragValue = next.toDouble());
    widget.onChanged(_d.actualValue(_snap(next.toDouble())));
  }

  void _end() {
    final value = _dragValue;
    setState(() => _dragValue = null);
    if (value != null) widget.onChangeEnd(_d.actualValue(_snap(value)));
  }

  @override
  Widget build(BuildContext context) {
    final off = widget.onToggle != null && widget.value == 0;
    final slider = _dragValue ?? _d.sliderValue(widget.value);
    final position = off ? 0.0 : ((slider - _lo) / (_hi - _lo)).clamp(0.0, 1.0);
    final text = off ? 'OFF' : _d.format(_d.actualValue(_snap(slider)));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      decoration: BoxDecoration(
        color: Aero.c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final toggleRoom = widget.onToggle != null ? 22.0 : 0.0;
        final size = math
            .min(box.maxWidth - 8, box.maxHeight - 48 - toggleRoom)
            .clamp(20.0, 96.0)
            .toDouble();
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_d.label,
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .5,
                      color: Aero.c.inkSoft)),
            ),
            const SizedBox(height: 4),
            Tooltip(
              message: '${_d.label}: drag up or down',
              waitDuration: const Duration(milliseconds: 800),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpDown,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (d) => _drag(d.delta.dy, 160),
                  onVerticalDragEnd: (_) => _end(),
                  onVerticalDragCancel: _end,
                  child: Opacity(
                    opacity: off ? .45 : 1,
                    child: _KnobFace(size: size, position: position),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w900)),
            ),
            if (widget.onToggle != null)
              SizedBox(
                height: 22,
                child: TextButton(
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 22),
                      textStyle: const TextStyle(
                          fontSize: 9, fontWeight: FontWeight.w900)),
                  onPressed: widget.onToggle,
                  child: Text(off ? 'TURN ON' : 'TURN OFF'),
                ),
              ),
          ],
        );
      }),
    );
  }
}

/// A chrome knob drawn at [size] with its pointer at [position] (0–1).
class _KnobFace extends StatelessWidget {
  const _KnobFace({required this.size, required this.position});

  final double size;
  final double position;

  @override
  Widget build(BuildContext context) => AeroKnob(
      position: position,
      builder: (context, position, lift) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Aero.c.knobRim, width: 2),
          gradient: RadialGradient(
            center: Alignment(-.3, -.45),
            colors: Aero.c.knob,
          ),
          boxShadow: _knobShadow(lift),
        ),
        child: Transform.rotate(
          angle: -2.25 + position * 4.5,
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              margin: EdgeInsets.only(top: size * .06),
              width: size > 50 ? 5 : 3,
              height: size * .28,
              decoration: BoxDecoration(
                color: Aero.c.ink,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ));
}
