part of 'main.dart';

// Patch Lab's floating chrome: the node graph runs edge to edge over the
// app's backdrop, and everything else floats above it on tinted (never
// blurred) panels with an edge and a soft raise.

TextStyle _labTitle(double size, {Color? color, double spacing = 1.2}) =>
    TextStyle(
        fontFamily: AeroType.display,
        fontVariations: AeroType.black,
        fontWeight: FontWeight.w900,
        fontSize: size,
        letterSpacing: spacing,
        color: color ?? Aero.c.ink);

/// Small caps for section labels and captions.
TextStyle _labCaption({Color? color, double size = 9.5}) => TextStyle(
    fontSize: size,
    letterSpacing: 1.1,
    fontWeight: FontWeight.w600,
    color: color ?? Aero.c.inkMuted);

/// A floating panel: the palette's surface, tinted rather than solid so
/// the graph shows faintly through, with an edge and a soft shadow.
class _LabPanel extends StatelessWidget {
  const _LabPanel(
      {required this.child,
      this.radius = 18,
      this.padding = const EdgeInsets.all(6),
      super.key});

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = Aero.c;
    final alpha = math.min(.88, Aero.panelOpacity + .2);
    final sheen = c.metalSheen;
    final shape = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: shape,
        gradient: sheen != null
            ? LinearGradient(
                begin: sheen.begin,
                end: sheen.end,
                stops: sheen.stops,
                colors: [
                  for (final colour in sheen.colors)
                    colour.withValues(alpha: colour.a * alpha)
                ])
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                    c.surfaceAlt.withValues(alpha: alpha),
                    c.surface.withValues(alpha: alpha),
                  ]),
        border: Border.all(color: c.edge),
        boxShadow: [
          ...c.raise,
          c.isLight
              ? BoxShadow(
                  color: c.inkSoft.withValues(alpha: .12),
                  blurRadius: 26,
                  offset: const Offset(0, 10))
              : const BoxShadow(
                  color: Color(0x5c000000),
                  blurRadius: 30,
                  offset: Offset(0, 12)),
        ],
      ),
      // A faint lit top edge on dark glass.
      position: DecorationPosition.background,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: shape,
          gradient: c.chrome
              ? null
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.center,
                  colors: [
                      c.ink.withValues(alpha: .05),
                      c.ink.withValues(alpha: 0),
                    ]),
        ),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

enum _LabButtonKind { pop, ghost, icon, danger }

/// A pill in Patch Lab's chrome: a glossy pop pill for the main action,
/// quiet raised pills for the rest, round icon buttons, and a red-edged
/// pill for removing things.
class _LabButton extends StatelessWidget {
  const _LabButton(
      {this.label,
      this.icon,
      this.tooltip,
      this.onPressed,
      this.kind = _LabButtonKind.ghost,
      this.size = 32,
      super.key});

