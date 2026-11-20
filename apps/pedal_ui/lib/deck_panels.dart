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
          color: const Color(0xff0a2350),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xff3f7fb8)),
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
                    Icon(rail.icon, size: 15, color: LostChrome.ice),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(rail.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13,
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
              color: const Color(0xff3f7fb8),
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
                color: on ? LostChrome.lime : LostChrome.ice)),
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
        color: selected ? LostChrome.lime : Colors.transparent,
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
                      ? LostChrome.lime
                      : LostChrome.ice
                          .withValues(alpha: onTap == null ? .3 : .8)),
            ),
            child: Row(children: [
              if (icon != null) ...[
                Icon(icon,
                    size: 13,
                    color: selected ? const Color(0xff082456) : LostChrome.ice),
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
                            ? const Color(0xff082456)
                            : LostChrome.ice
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
class _DeckKnobBank extends StatelessWidget {
  const _DeckKnobBank({
    required this.controls,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
  });

  final List<_ControlDefinition> controls;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final Future<void> Function(_ControlDefinition, double) onChangeEnd;
  final void Function(_ControlDefinition)? onToggle;

  static const _minCell = 78.0;

  bool _toggles(_ControlDefinition c) =>
      onToggle != null &&
      ((c.keyName.startsWith('cabinet_') && c.keyName.endsWith('_cut_hz')) ||
          c.keyName == 'amp_tight_hz');

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const gap = 6.0;
        final count = controls.length;
        final fits = count * (_minCell + gap) <= box.maxWidth + gap;
        final cellWidth =
            fits ? (box.maxWidth - gap * (count - 1)) / count : _minCell;
        Widget cell(_ControlDefinition c) => SizedBox(
              width: cellWidth,
              child: _DeckKnobCell(
                key: ValueKey('deck-knob-${c.keyName}'),
                definition: c,
                value: values[c.keyName] ?? c.minimum,
                onChanged: (v) => onChanged(c, v),
                onChangeEnd: (v) => onChangeEnd(c, v),
                onToggle: _toggles(c) ? () => onToggle!(c) : null,
              ),
            );
        if (fits) {
          return Row(children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: gap),
              cell(controls[i]),
            ],
          ]);
        }
        // Many controls (the 6-band EQ): fixed cells that scroll sideways.
        return ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: count,
          separatorBuilder: (_, __) => const SizedBox(width: gap),
          itemBuilder: (_, i) => cell(controls[i]),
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
        color: const Color(0xff0d2c5e),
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
                  style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .5,
                      color: LostChrome.ice)),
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
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0xffbff3ff), width: 2),
          gradient: const RadialGradient(
            center: Alignment(-.3, -.45),
            colors: [Color(0xff9bedff), Color(0xff2674c1), Color(0xff08285d)],
          ),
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
                color: LostChrome.pearl,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      );
}
