part of 'main.dart';

// (PointerScrollEvent comes from gestures; main.dart imports it.)

// The pedalboard: effect pedals as squares on the left, the NAM rig (drive
// capture, amp capture, cab IR) as a column on the right. A preset starts
// empty with one "Add a NAM or effect" button.

/// What can be selected on the board; its controls show in the deck below.
/// Keys: `effect:<name>`, `pre`, `amp`, `cab`, `looper`.
typedef BoardItem = String;

String effectItem(EffectKind effect) => 'effect:${effect.name}';

EffectKind? effectOfItem(BoardItem item) => item.startsWith('effect:')
    ? EffectKind.values.asNameMap()[item.substring(7)]
    : null;

/// Pedal sizes the S / M / L buttons (and Ctrl+scroll) step through.
const pedalSizes = [96.0, 128.0, 160.0];

/// Effects in the order they run.
const _effectOrder = [
  EffectKind.gate,
  EffectKind.dehiss,
  EffectKind.demud,
  EffectKind.compressor,
  EffectKind.octaver,
  EffectKind.harmonizer,
  EffectKind.eq,
  EffectKind.chorus,
  EffectKind.flanger,
  EffectKind.tremolo,
  EffectKind.delay,
  EffectKind.reverb,
];

extension BoardEffects on EngineSnapshot {
  OptionalPedal pedalOf(EffectKind effect) =>
      OptionalPedal.values.firstWhere((pedal) => pedal.effect == effect);

  /// Effects on the board, in signal order.
  List<EffectKind> get boardEffects => [
        for (final e in _effectOrder)
          if (pedalVisible(pedalOf(e))) e
      ];

  bool get boardEmpty =>
      boardEffects.isEmpty &&
      !looperVisible &&
      preModel == null &&
      model == null &&
      cabinetIr == null;
}

bool _isUtility(EffectKind effect) =>
    effect == EffectKind.gate ||
    effect == EffectKind.dehiss ||
    effect == EffectKind.demud ||
    effect == EffectKind.compressor;

class SplitPedalboard extends StatelessWidget {
  const SplitPedalboard({
    required this.snapshot,
    required this.selected,
    required this.pedalSize,
    required this.onSelect,
    required this.onEffectToggle,
    required this.onSlotToggle,
    required this.onCabinetToggle,
    required this.onAdd,
    required this.onAddNam,
    required this.onPedalSize,
    this.onControlChanged,
    super.key,
  });

  /// Knobs on the drive and amp slabs; none when null.
  final Future<void> Function(String key, double value)? onControlChanged;

  final EngineSnapshot snapshot;
  final BoardItem? selected;
  final double pedalSize;
  final ValueChanged<BoardItem> onSelect;
  final Future<void> Function(EffectKind, bool) onEffectToggle;
  final Future<void> Function(ModelSlot, bool) onSlotToggle;
  final Future<void> Function(bool bypassed) onCabinetToggle;
  final VoidCallback onAdd;
  final ValueChanged<ToneTarget> onAddNam;
  final ValueChanged<double> onPedalSize;