  final String? label;
  final IconData? icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final _LabButtonKind kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = Aero.c;
    final enabled = onPressed != null;
    final radius = BorderRadius.circular(size / 2);
    final foreground = !enabled
        ? c.inkFaint
        : switch (kind) {
            _LabButtonKind.pop => c.onPop,
            _LabButtonKind.danger => c.danger,
            _ => c.inkSoft,
          };
    final decoration = switch (kind) {
      _LabButtonKind.pop when enabled => BoxDecoration(
          borderRadius: radius,
          gradient: c.popSheen,
          boxShadow: [
            BoxShadow(
                color: c.accent.withValues(alpha: .35), blurRadius: 8),
            ...c.raise,
          ]),
      _LabButtonKind.danger => BoxDecoration(
          borderRadius: radius,
          color: c.danger.withValues(alpha: enabled ? .08 : .03),
          border: Border.all(color: c.danger.withValues(alpha: .3))),
      _LabButtonKind.icon => BoxDecoration(
          shape: BoxShape.circle,
          color: c.surfaceHigh.withValues(alpha: enabled ? .55 : .22),
          border: Border.all(color: c.edge)),
      _ => BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                c.surfaceHigh.withValues(alpha: enabled ? .75 : .3),
                c.surfaceAlt.withValues(alpha: enabled ? .75 : .3),
              ]),
          border: Border.all(color: c.edge),
          boxShadow: enabled ? c.raise : null),
    };
    final content = kind == _LabButtonKind.icon || label == null
        ? SizedBox(
            width: size,
            height: size,
            child: Icon(icon, size: size * .5, color: foreground))
        : Container(
            height: size,
            padding: EdgeInsets.symmetric(horizontal: size * .4),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) Icon(icon, size: 15, color: foreground),
              if (icon != null && label != null) const SizedBox(width: 6),
              if (label != null)
                Text(label!,
                    style: _labTitle(8.5, color: foreground, spacing: 1)),
            ]),
          );
    Widget button = AeroPress(
      enabled: enabled,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onPressed,
          customBorder: kind == _LabButtonKind.icon
              ? const CircleBorder()
              : RoundedRectangleBorder(borderRadius: radius),
          splashFactory: NoSplash.splashFactory,
          child: Stack(children: [
            Positioned.fill(child: DecoratedBox(decoration: decoration)),
            content,
            if (kind == _LabButtonKind.pop && enabled)
              Positioned.fill(
                  child: IgnorePointer(
                      child: DecoratedBox(decoration: c.popGloss(radius)))),
          ]),
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(
          message: tooltip!,
          waitDuration: const Duration(milliseconds: 600),
          child: button);
    }
    return Semantics(button: true, label: tooltip ?? label, child: button);
  }
}

/// One choice in a [_LabSegments].
class _LabSegment {
  const _LabSegment(this.label, {this.icon, this.tooltip, this.key});
  final String label;
  final IconData? icon;
  final String? tooltip;
  final Key? key;
}

/// A segmented pill like the workspace tabs: the chosen one is the
/// glossy pop fill.
class _LabSegments extends StatelessWidget {
  const _LabSegments(
      {required this.segments,
      required this.selected,
      required this.onSelect,
      this.height = 34,
      this.expand = false});

  final List<_LabSegment> segments;
  final int selected;
  final ValueChanged<int> onSelect;
  final double height;

  /// Share the width equally (in the library drawer).
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = Aero.c;
    final inner = BorderRadius.circular(height / 2 - 5);
    Widget cell(int i) {
      final segment = segments[i];
      final on = i == selected;
      Widget child = AeroPress(
        depth: .94,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: segment.key,
            borderRadius: inner,
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: () => onSelect(i),
            child: Container(
              constraints: BoxConstraints(minWidth: expand ? 0 : 58),
              padding: EdgeInsets.symmetric(horizontal: expand ? 3 : 9),
              alignment: Alignment.center,
              decoration: on
                  ? BoxDecoration(
                      borderRadius: inner,
                      gradient: c.popSheen,
                      boxShadow: [
                        BoxShadow(
                            color: c.accent.withValues(alpha: .3),
                            blurRadius: 7)
                      ])
                  : null,
              foregroundDecoration: on ? c.popGloss(inner) : null,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (segment.icon != null) ...[
                  Icon(segment.icon,
                      size: 13, color: on ? c.onPop : c.inkSoft),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(segment.label,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      style: _labTitle(7.5,
                          color: on ? c.onPop : c.inkSoft, spacing: .5)),
                ),
              ]),
            ),
          ),
        ),
      );
      if (segment.tooltip != null) {
        child = Tooltip(
            message: segment.tooltip!,
            waitDuration: const Duration(milliseconds: 600),
            child: child);
      }
      return expand ? Expanded(child: child) : child;
    }

    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: .9),
        borderRadius: BorderRadius.circular(height / 2 - 2),
        border: Border.all(
            color: c.chrome ? c.edge : c.accent.withValues(alpha: .35)),
        boxShadow: c.chrome
            ? c.raise
            : [BoxShadow(color: c.accent.withAlpha(0x22), blurRadius: 9)],
      ),
      child: Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          children: [for (var i = 0; i < segments.length; i++) cell(i)]),
    );
  }
}

