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
    this.view,
    this.patchMode = false,
    this.onNodeToggle,
    this.onNodeParam,
    this.onOpenPatchLab,
    this.onAdvanced,
    super.key,
  });

  /// What the graph document says is on the board; null until it is known
  /// (the pedals then come from [snapshot], as before).
  final BoardView? view;

  /// A custom patch is the rig: the board shows that document, and
  /// footswitches and knobs edit it through [onNodeToggle] / [onNodeParam].
  final bool patchMode;
  final ValueChanged<int>? onNodeToggle;
  final void Function(int nodeId, String key, double value)? onNodeParam;

  /// Opens the Patch Lab workspace (the PATCH LAB tile).
  final VoidCallback? onOpenPatchLab;

  /// Shows the ADVANCED toggle (off here); turns advanced mode on.
  final VoidCallback? onAdvanced;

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

  List<BoardPedalView> get _pedals =>
      view?.pedals ??
      [
        for (final effect in snapshot.boardEffects)
          BoardPedalView(
            nodeId: -1,
            effect: effect,
            enabled: snapshot.effectEnabled(effect),
            params: const {},
          ),
      ];

  bool get _empty => patchMode
      ? (view?.isEmpty ?? true)
      : snapshot.boardEmpty && _pedals.isEmpty;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 640;
    final disabled = !snapshot.connected;
    return Listener(
      onPointerSignal: _scrollSize,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: Aero.c.metalSheen ??
                LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Aero.c.surfaceAlt.withValues(alpha: .93 * Aero.panelOpacity),
                    Aero.c.surface.withValues(alpha: .93 * Aero.panelOpacity),
                    Aero.c.line.withValues(alpha: .93 * Aero.panelOpacity)
                  ],
                ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: Aero.c.chrome
                    ? Aero.c.lineStrong.withValues(alpha: .55)
                    : Aero.c.inkSoft.withValues(alpha: .35)),
            boxShadow: Aero.c.chrome
                ? Aero.c.metalShadow
                : [
                    BoxShadow(
                        color: Aero.c.accent.withAlpha(0x66), blurRadius: 18)
                  ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 7, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Icon(Icons.cable, size: 14, color: Aero.c.highlight),
                  const SizedBox(width: 5),
                  Text('SIGNAL PATH',
                      style: TextStyle(
                          fontFamily: AeroType.display, fontVariations: AeroType.black, 
                          color: Aero.c.inkSoft,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                          fontSize: 11)),
                  const SizedBox(width: 8),
                  if (!patchMode &&
                      snapshot.cabinetEnabled &&
                      (snapshot.preIncludesCab || snapshot.ampIncludesCab))
                    Flexible(
                      child: _CabDoubleFilterWarning(
                        enabled: snapshot.connected,
                        onTap: () => onCabinetToggle(true),
                      ),
                    ),
                  const Spacer(),
                  if (onAdvanced != null) ...[
                    AdvancedToggle(
                        value: false, onChanged: (_) => onAdvanced!()),
                    SizedBox(width: narrow ? 6 : 12),
                  ],
                  if (!_empty) _sizeButtons(narrow),
                ]),
                const SizedBox(height: 6),
                Expanded(
                  child: _empty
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
                                color: Aero.c.lineStrong,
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

  Widget _sizeButtons(bool narrow) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        // On a small screen the S/M/L buttons speak for themselves.
        if (!narrow)
          Text('PEDAL SIZE ',
              style: TextStyle(color: Aero.c.inkSoft, fontSize: 10)),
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
                  color: pedalSize == size ? Aero.c.highlight : null,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Aero.c.edge),
                ),
                child: Text(label,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: pedalSize == size
                            ? Aero.c.surface
                            : Aero.c.inkSoft)),
              ),
            ),
          ),
      ]);

  Widget _effects(bool disabled) => LayoutBuilder(
      builder: (context, box) => _effectsAt(
          // Square pedals; never taller than the board.
          math.min(pedalSize, math.max(72.0, box.maxHeight - 4)),
          disabled,
          box));

  Widget _effectsAt(double size, bool disabled, BoxConstraints box,
      {bool fitting = true}) {
    final pedals = _pedals;
        final items = <Widget>[
            for (final pedal in pedals) _pedalSquare(pedal, size, disabled),
            if (!patchMode && snapshot.looperVisible)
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
            if (view?.custom == true && onOpenPatchLab != null)
              _PatchLabTile(
                key: const ValueKey('board-patch-lab'),
                size: size,
                extras: view!.extras.length,
                splits: view!.splits,
                disabled: disabled,
                onTap: onOpenPatchLab!,
              ),
            _AddSquare(
              key: const ValueKey('board-add-effect'),
              size: size,
              label: pedals.isEmpty ? 'ADD AN EFFECT' : 'EFFECT',
              disabled: disabled,
              onTap: onAdd,
            ),
          ];
    // Pedals sit on a patch cable in signal order, from the input jack to
    // the NAM rig, over pedalboard slats. They run left to right in rows;
    // at the end of a row the cable turns down and back to the start of
    // the next, as it would on a real multi-row board.
    const jack = 30.0, gap = 18.0, runGap = 28.0, endRoom = 22.0, pad = 8.0;

    // When they nearly fit in one row, pedals shrink a little (not below
    // 70%, nor 76 px) rather than wrap.
    final room = box.maxWidth - jack - endRoom - (items.length - 1) * gap;
    final fitted = math.min(size, room / items.length);
    if (fitting &&
        fitted < size &&
        fitted >= math.max(76.0, size * .7) &&
        fitted <= box.maxHeight) {
      return _effectsAt(fitted, disabled, box, fitting: false);
    }

    (int, int, double) layout(double width) {
      final perRow =
          math.max(1, ((width - jack - endRoom + gap) / (size + gap)).floor());
      final rows = (items.length / perRow).ceil();
      return (perRow, rows, rows * size + (rows - 1) * runGap);
    }

    var width = box.maxWidth;
    var (perRow, rows, block) = layout(width);
    final scrolls = block + 2 * pad > box.maxHeight;
    if (scrolls) {
      // The scrollbar takes a strip on the left.
      width -= _LeftScrollArea.inset;
      (perRow, rows, block) = layout(width);
    }
    final height = math.max(block + 2 * pad, box.maxHeight);
    final top = (height - block) / 2;
    final centres = [
      for (var r = 0; r < rows; r++) top + r * (size + runGap) + size / 2
    ];
    final ends = [
      for (var r = 0; r < rows; r++)
        () {
          final n = math.min(perRow, items.length - r * perRow);
          return jack + n * size + (n - 1) * gap;
        }()
    ];
    final board = SizedBox(
      width: width,
      height: height,
      child: Stack(children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _BoardBedPainter(
                palette: Aero.c,
                rowCentres: centres,
                rowEnds: ends,
                pedal: size,
                runGap: runGap,
                jackX: jack * .42,
              ),
            ),
          ),
        ),
        for (final (i, item) in items.indexed)
          Positioned(
            left: jack + (i % perRow) * (size + gap),
            top: top + (i ~/ perRow) * (size + runGap),
            child: item,
          ),
      ]),
    );
    return scrolls ? _LeftScrollArea(child: board) : board;
  }

  Widget _pedalSquare(BoardPedalView pedal, double size, bool disabled) {
    final effect = pedal.effect;
    final utility = _isUtility(effect);
    final item = patchMode ? pedal.item : effectItem(effect);
    final active = patchMode ? pedal.enabled : snapshot.effectEnabled(effect);
    return _SquarePedal(
      key: pedal.number == null
          ? ValueKey('board-effect:${effect.name}')
          : ValueKey('board-node:${pedal.nodeId}'),
      size: size,
      label: effect.label,
      kind: utility ? 'UTILITY' : 'EFFECT',
      color: utility ? PedalCategory.utility.color : PedalCategory.effect.color,
      icon: effect.icon,
      active: active,
      selected: selected == item,
      disabled: disabled,
      badge: pedal.number == null ? null : '#${pedal.number}',
      tag: pedal.position,
      onTap: () => onSelect(item),
      onFootswitch: () => patchMode
          ? onNodeToggle?.call(pedal.nodeId)
          : onEffectToggle(effect, active),
    );
  }

  /// The rack column for a custom patch: one unit per drive, amp and
  /// cab node, in signal order.
  Widget _patchRack(bool disabled) {
    final units = view?.rack ?? const <BoardRackView>[];
    String? short(String? path) => path == null || path.isEmpty
        ? 'NO FILE'
        : path.split('/').last.replaceAll(RegExp(r'\.(nam|wav)$'), '');
    final seen = <RackKind>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('NAM RIG',
            style: TextStyle(
                fontFamily: AeroType.display, fontVariations: AeroType.black, 
                color: Aero.c.inkSoft,
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2)),
        const SizedBox(height: 6),
        for (final (i, unit) in units.indexed) ...[
          if (i > 0) const SizedBox(height: 8),
          Expanded(
            flex: unit.kind == RackKind.amp ? 3 : 2,
            child: _NamSlab(
              key: seen.add(unit.kind)
                  ? ValueKey(switch (unit.kind) {
                      RackKind.drive => 'board-pre',
                      RackKind.amp => 'board-amp',
                      RackKind.cab => 'board-cab',
                    })
                  : ValueKey('board-node:${unit.nodeId}'),
              kind: unit.label,
              name: short(unit.path),
              addLabel: '',
              active: unit.enabled,
              selected: selected == unit.item,
              disabled: disabled,
              big: unit.kind == RackKind.amp,
              onTap: () => onSelect(unit.item),
              knobs: _patchKnobs(unit),
              onControlChanged: onNodeParam == null
                  ? null
                  : (key, value) async => onNodeParam!(unit.nodeId, key, value),
              onAdd: () {},
              onFootswitch: () => onNodeToggle?.call(unit.nodeId),
            ),
          ),
        ],
      ],
    );
  }

  List<SlabKnob> _patchKnobs(BoardRackView unit) {
    double v(Map? m, String key, double fallback) =>
        (m?[key] as num?)?.toDouble() ?? fallback;
    switch (unit.kind) {
      case RackKind.amp:
        final m = unit.params['amp'] as Map?;
        return [
          ('bass_db', 'BASS', -12, 12, v(m, 'bass_db', 0)),
          ('mid_db', 'MID', -12, 12, v(m, 'mid_db', 0)),
          ('treble_db', 'TREBLE', -12, 12, v(m, 'treble_db', 0)),
          ('volume_db', 'VOL', -24, 24, v(m, 'volume_db', 0)),
        ];
      case RackKind.drive:
        final m = unit.params['drive'] as Map?;
        return [
          ('drive_db', 'DRIVE', -24, 24, v(m, 'drive_db', 0)),
          ('mix', 'MIX', 0, 1, v(m, 'mix', 1)),
          ('level_db', 'LEVEL', -24, 24, v(m, 'level_db', 0)),
        ];
      case RackKind.cab:
        return const [];
    }
  }

  Widget _namRig(bool disabled) {
    if (patchMode) return _patchRack(disabled);
    String? short(String? path) =>
        path?.split('/').last.replaceAll(RegExp(r'\.(nam|wav)$'), '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('NAM RIG',
            style: TextStyle(
                fontFamily: AeroType.display, fontVariations: AeroType.black, 
                color: Aero.c.inkSoft,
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
            foregroundDecoration: const _DashedOutline(16),
            alignment: Alignment.center,
            padding: const EdgeInsets.all(8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(title,
                  style: TextStyle(
                      color: Aero.c.inkMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2)),
              const SizedBox(height: 4),
              Text(hint,
                  textAlign: TextAlign.center,
                  style:
                      TextStyle(color: Aero.c.inkMuted, fontSize: 12)),
            ]),
          ),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      zone('EFFECTS', 'Effect pedals appear here'),
      const SizedBox(width: 14),
      SizedBox(
        width: 220,
        child: Material(
          color: Aero.c.highlight.withAlpha(0x14),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(color: Aero.c.highlight, width: 2)),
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
                    decoration: BoxDecoration(
                        color: Aero.c.highlight, shape: BoxShape.circle),
                    child: Icon(Icons.add,
                        size: compact ? 26 : 44, color: Aero.c.surface),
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
    this.badge,
    this.tag,
    super.key,
  });

  /// "#2" in the top-right corner when the board has several of this pedal.
  final String? badge;

  /// "AFTER AMP 1": where it sits, shown above the footswitch.
  final String? tag;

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
    final face = active ? color : Aero.c.surfaceHigh;
    final face0 = Opacity(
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
                colors: Aero.c.isLight
                    ? [
                        Color.lerp(face, Aero.c.surface, .55)!,
                        Color.lerp(face, Aero.c.surface, .85)!,
                      ]
                    : [face, Color.lerp(face, Aero.c.surface, .55)!],
              ),
              // Raised by a shadow, not an outline; the selected one rings.
              border: Border.all(
                  color: selected ? Aero.c.highlight : Aero.c.edge,
                  width: selected ? 2.5 : 1),
              boxShadow: selected
                  ? [
                      ...Aero.c.raise,
                      BoxShadow(
                          color: Aero.c.highlight.withAlpha(0x88),
                          blurRadius: 16)
                    ]
                  : Aero.c.raise,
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
                  AeroLed(
                    on: active,
                    color: Aero.c.highlight,
                    offColor: Aero.c.line,
                    size: 9,
                  ),
                ]),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (!small && tag == null) Icon(icon, size: size * .2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(label,
                            style: TextStyle(
                                fontFamily: AeroType.display, fontVariations: AeroType.black, 
                                fontSize: small ? 12 : 15,
                                fontWeight: FontWeight.w900)),
                      ),
                    ],
                  ),
                ),
                if (tag != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(tag!,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Aero.c.highlight,
                            fontSize: 9,
                            fontWeight: FontWeight.w900)),
                  ),
                SizedBox(
                  height: small ? 22 : 28,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: Aero.c.popGloss(BorderRadius.circular(8)),
                    child: Material(
                    color: Aero.c.pop.first,
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: Ink(
                      decoration: BoxDecoration(gradient: Aero.c.popSheen),
                      child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: disabled ? null : onFootswitch,
                      child: Center(
                        child: Text(active ? 'ON' : 'OFF',
                            style: TextStyle(
                                color: Aero.c.onPop,
                                fontSize: 10,
                                fontWeight: FontWeight.w900)),
                      ),
                    ),
                    ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // The whole pedal sinks under a tap or a stomp on its switch.
    final pressed = AeroPress(depth: .96, enabled: !disabled, child: face0);
    return SizedBox.square(
      dimension: size,
      child: badge == null
          ? pressed
          : Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(child: pressed),
              // On the top edge, left of the on/off light.
              Positioned(
                top: -7,
                right: 22,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                      color: Aero.c.highlight,
                      borderRadius: BorderRadius.circular(9)),
                  child: Text(badge!,
                      style: TextStyle(
                          color: Aero.c.surface,
                          fontSize: 10,
                          fontWeight: FontWeight.w900)),
                ),
              ),
            ]),
    );
  }
}