  /// Ctrl + scroll over the board steps the pedal size.
  void _scrollSize(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        !HardwareKeyboard.instance.isControlPressed) {
      return;
    }
    final index = pedalSizes.indexOf(pedalSize);
    final next = (index + (event.scrollDelta.dy < 0 ? 1 : -1))
        .clamp(0, pedalSizes.length - 1);
    if (next != index) onPedalSize(pedalSizes[next]);
  }

  @override
  Widget build(BuildContext context) {
    final disabled = !snapshot.connected;
    return Listener(
      onPointerSignal: _scrollSize,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xee0d3265), Color(0xee08204b), Color(0xee12508d)],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xff9deaff), width: 1.4),
            boxShadow: const [
              BoxShadow(color: Color(0x6628baff), blurRadius: 18)
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 7, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  const Icon(Icons.cable, size: 14, color: LostChrome.lime),
                  const SizedBox(width: 5),
                  const Text('SIGNAL PATH',
                      style: TextStyle(
                          color: LostChrome.ice,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                          fontSize: 11)),
                  const SizedBox(width: 8),
                  if (snapshot.cabinetEnabled &&
                      (snapshot.preIncludesCab || snapshot.ampIncludesCab))
                    Flexible(
                      child: _CabDoubleFilterWarning(
                        enabled: snapshot.connected,
                        onTap: () => onCabinetToggle(true),
                      ),
                    ),
                  const Spacer(),
                  if (!snapshot.boardEmpty) _sizeButtons(),
                ]),
                const SizedBox(height: 6),
                Expanded(
                  child: snapshot.boardEmpty
                      ? _EmptyBoard(disabled: disabled, onAdd: onAdd)
                      : LayoutBuilder(builder: (context, box) {
                          final namWidth =
                              (box.maxWidth * .32).clamp(220.0, 420.0);
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: _effects(disabled)),
                              Container(
                                width: 1,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                color: const Color(0xff3f7fb8),
                              ),
                              SizedBox(
                                  width: namWidth, child: _namRig(disabled)),
                            ],
                          );
                        }),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sizeButtons() => Row(mainAxisSize: MainAxisSize.min, children: [
        const Text('PEDAL SIZE ',
            style: TextStyle(color: Color(0xff9ed9ff), fontSize: 10)),
        for (final (label, size) in [
          ('S', pedalSizes[0]),
          ('M', pedalSizes[1]),
          ('L', pedalSizes[2])
        ])
          Padding(
            padding: const EdgeInsets.only(left: 3),
            child: InkWell(
              key: ValueKey('pedal-size-$label'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => onPedalSize(size),
              child: Container(
                width: 22,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: pedalSize == size ? LostChrome.lime : null,
                  borderRadius: BorderRadius.circular(6),
                  border:
                      Border.all(color: LostChrome.ice.withValues(alpha: .6)),
                ),
                child: Text(label,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: pedalSize == size
                            ? LostChrome.navy
                            : LostChrome.ice)),
              ),
            ),
          ),
      ]);

  Widget _effects(bool disabled) => LayoutBuilder(builder: (context, box) {
        // Square pedals that wrap into rows; never taller than the board.
        final size = math.min(pedalSize, math.max(72.0, box.maxHeight - 4));
        final effects = snapshot.boardEffects;
        return SingleChildScrollView(
          child: Wrap(spacing: 10, runSpacing: 10, children: [
            for (final effect in effects)
              _SquarePedal(
                key: ValueKey('board-${effectItem(effect)}'),
                size: size,
                label: effect.label,
                kind: _isUtility(effect) ? 'UTILITY' : 'EFFECT',
                color: _isUtility(effect)
                    ? PedalCategory.utility.color
                    : PedalCategory.effect.color,
                icon: effect.icon,
                active: snapshot.effectEnabled(effect),
                selected: selected == effectItem(effect),
                disabled: disabled,
                onTap: () => onSelect(effectItem(effect)),
                onFootswitch: () =>
                    onEffectToggle(effect, snapshot.effectEnabled(effect)),
              ),
            if (snapshot.looperVisible)
              _SquarePedal(
                key: const ValueKey('board-looper'),
                size: size,
                label: 'LOOPER',
                kind: snapshot.looperMode.toUpperCase(),
                color: PedalCategory.looper.color,
                icon: Icons.loop,
                active: snapshot.looperMode != 'stopped',
                selected: selected == 'looper',
                disabled: disabled,
                onTap: () => onSelect('looper'),
                onFootswitch: () => onSelect('looper'),
              ),
            _AddSquare(
              key: const ValueKey('board-add-effect'),
              size: size,
              label: effects.isEmpty ? 'ADD AN EFFECT' : 'EFFECT',
              disabled: disabled,
              onTap: onAdd,
            ),
          ]),
        );
      });

  Widget _namRig(bool disabled) {
    String? short(String? path) =>
        path?.split('/').last.replaceAll(RegExp(r'\.(nam|wav)$'), '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('NAM RIG',
            style: TextStyle(
                color: Color(0xff9ed9ff),
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2)),
        const SizedBox(height: 6),
        Expanded(
          flex: 2,
          child: _NamSlab(
            key: const ValueKey('board-pre'),
            kind: 'DRIVE',
            name: short(snapshot.preModel),
            addLabel: 'ADD A DRIVE CAPTURE',
            active: !snapshot.preBypassed,
            selected: selected == 'pre',
            disabled: disabled,
            onTap: () => onSelect('pre'),
            knobs: [
              ('pedal_drive_db', 'DRIVE', -24, 24, snapshot.pedalDriveDb),
              ('pedal_mix', 'MIX', 0, 1, snapshot.pedalMix),
              ('pedal_level_db', 'LEVEL', -24, 24, snapshot.pedalLevelDb),
            ],
            onControlChanged: onControlChanged,
            onAdd: () => onAddNam(ToneTarget.pre),
            onFootswitch: () =>
                onSlotToggle(ModelSlot.pre, !snapshot.preBypassed),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 3,
          child: _NamSlab(
            key: const ValueKey('board-amp'),
            kind: 'AMP',
            name: short(snapshot.model),
            addLabel: 'ADD AN AMP CAPTURE',
            active: !snapshot.ampBypassed,
            selected: selected == 'amp',
            disabled: disabled,
            big: true,
            onTap: () => onSelect('amp'),
            knobs: [
              ('amp_bass_db', 'BASS', -12, 12, snapshot.ampBassDb),
              ('amp_mid_db', 'MID', -12, 12, snapshot.ampMidDb),
              ('amp_treble_db', 'TREBLE', -12, 12, snapshot.ampTrebleDb),
              ('amp_volume_db', 'VOL', -24, 24, snapshot.ampVolumeDb),
            ],
            onControlChanged: onControlChanged,
            onAdd: () => onAddNam(ToneTarget.amp),
            onFootswitch: () =>
                onSlotToggle(ModelSlot.amp, !snapshot.ampBypassed),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          flex: 2,
          child: _NamSlab(
            key: const ValueKey('board-cab'),
            kind: 'CAB IR',
            name: snapshot.cabinetIr == null
                ? null
                : cabinetDisplayName(
                    snapshot.cabinetIr, snapshot.cabinetFolder),
            addLabel: 'ADD A CAB IR',
            active: snapshot.cabinetEnabled,
            selected: selected == 'cab',
            disabled: disabled,
            onTap: () => onSelect('cab'),
            knobs: [
              ('cabinet_gain_db', 'LEVEL', -24, 12, snapshot.cabinetGainDb),
            ],
            onControlChanged: onControlChanged,
            onAdd: () => onAddNam(ToneTarget.cabinet),
            onFootswitch: () => onCabinetToggle(snapshot.cabinetEnabled),
          ),
        ),
      ],
    );
  }
}