/// A little backlit screen with dot-matrix (Doto) lettering.
class _LabLcd extends StatelessWidget {
  const _LabLcd(this.text, {this.size = 12, this.align = TextAlign.left});

  final String text;
  final double size;
  final TextAlign align;

  @override
  Widget build(BuildContext context) => Text(text.toUpperCase(),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.fade,
      textAlign: align,
      style: _lcdStyle(size));
}

TextStyle _lcdStyle(double size) => TextStyle(
    fontFamily: AeroType.lcd,
    fontFamilyFallback: const ['monospace'],
    fontVariations: AeroType.lcdWeight,
    fontSize: size,
    height: 1.1,
    fontWeight: FontWeight.w900,
    letterSpacing: size * .06,
    color: Aero.c.onScreen,
    // Backlit: the lit dots bloom a little on a dark screen.
    shadows: [
      if (!Aero.c.isLight)
        Shadow(color: Aero.c.onScreen.withValues(alpha: .6), blurRadius: 5),
    ]);

/// The screen an [_LabLcd] sits in.
class _LabScreen extends StatelessWidget {
  const _LabScreen(
      {required this.child,
      this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      super.key});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: Aero.c.screen,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Aero.c.edge),
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.lerp(Aero.c.screen, Aero.c.onScreen, .06)!,
                Aero.c.screen,
              ]),
        ),
        child: child,
      );
}

/// A chip with its kind's colour as a dot; chosen ones are the pop fill.
class _LabChip extends StatelessWidget {
  const _LabChip(
      {required this.label,
      required this.onTap,
      this.color,
      this.selected = false,
      super.key});

  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = Aero.c;
    final radius = BorderRadius.circular(11);
    return AeroPress(
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          splashFactory: NoSplash.splashFactory,
          onTap: onTap,
          child: Container(
            height: 24,
            padding: const EdgeInsets.fromLTRB(7, 0, 9, 0),
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: selected ? c.popSheen : null,
              color: selected ? null : c.surfaceHigh.withValues(alpha: .5),
              border: Border.all(color: selected ? Colors.transparent : c.edge),
            ),
            foregroundDecoration: selected ? c.popGloss(radius) : null,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (color != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                      border: Border.all(
                          color: Color.lerp(color, Colors.black, .4)!,
                          width: 1.2)),
                ),
                const SizedBox(width: 5),
              ],
              Text(label,
                  style: TextStyle(
                      fontSize: 10,
                      letterSpacing: .3,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: selected ? c.onPop : c.inkSoft)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A section heading with a hairline after it.
class _LabSection extends StatelessWidget {
  const _LabSection(this.title, {this.color});
  final String title;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Row(children: [
          if (color != null) ...[
            Container(
                width: 14,
                height: 3,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 6),
          ],
          Text(title.toUpperCase(), style: _labCaption(size: 9)),
          const SizedBox(width: 8),
          Expanded(child: Container(height: 1, color: Aero.c.edge)),
        ]),
      );
}

/// A node kind's colour band with its icon, as on the canvas cards.
class _LabSwatch extends StatelessWidget {
  const _LabSwatch(
      {required this.color,
      required this.icon,
      this.width = 24,
      this.height = 32});
  final Color color;
  final IconData icon;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(width * .28),
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.lerp(color, Colors.white, .14)!,
                color,
                Color.lerp(color, Colors.black, .35)!,
              ],
              stops: const [0, .75, 1]),
          boxShadow: const [
            BoxShadow(
                color: Color(0x66000000), blurRadius: 3, offset: Offset(1, 1))
          ],
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: width * .6, color: Colors.white),
      );
}

/// A knob cap for the inspector's sliders: the palette's knob gradient
/// and rim.
class _KnobThumb extends SliderComponentShape {
  const _KnobThumb(this.palette);
  final AeroPalette palette;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size.square(16);