/// Stands for the parts of a patch the board can't draw (splits, mixers,
/// creative effects); opens Patch Lab.
class _PatchLabTile extends StatelessWidget {
  const _PatchLabTile({
    required this.size,
    required this.extras,
    required this.splits,
    required this.disabled,
    required this.onTap,
    super.key,
  });

  final double size;
  final int extras;
  final bool splits;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final small = size < 110;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        foregroundPainter: _DashedBorder(Aero.c.highlight),
        child: Material(
          color: Aero.c.highlight.withAlpha(0x14),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: disabled ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.hub_outlined,
                      size: small ? 20 : 30, color: Aero.c.highlight),
                  const SizedBox(height: 4),
                  Text('ADVANCED',
                      style: TextStyle(
                          color: Aero.c.highlight,
                          fontSize: 14,
                          fontWeight: FontWeight.w900)),
                  if (extras > 0)
                    Text('+$extras NODES',
                        style: TextStyle(
                            color: Aero.c.inkSoft,
                            fontSize: 10,
                            fontWeight: FontWeight.w800)),
                  if (splits)
                    Text('SPLIT',
                        style: TextStyle(
                            color: Aero.c.inkSoft,
                            fontSize: 10,
                            fontWeight: FontWeight.w800)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  const _DashedBorder(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size, const Radius.circular(16)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 12) {
        canvas.drawPath(
            metric.extractPath(d, math.min(d + 7, metric.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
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
  Widget build(BuildContext context) => AeroPress(
      enabled: !disabled,
      child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: const _DashedOutline(16),
      child: Opacity(
        opacity: disabled ? .5 : 1,
        // Filled, so the patch cable passes behind it rather than through.
        child: Material(
          color: Aero.c.surface.withValues(alpha: .92),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16)),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: disabled ? null : onTap,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.add, color: Aero.c.inkSoft),
                    const SizedBox(width: 4),
                    Text(label,
                        style: TextStyle(
                            color: Aero.c.inkSoft,
                            fontSize: 11,
                            fontWeight: FontWeight.w900)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      )));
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
        color: Aero.c.inkSoft.withAlpha(0x33),
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i < 2; i++)
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                    color: Aero.c.inkSoft, shape: BoxShape.circle),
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
              child: AeroLed(
                on: active,
                color: Aero.c.highlight,
                offColor: Aero.c.line,
                ring: Aero.c.ink.withAlpha(0x66),
                size: 12,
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
                    ? [Aero.c.surfaceHigh, Aero.c.surfaceAlt]
                    : [Aero.c.surfaceAlt, Aero.c.surface],
              ),
              border: Border.all(
                  color: selected ? Aero.c.highlight : Aero.c.edge,
                  width: selected ? 2.5 : 1),
              boxShadow: selected
                  ? [
                      ...Aero.c.raise,
                      BoxShadow(
                          color: Aero.c.highlight.withAlpha(0x88),
                          blurRadius: 14)
                    ]
                  : Aero.c.raise,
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
              color: Aero.c.screen,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: Aero.c.lineStrong),
            ),
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: Text(lcdName(widget.name),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                      fontFamily: AeroType.lcd,
                      fontFamilyFallback: const ['monospace'],
                      fontVariations: AeroType.lcdWeight,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .3,
                      color: Aero.c.onScreen,
                      // Backlit: the lit dots bloom a little on a dark screen.
                      shadows: [
                        if (!Aero.c.isLight)
                          Shadow(
                              color: Aero.c.onScreen.withValues(alpha: .6),
                              blurRadius: 5),
                      ])),
            ),
          ),
        ),
      );
}