class _EmptyBoard extends StatelessWidget {
  const _EmptyBoard({required this.disabled, required this.onAdd});

  final bool disabled;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    Widget zone(String title, String hint) => Expanded(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xff3f7fb8)),
            ),
            alignment: Alignment.center,
            padding: const EdgeInsets.all(8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(title,
                  style: const TextStyle(
                      color: Color(0xff6f9fcc),
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2)),
              const SizedBox(height: 4),
              Text(hint,
                  textAlign: TextAlign.center,
                  style:
                      const TextStyle(color: Color(0xff6f9fcc), fontSize: 12)),
            ]),
          ),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      zone('EFFECTS', 'Effect pedals appear here'),
      const SizedBox(width: 14),
      SizedBox(
        width: 220,
        child: Material(
          color: const Color(0x14c9ff68),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: const BorderSide(color: LostChrome.lime, width: 2)),
          child: InkWell(
            key: const ValueKey('board-add-first'),
            borderRadius: BorderRadius.circular(22),
            onTap: disabled ? null : onAdd,
            child: LayoutBuilder(builder: (context, box) {
              final compact = box.maxHeight < 150;
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: compact ? 36 : 64,
                    height: compact ? 36 : 64,
                    decoration: const BoxDecoration(
                        color: LostChrome.lime, shape: BoxShape.circle),
                    child: Icon(Icons.add,
                        size: compact ? 26 : 44, color: LostChrome.navy),
                  ),
                  SizedBox(height: compact ? 6 : 12),
                  const Text('Add a NAM or effect',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
                ],
              );
            }),
          ),
        ),
      ),
      const SizedBox(width: 14),
      zone('NAM RIG', 'Drive, amp and cab captures appear here'),
    ]);
  }
}

class _SquarePedal extends StatelessWidget {
  const _SquarePedal({
    required this.size,
    required this.label,
    required this.kind,
    required this.color,
    required this.icon,
    required this.active,
    required this.selected,
    required this.disabled,
    required this.onTap,
    required this.onFootswitch,
    super.key,
  });

  final double size;
  final String label;
  final String kind;
  final Color color;
  final IconData icon;
  final bool active;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;
  final VoidCallback onFootswitch;