  @override
  void paint(PaintingContext context, Offset center,
      {required Animation<double> activationAnimation,
      required Animation<double> enableAnimation,
      required bool isDiscrete,
      required TextPainter labelPainter,
      required RenderBox parentBox,
      required SliderThemeData sliderTheme,
      required TextDirection textDirection,
      required double value,
      required double textScaleFactor,
      required Size sizeWithOverflow}) {
    final canvas = context.canvas;
    const r = 8.0;
    canvas.drawCircle(
        center + const Offset(0, 1.5),
        r,
        Paint()
          ..color = const Color(0x80000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5));
    canvas.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(
                  center: const Alignment(-.3, -.4),
                  colors: palette.knob)
              .createShader(Rect.fromCircle(center: center, radius: r)));
    canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = palette.knobRim);
  }
}

/// The inspector's slider look.
SliderThemeData _labSliderTheme(SliderThemeData base) => base.copyWith(
    trackHeight: 5,
    activeTrackColor: Aero.c.accent,
    inactiveTrackColor: Aero.c.isLight ? Aero.c.surfaceHigh : Aero.c.well,
    thumbShape: _KnobThumb(Aero.c),
    overlayColor: Aero.c.accent.withValues(alpha: .16),
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14));

// ---------------------------------------------------------------- library

/// + ADD NODE's kinds, by category.
const patchLibraryCategories = <String, List<String>>{
  'Mixing': ['gain', 'mixer', 'delay'],
  'Dynamics & EQ': ['compressor', 'gate', 'eq', 'dehiss', 'demud'],
  'Drive': ['overdrive', 'fuzz'],
  'Modulation': ['chorus', 'flanger', 'tremolo', 'ring_mod', 'slicer'],
  'Filter & texture': ['envelope_filter', 'bitcrusher'],
  'Pitch': ['transpose', 'octaver', 'harmony'],
  'Amp & cabinet': ['edge_amp', 'nam', 'cabinet'],
  'Space': ['reverb', 'echo'],
};

/// The starter rigs in assets/patches.
const patchStarters = <(String, String, String)>[
  ('glass_arpeggios', 'Glass Arpeggios', 'Clean chorus and room'),
  ('split_drive', 'Split Drive', 'Parallel crunch'),
  ('octave_motion', 'Octave Motion', 'Fuzz and tremolo'),
];

/// A kind's name in the library (and on + ADD NODE before it).
String patchLibraryLabel(String type) => switch (type) {
      'demud' => 'DE-MUD',
      'dehiss' => 'DE-HISS',
      'slicer' => 'RHYTHMIC SLICER',
      'ring_mod' => 'RING MODULATOR',
      'echo' => 'DELAY',
      'delay' => 'DELAY LINE',
      _ => type.replaceAll('_', ' ').toUpperCase(),
    };

const _libraryHints = <String, String>{
  'gain': 'Level up or down',
  'mixer': 'Sums 2–8 inputs',
  'delay': 'A fixed time offset',
  'compressor': 'Evens out your playing',
  'gate': 'Silence between notes',
  'eq': 'Low · mid · high',
  'dehiss': 'Takes the hiss off',
  'demud': 'Clears the low mids',
  'overdrive': 'Warm, touch-sensitive',
  'fuzz': 'Square and saturated',
  'chorus': 'Shimmer and width',
  'flanger': 'A jet sweep',
  'tremolo': 'Pulsing volume',
  'ring_mod': 'Metallic, bell-like',
  'slicer': 'Rhythmic chops',
  'envelope_filter': 'Touch wah',
  'bitcrusher': 'Lo-fi grit',
  'transpose': 'Shifts the tuning',
  'octaver': 'An octave below',
  'harmony': 'A harmony in key',
  'edge_amp': 'Amp breakup',
  'nam': 'A NAM capture',
  'cabinet': 'A cabinet IR',
  'reverb': 'Room and space',
  'echo': 'Repeats',
};

/// A category's colour: its kinds' identity colour.
Color _categoryColor(String category) => switch (category) {
      'Dynamics & EQ' => NodeColors.utility,
      'Drive' => NodeColors.drive,
      'Modulation' => EffectKind.chorus.color,
      'Filter & texture' => NodeColors.creative,
      'Pitch' => EffectKind.harmonizer.color,
      'Amp & cabinet' => NodeColors.capture,
      'Space' => EffectKind.reverb.color,
      _ => NodeColors.routing,
    };