/// A bar to drag, such as the one between the board and the deck. Snaps to ¼, ½ and ¾ on the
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
        ? Aero.c.highlight
        : Aero.c.inkSoft.withValues(alpha: .55);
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

/// A dashed rounded outline: an empty slot waiting to be filled.
class _DashedOutline extends Decoration {
  const _DashedOutline(this.radius);

  final double radius;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _DashedOutlinePainter(radius);
}

class _DashedOutlinePainter extends BoxPainter {
  _DashedOutlinePainter(this.radius);

  final double radius;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null) return;
    final rect = (offset & size).deflate(.75);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round
      ..color = Aero.c.inkMuted.withValues(alpha: .55);
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 9) {
        canvas.drawPath(metric.extractPath(d, math.min(d + 4.5, metric.length)), paint);
      }
    }
  }
}

/// The pedalboard itself, behind the pedals: faint slats like a real
/// board's rails, and the patch cable the pedals sit on, from an input
/// jack on the left, along each row, down and back to the start of the
/// next, and out to the NAM rig on the right.
class _BoardBedPainter extends CustomPainter {
  const _BoardBedPainter({
    required this.palette,
    required this.rowCentres,
    required this.rowEnds,
    required this.pedal,
    required this.runGap,
    required this.jackX,
  });

  final AeroPalette palette;