  @override
  Widget build(BuildContext context) {
    final small = size < 110;
    final face = active ? color : const Color(0xff123968);
    return SizedBox.square(
      dimension: size,
      child: Opacity(
        opacity: disabled ? .5 : 1,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: disabled ? null : onTap,
            child: Container(
              padding: EdgeInsets.all(small ? 7 : 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    face,
                    Color.lerp(face, const Color(0xff071735), .55)!
                  ],
                ),
                border: Border.all(
                    color: selected ? LostChrome.lime : const Color(0xffbff3ff),
                    width: selected ? 3 : 1.4),
                boxShadow: selected
                    ? const [
                        BoxShadow(color: Color(0x88c9ff68), blurRadius: 16)
                      ]
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(kind,
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: TextStyle(
                              fontSize: small ? 7 : 9,
                              fontWeight: FontWeight.w900,
                              letterSpacing: .8)),
                    ),
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: active
                              ? LostChrome.lime
                              : const Color(0xff31507a)),
                    ),
                  ]),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (!small) Icon(icon, size: size * .2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(label,
                              style: TextStyle(
                                  fontSize: small ? 14 : 18,
                                  fontWeight: FontWeight.w900)),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: small ? 22 : 28,
                    child: Material(
                      color: const Color(0xffe7fbff),
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: disabled ? null : onFootswitch,
                        child: Center(
                          child: Text(active ? 'ON' : 'OFF',
                              style: const TextStyle(
                                  color: Color(0xff16447f),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900)),
                        ),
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
  }
}

class _AddSquare extends StatelessWidget {
  const _AddSquare({
    required this.size,
    required this.label,
    required this.disabled,
    required this.onTap,
    super.key,
  });

  final double size;
  final String label;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: _DashedButton(
          label: label,
          disabled: disabled,
          onTap: onTap,
        ),
      );
}

class _DashedButton extends StatelessWidget {
  const _DashedButton(
      {required this.label, required this.disabled, required this.onTap});

  final String label;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: disabled ? .5 : 1,
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: LostChrome.ice.withValues(alpha: .7)),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: disabled ? null : onTap,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.add, color: LostChrome.ice),
                    const SizedBox(width: 4),
                    Text(label,
                        style: const TextStyle(
                            color: LostChrome.ice,
                            fontSize: 11,
                            fontWeight: FontWeight.w900)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}

/// What a capture's file name shows on a rack unit's display: dashes as
/// spaces, upper case, without TONE3000's trailing number.
String lcdName(String name) => name
    .replaceAll(RegExp(r'[-_]+'), ' ')
    .replaceAll(RegExp(r'\s+\d{5,}$'), '')
    .trim()
    .toUpperCase();

/// A NAM slot drawn as a unit of studio rack gear: screwed ears, a small
/// display with the capture's name, knobs, and an LED that bypasses it.
class _NamSlab extends StatelessWidget {
  const _NamSlab({
    required this.kind,
    required this.name,
    required this.addLabel,
    required this.active,
    required this.selected,
    required this.disabled,
    required this.onTap,
    required this.onAdd,
    required this.onFootswitch,
    this.big = false,
    this.knobs = const [],
    this.onControlChanged,
    super.key,
  });

  final List<SlabKnob> knobs;
  final Future<void> Function(String key, double value)? onControlChanged;
  final String kind;

  /// Null: the slot is empty and shows its own "+".
  final String? name;
  final String addLabel;
  final bool active;
  final bool selected;
  final bool disabled;
  final bool big;
  final VoidCallback onTap;
  final VoidCallback onAdd;
  final VoidCallback onFootswitch;