/// What a kind of node looks like on the canvas, for its library tile.
NodeFace _libraryFace(PatchDocument scratch, String type) {
  final external = patchExternalNodeTypes.contains(type);
  if (external) scratch.processors['0'] = nativeNodeDefaults(type);
  return nodeFace(scratch, {
    'id': 0,
    'inputs': const <int>[],
    'processor': {'type': external ? 'external' : type, 'db': 0.0},
  });
}

/// The node library: a slim drawer on the left with every kind of node by
/// category, your saved nodes and the starter rigs; a rail of category
/// dots when collapsed.
class _NodeLibraryDrawer extends StatelessWidget {
  const _NodeLibraryDrawer({
    required this.open,
    required this.tab,
    required this.category,
    required this.search,
    required this.custom,
    required this.target,
    required this.onOpen,
    required this.onTab,
    required this.onCategory,
    required this.onAdd,
    required this.onCustom,
    required this.onStarter,
  });

  final bool open;

  /// 0 add, 1 my nodes, 2 starters.
  final int tab;
  final String? category;
  final TextEditingController search;

  /// Your saved nodes, or the error reading them.
  final (List<CustomNodeRevision>, String?) custom;

  /// Where a new node goes, as the footer says.
  final String target;
  final ValueChanged<bool> onOpen;
  final ValueChanged<int> onTab;
  final ValueChanged<String?> onCategory;
  final ValueChanged<String> onAdd;
  final ValueChanged<CustomNodeRevision> onCustom;
  final ValueChanged<String> onStarter;

  static const width = 228.0;
  static const railWidth = 48.0;

  @override
  Widget build(BuildContext context) =>
      open ? _drawer(context) : _rail(context);

  Widget _rail(BuildContext context) => _LabPanel(
        radius: 24,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: SingleChildScrollView(
          child: Column(children: [
            _LabButton(
                key: const Key('library-open'),
                kind: _LabButtonKind.pop,
                icon: Icons.add,
                tooltip: 'Show node library',
                size: 34,
                onPressed: () => onOpen(true)),
            const SizedBox(height: 8),
            for (final entry in patchLibraryCategories.keys)
              Tooltip(
                message: entry,
                waitDuration: const Duration(milliseconds: 600),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () {
                    onCategory(entry);
                    onTab(0);
                    onOpen(true);
                  },
                  child: SizedBox(
                    width: 34,
                    height: 26,
                    child: Center(
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _categoryColor(entry),
                            border: Border.all(
                                color: Color.lerp(_categoryColor(entry),
                                    Colors.black, .4)!,
                                width: 1.5)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      );

  Widget _drawer(BuildContext context) {
    final c = Aero.c;
    return _LabPanel(
      key: const Key('node-library'),
      radius: 18,
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const SizedBox(width: 2),
          Expanded(child: Text('NODES', style: _labTitle(11))),
          _LabButton(
              key: const Key('library-close'),
              kind: _LabButtonKind.icon,
              icon: Icons.chevron_left,
              size: 26,
              tooltip: 'Hide node library',
              onPressed: () => onOpen(false)),
        ]),
        const SizedBox(height: 8),
        _LabSegments(
            height: 30,
            expand: true,
            selected: tab,
            onSelect: onTab,
            segments: const [
              _LabSegment('ADD', key: Key('library-tab-add')),
              _LabSegment('MY NODES', key: Key('library-tab-mine')),
              _LabSegment('STARTERS', key: Key('library-tab-starters')),
            ]),
        const SizedBox(height: 8),
        Expanded(
          child: switch (tab) {
            1 => _mine(),
            2 => _starters(),
            _ => _kinds(c),
          },
        ),
        if (tab != 2)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2),
            child: Text(target,
                key: const Key('library-target'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: c.inkMuted)),
          ),
      ]),
    );
  }