  /// The middle of each row of pedals, top to bottom.
  final List<double> rowCentres;

  /// Where each row's last pedal ends.
  final List<double> rowEnds;
  final double pedal;
  final double runGap;
  final double jackX;

  @override
  void paint(Canvas canvas, Size size) {
    if (rowCentres.isEmpty) return;
    // Slats, lined up with the first row.
    const pitch = 58.0, slat = 26.0;
    final face = Paint()
      ..color = palette.ink.withValues(alpha: palette.isLight ? .022 : .018);
    final shade = Paint()
      ..color = const Color(0xff000000)
          .withValues(alpha: palette.isLight ? .025 : .12);
    var top = rowCentres.first - slat / 2;
    while (top - pitch > 0) {
      top -= pitch;
    }
    for (var t = top; t + slat < size.height; t += pitch) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(0, t, size.width, slat),
              const Radius.circular(4)),
          face);
      canvas.drawRect(Rect.fromLTWH(4, t + slat, size.width - 8, 1.5), shade);
    }

    // The cable's route, with rounded bends.
    final r = math.min(10.0, runGap / 2 - 1);
    final end = Offset(size.width - 6, rowCentres.last);
    final route = Path()..moveTo(jackX, rowCentres.first);
    for (var i = 0; i < rowCentres.length - 1; i++) {
      final y = rowCentres[i];
      final turn = rowEnds[i] + 11;
      final under = y + pedal / 2 + runGap / 2;
      final next = rowCentres[i + 1];
      route
        ..lineTo(turn - r, y)
        ..quadraticBezierTo(turn, y, turn, y + r)
        ..lineTo(turn, under - r)
        ..quadraticBezierTo(turn, under, turn - r, under)
        ..lineTo(jackX + r, under)
        ..quadraticBezierTo(jackX, under, jackX, under + r)
        ..lineTo(jackX, next - r)
        ..quadraticBezierTo(jackX, next, jackX + r, next);
    }
    route.lineTo(end.dx, end.dy);

    canvas.drawPath(
        route.shift(const Offset(0, 2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = const Color(0xff000000)
              .withValues(alpha: palette.isLight ? .10 : .35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
    canvas.drawPath(
        route,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = palette.isLight ? palette.inkSoft : palette.surfaceHigh);
    canvas.drawPath(
        route.shift(const Offset(0, -1)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = palette.ink.withValues(alpha: palette.isLight ? .25 : .3));
    // The arrow into the NAM rig.
    canvas.drawPath(
        Path()
          ..moveTo(end.dx - 7, end.dy - 5)
          ..lineTo(end.dx, end.dy)
          ..lineTo(end.dx - 7, end.dy + 5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = palette.accent.withValues(alpha: .8));
    // The input jack: a chrome socket with its label.
    final from = Offset(jackX, rowCentres.first);
    canvas.drawCircle(
        from,
        7,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-.3, -.4),
            colors: palette.knob,
          ).createShader(Rect.fromCircle(center: from, radius: 7)));
    canvas.drawCircle(from, 2.6, Paint()..color = palette.well);
    final label = TextPainter(
      text: TextSpan(
          text: 'IN',
          style: TextStyle(
              fontFamily: AeroType.display,
              fontVariations: AeroType.black,
              fontSize: 8,
              letterSpacing: .8,
              color: palette.inkMuted)),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, from + Offset(-label.width / 2, -19));
  }

  @override
  bool shouldRepaint(covariant _BoardBedPainter old) =>
      old.palette != palette ||
      !listEquals(old.rowCentres, rowCentres) ||
      !listEquals(old.rowEnds, rowEnds) ||
      old.pedal != pedal ||
      old.runGap != runGap ||
      old.jackX != jackX;
}

/// A vertical scroll area whose scrollbar is always shown, on the left,
/// where the eye starts reading the board: when pedals run past the bottom
/// there is a visible track and thumb saying so (not a bar that appears
/// only on hover). The thumb can be dragged.
class _LeftScrollArea extends StatefulWidget {
  const _LeftScrollArea({required this.child});

  final Widget child;

  /// The strip the scrollbar takes on the left.
  static const inset = _LeftScrollAreaState._thickness + 8;

  @override
  State<_LeftScrollArea> createState() => _LeftScrollAreaState();
}

class _LeftScrollAreaState extends State<_LeftScrollArea> {
  final _controller = ScrollController();

  static const _thickness = 10.0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
        // A scrollbar sits on the trailing edge, so lay this one out
        // right-to-left to put it on the left, and the content back
        // left-to-right inside.
        textDirection: TextDirection.rtl,
        child: RawScrollbar(
          controller: _controller,
          thumbVisibility: true,
          trackVisibility: true,
          interactive: true,
          thickness: _thickness,
          radius: const Radius.circular(_thickness / 2),
          trackRadius: const Radius.circular(_thickness / 2),
          thumbColor: Aero.c.accent.withValues(alpha: .8),
          trackColor: Aero.c.ink.withValues(alpha: Aero.c.isLight ? .08 : .1),
          trackBorderColor: Colors.transparent,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ScrollConfiguration(
              // No second, hover-only bar from the platform.
              behavior:
                  ScrollConfiguration.of(context).copyWith(scrollbars: false),
              child: SingleChildScrollView(
                controller: _controller,
                padding: const EdgeInsets.only(left: _LeftScrollArea.inset),
                child: widget.child,
              ),
            ),
          ),
        ),
      );
}