  Widget _ear() => Container(
        width: 14,
        color: const Color(0x33a9eaff),
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i < 2; i++)
              Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(
                    color: LostChrome.ice, shape: BoxShape.circle),
              ),
          ],
        ),
      );

  Widget _led() => Tooltip(
        message: active ? 'Bypass' : 'Switch on',
        child: InkResponse(
          onTap: disabled ? null : onFootswitch,
          radius: 16,
          child: SizedBox(
            width: 28,
            height: 28,
            child: Center(
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? LostChrome.lime : const Color(0xff31507a),
                  border: Border.all(color: const Color(0x66effbff)),
                  boxShadow: active
                      ? const [BoxShadow(color: LostChrome.lime, blurRadius: 8)]
                      : null,
                ),
              ),
            ),
          ),
        ),
      );

  Widget _label() => Text(kind,
      maxLines: 1,
      style: const TextStyle(
          fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 1));

  @override
  Widget build(BuildContext context) {
    final loaded = name;
    if (loaded == null) {
      return _DashedButton(label: addLabel, disabled: disabled, onTap: onAdd);
    }
    final hasKnobs = knobs.isNotEmpty && onControlChanged != null;
    // Knobs spread across the unit; on a narrow one they shrink to fit.
    Widget knobRow(double size) => hasKnobs
        ? LayoutBuilder(builder: (context, box) {
            final natural = knobs.length * (math.max(size, 40) + 8);
            final row = _SlabKnobs(
                knobs: knobs,
                size: size,
                spread: natural <= box.maxWidth,
                onChanged: onControlChanged!);
            return natural <= box.maxWidth
                ? row
                : FittedBox(fit: BoxFit.scaleDown, child: row);
          })
        : const SizedBox.shrink();
    return Opacity(
      opacity: disabled ? .5 : 1,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: disabled ? null : onTap,
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: active
                    ? const [Color(0xff1c3f73), Color(0xff0d2450)]
                    : const [Color(0xff142c52), Color(0xff0a1a3a)],
              ),
              border: Border.all(
                  color: selected ? LostChrome.lime : const Color(0xffbff3ff),
                  width: selected ? 3 : 1.4),
              boxShadow: selected
                  ? const [BoxShadow(color: Color(0x88c9ff68), blurRadius: 14)]
                  : null,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _ear(),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: LayoutBuilder(builder: (context, box) {
                      // Knob label and gap under each knob.
                      const under = 15.0;
                      // Tall units put the display on top and the knobs in
                      // a row below; short ones put the display on the left.
                      final tall = box.maxHeight >= 104;
                      final count = math.max(knobs.length, 1);
                      if (tall) {
                        final size = math
                            .min(box.maxHeight - 28 - 6 - under,
                                (box.maxWidth - 10 * count) / count)
                            .clamp(18.0, 64.0);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(children: [
                              _label(),
                              const SizedBox(width: 8),
                              Expanded(child: _CaptureLcd(name: loaded)),
                              _led(),
                            ]),
                            const SizedBox(height: 6),
                            Expanded(child: Center(child: knobRow(size))),
                          ],
                        );
                      }
                      final display =
                          math.min(150.0, box.maxWidth * (hasKnobs ? .4 : 1));
                      final size = math
                          .min(box.maxHeight - under,
                              (box.maxWidth - display - 36 - 8 * count) / count)
                          .clamp(18.0, 56.0);
                      return Row(children: [
                        SizedBox(
                          width: hasKnobs ? display : null,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _label(),
                              const SizedBox(height: 3),
                              _CaptureLcd(name: loaded),
                            ],
                          ),
                        ),
                        if (hasKnobs)
                          Expanded(child: Center(child: knobRow(size)))
                        else
                          const Spacer(),
                        _led(),
                      ]);
                    }),
                  ),
                ),
                _ear(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A rack unit's display: one line that slides across to show the rest of
/// a long name while the pointer is over it; it can also be scrolled.
class _CaptureLcd extends StatefulWidget {
  const _CaptureLcd({required this.name});

  final String name;

  @override
  State<_CaptureLcd> createState() => _CaptureLcdState();
}

class _CaptureLcdState extends State<_CaptureLcd> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _slide(bool toEnd) {
    if (!_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (end <= 0) return;
    final target = toEnd ? end : 0.0;
    final distance = (target - _scroll.offset).abs();
    _scroll.animateTo(target,
        duration:
            Duration(milliseconds: (distance * (toEnd ? 28 : 6)).round() + 1),
        curve: Curves.linear);
  }

  @override
  Widget build(BuildContext context) => Tooltip(
        message: widget.name,
        waitDuration: const Duration(milliseconds: 800),
        child: MouseRegion(
          onEnter: (_) => _slide(true),
          onExit: (_) => _slide(false),
          child: Container(
            height: 22,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: const Color(0xff021022),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: const Color(0xff0a3a6a)),
            ),
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: Text(lcdName(widget.name),
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                      fontFamily: 'monospace',
                      fontFamilyFallback: ['Courier New', 'Courier'],
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: .4,
                      color: Color(0xff8dfcff))),
            ),
          ),
        ),
      );
}

/// A bar to drag: between the board and the deck (horizontal) or between
/// the controls and the fish tank (vertical). Snaps to ¼, ½ and ¾ on the
/// way past; double-click resets.
class GrabBar extends StatefulWidget {
  const GrabBar({
    required this.vertical,
    required this.fraction,
    required this.extent,
    required this.onChanged,
    required this.onEnd,
    required this.onReset,
    this.min = .3,
    this.max = .8,
    super.key,
  });

  /// True: a vertical bar dragged sideways.
  final bool vertical;