  Widget _kinds(AeroPalette c) {
    final query = search.text.trim().toLowerCase();
    final scratch = PatchDocument();
    bool matches(String type) =>
        query.isEmpty ||
        patchLibraryLabel(type).toLowerCase().contains(query) ||
        (_libraryHints[type] ?? '').toLowerCase().contains(query);
    final groups = [
      for (final entry in patchLibraryCategories.entries)
        if (category == null || category == entry.key || query.isNotEmpty)
          (entry.key, entry.value.where(matches).toList()),
    ].where((g) => g.$2.isNotEmpty);
    final header = <Widget>[
      SizedBox(
        height: 32,
        child: TextField(
          key: const Key('library-search'),
          controller: search,
          style: TextStyle(fontSize: 12, color: c.ink),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: c.well,
            hintText: 'Find a node…',
            hintStyle: TextStyle(fontSize: 12, color: c.inkFaint),
            prefixIcon: Icon(Icons.search, size: 16, color: c.inkFaint),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 32, minHeight: 32),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: c.edge)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: c.edge)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: c.accent)),
          ),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 5, runSpacing: 5, children: [
        for (final name in patchLibraryCategories.keys)
          _LabChip(
              key: ValueKey('library-category-$name'),
              label: name,
              color: _categoryColor(name),
              selected: category == name,
              onTap: () => onCategory(category == name ? null : name)),
      ]),
      const SizedBox(height: 4),
    ];
    final Widget list = groups.isEmpty
            ? Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('No node matches "${search.text.trim()}".',
                    style: TextStyle(fontSize: 11, color: c.inkMuted)))
            : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (name, types) in groups) ...[
                        _LabSection(name, color: _categoryColor(name)),
                        for (final type in types)
                          _tile(
                              key: ValueKey('library-add-$type'),
                              face: _libraryFace(scratch, type),
                              title: patchLibraryLabel(type),
                              hint: _libraryHints[type] ?? '',
                              onTap: () => onAdd(type)),
                      ],
                    ]);
    // Short screens: the search and chips scroll with the list.
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxHeight < 380
          ? SingleChildScrollView(
              key: const Key('library-list'),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [...header, list]))
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ...header,
              Expanded(
                  child: SingleChildScrollView(
                      key: const Key('library-list'), child: list)),
            ]),
    );
  }

  Widget _mine() {
    final (nodes, error) = custom;
    final c = Aero.c;
    if (error != null || nodes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(4),
        child: Text(error ?? 'No saved nodes yet. Build a patch and use SAVE AS NODE.',
            style: TextStyle(fontSize: 11, color: c.inkMuted)),
      );
    }
    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final r in nodes)
          _tile(
              key: ValueKey('library-custom-${r.id}'),
              face: NodeFace(
                  icon: Mdi.cubeOutline,
                  color: NodeColors.custom,
                  title: r.name,
                  summary: ''),
              title: r.name,
              plainTitle: true,
              hint: 'Revision ${r.revision}',
              onTap: () => onCustom(r)),
      ]),
    );
  }

  Widget _starters() => SingleChildScrollView(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 6),
            child: Text('Replaces the patch with a starter rig (undo brings it back).',
                style: TextStyle(fontSize: 10.5, color: Aero.c.inkMuted)),
          ),
          for (final (file, name, hint) in patchStarters)
            _tile(
                key: ValueKey('library-starter-$file'),
                face: NodeFace(
                    icon: Icons.library_music_outlined,
                    color: NodeColors.custom,
                    title: name,
                    summary: ''),
                title: name.toUpperCase(),
                hint: hint,
                onTap: () => onStarter(file)),
        ]),
      );

  Widget _tile(
      {required Key key,
      required NodeFace face,
      required String title,
      required String hint,
      required VoidCallback onTap,
      bool plainTitle = false}) {
    final c = Aero.c;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: AeroPress(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: key,
            onTap: onTap,
            borderRadius: BorderRadius.circular(11),
            hoverColor: c.accent.withValues(alpha: .08),
            child: Ink(
              height: 40,
              padding: const EdgeInsets.fromLTRB(5, 0, 6, 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                color: c.surface.withValues(alpha: .55),
                border: Border.all(color: c.edge),
              ),
              child: Row(children: [
                _LabSwatch(color: face.color, icon: face.icon),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: plainTitle
                                ? TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: c.ink)
                                : _labTitle(8.5, spacing: 1)),
                        if (hint.isNotEmpty)
                          Text(hint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  TextStyle(fontSize: 10, color: c.inkMuted)),
                      ]),
                ),
                Icon(Icons.add, size: 16, color: c.inkMuted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// --------------------------------------------------------------- mini-map

/// The whole patch in miniature with the part on screen outlined; tap or
/// drag in it to look elsewhere.
class _PatchMiniMap extends StatelessWidget {
  const _PatchMiniMap(
      {required this.document,
      required this.controller,
      required this.selected});

  final PatchDocument document;
  final PatchCanvasController controller;
  final int? selected;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final nodes = <(Rect, Color, bool)>[];
          final view = BoardView.fromDocument(document.data);
          for (final node in document.nodes) {
            final at = document.positions[node['id']];
            if (at == null) continue;
            nodes.add((
              at & const Size(patchNodeWidth, patchNodeHeight),
              nodeFace(document, node as Map, view: view).color,
              node['id'] == selected,
            ));
          }
          var content = nodes.isEmpty
              ? const Rect.fromLTWH(0, 0, 800, 500)
              : nodes.map((n) => n.$1).reduce((a, b) => a.expandToInclude(b));
          content = content.inflate(60);
          final scale = math.min(
              size.width / content.width, size.height / content.height);
          final origin = Offset(
              (size.width - content.width * scale) / 2 - content.left * scale,
              (size.height - content.height * scale) / 2 - content.top * scale);
          Offset scene(Offset local) => (local - origin) / scale;
          final edges = <(Offset, Offset)>[
            for (final node in document.nodes)
              for (final source in node['inputs'] as List)
                if (document.positions[source] case final from?)
                  if (document.positions[node['id']] case final to?)
                    (from + patchOutputAnchor, to + patchInputAnchor),
          ];
          return GestureDetector(
            key: const Key('patch-minimap'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => controller.centerOn(scene(d.localPosition)),
            onPanUpdate: (d) => controller.centerOn(scene(d.localPosition)),
            child: CustomPaint(
              size: size,
              painter: _MiniMapPainter(
                  nodes, edges, controller, origin, scale, Aero.c),
            ),
          );
        },
      ),
    );
}

class _MiniMapPainter extends CustomPainter {
  _MiniMapPainter(this.nodes, this.edges, this.controller, this.origin,
      this.scale, this.palette)
      : super(repaint: controller.view);

  final List<(Rect, Color, bool)> nodes;
  final List<(Offset, Offset)> edges;
  final PatchCanvasController controller;
  final Offset origin;
  final double scale;
  final AeroPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    final cable = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 / scale
      ..color = palette.accent.withValues(alpha: .7);
    for (final (a, b) in edges) {
      final reach = math.max(40.0, (b.dx - a.dx).abs() * .45);
      canvas.drawPath(
          Path()
            ..moveTo(a.dx, a.dy)
            ..cubicTo(a.dx + reach, a.dy, b.dx - reach, b.dy, b.dx, b.dy),
          cable);
    }
    for (final (rect, color, chosen) in nodes) {
      final r = RRect.fromRectAndRadius(rect, const Radius.circular(16));
      canvas.drawRRect(r, Paint()..color = color);
      if (chosen) {
        canvas.drawRRect(
            r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2 / scale
              ..color = palette.highlight);
      }
    }
    final visible = controller.visible;
    if (visible != null) {
      final r = RRect.fromRectAndRadius(visible, Radius.circular(6 / scale));
      canvas.drawRRect(
          r, Paint()..color = palette.accent.withValues(alpha: .07));
      canvas.drawRRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2 / scale
            ..color = palette.inkSoft.withValues(alpha: .75));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter old) => true;
}