  /// Where the bar sits, as a share of [extent] pixels.
  final double fraction;
  final double extent;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final VoidCallback onEnd;
  final VoidCallback onReset;

  @override
  State<GrabBar> createState() => _GrabBarState();
}

class _GrabBarState extends State<GrabBar> {
  bool _hover = false;
  bool _dragging = false;
  double _from = 0;
  double _moved = 0;

  void _start() => setState(() {
        _dragging = true;
        _from = widget.fraction;
        _moved = 0;
      });

  // Follows the pointer from where the drag began; only the result snaps,
  // so the bar never sticks at a snap point.
  void _update(double delta) {
    _moved += delta;
    if (widget.extent <= 0) return;
    widget.onChanged(snapFraction(
        (_from + _moved / widget.extent).clamp(widget.min, widget.max)));
  }

  void _end() {
    setState(() => _dragging = false);
    widget.onEnd();
  }

  void _configure(DragGestureRecognizer r) => r
    ..dragStartBehavior = DragStartBehavior.down
    ..onStart = ((_) => _start())
    ..onUpdate = ((d) => _update(widget.vertical ? d.delta.dx : d.delta.dy))
    ..onEnd = ((_) => _end())
    ..onCancel = (() {
      if (_dragging) _end();
    });

  @override
  Widget build(BuildContext context) {
    final color = _hover || _dragging
        ? LostChrome.lime
        : LostChrome.ice.withValues(alpha: .55);
    final vertical = widget.vertical;
    return MouseRegion(
      cursor: vertical
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          // Claims the pointer as soon as it moves, before anything else
          // in the arena (double-click to reset still works on a click).
          if (vertical)
            HorizontalDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                    HorizontalDragGestureRecognizer>(
              HorizontalDragGestureRecognizer.new,
              _configure,
            )
          else
            VerticalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                VerticalDragGestureRecognizer>(
              VerticalDragGestureRecognizer.new,
              _configure,
            ),
          DoubleTapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
            DoubleTapGestureRecognizer.new,
            (r) => r.onDoubleTap = widget.onReset,
          ),
        },
        child: SizedBox(
          width: vertical ? 14 : double.infinity,
          height: vertical ? double.infinity : 14,
          child: Center(
            child: Container(
              width: vertical ? 6 : 90,
              height: vertical ? 70 : 6,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [fraction] snapped to ¼, ½ or ¾ when within a whisker of one.
double snapFraction(double fraction) {
  for (final snap in const [.25, .5, .75]) {
    if ((fraction - snap).abs() < .025) return snap;
  }
  return fraction;
}

/// One knob on a slab: control key, label, range and current value.
typedef SlabKnob = (
  String key,
  String label,
  double min,
  double max,
  double value
);

/// A row of knobs turned in place on the board; each drag sends the new
/// value when let go.
class _SlabKnobs extends StatefulWidget {
  const _SlabKnobs({
    required this.knobs,
    required this.size,
    required this.onChanged,
    this.spread = true,
  });

  final List<SlabKnob> knobs;
  final double size;
  final bool spread;
  final Future<void> Function(String key, double value) onChanged;

  @override
  State<_SlabKnobs> createState() => _SlabKnobsState();
}

class _SlabKnobsState extends State<_SlabKnobs> {
  final _values = <String, double>{};
  final _dragging = <String>{};

  double _value(SlabKnob knob) =>
      _dragging.contains(knob.$1) ? _values[knob.$1]! : knob.$5;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: widget.spread ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final knob in widget.knobs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: _ChromeKnob(
                label: knob.$2,
                tooltip:
                    '${knob.$2}: ${_value(knob).toStringAsFixed(1)} (drag up or down)',
                position: (_value(knob) - knob.$3) / (knob.$4 - knob.$3),
                size: widget.size,
                onDelta: (delta) => setState(() {
                  // A new drag starts from the engine's current value.
                  if (_dragging.add(knob.$1)) _values[knob.$1] = knob.$5;
                  final span = knob.$4 - knob.$3;
                  _values[knob.$1] =
                      ((_values[knob.$1] ?? knob.$5) + delta * span / 160)
                          .clamp(knob.$3, knob.$4)
                          .toDouble();
                }),
                onCommit: () {
                  final value = _values[knob.$1];
                  setState(() => _dragging.remove(knob.$1));
                  if (value != null)
                    unawaited(widget.onChanged(knob.$1, value));
                },
              ),
            ),
        ],
      );
}
