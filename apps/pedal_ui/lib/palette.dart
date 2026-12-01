part of 'main.dart';

/// The app's colours by job, not by hue. Every screen reads its colours from
/// [Aero.c], so a whole look swaps by choosing another [AeroPalette]; adding
/// one is adding an entry to [AeroPalette.all].
///
/// Pedal and capture identity colours (drive orange, gate teal, ...) are not
/// here: they mean the same thing in every palette.
@immutable
class AeroPalette {
  const AeroPalette({
    required this.id,
    required this.name,
    required this.brightness,
    required this.canvas,
    required this.well,
    required this.surface,
    required this.surfaceAlt,
    required this.surfaceHigh,
    required this.line,
    required this.lineStrong,
    required this.inkFaint,
    required this.inkMuted,
    required this.inkSoft,
    required this.ink,
    required this.accent,
    required this.accentDeep,
    required this.highlight,
    required this.danger,
    required this.warning,
    required this.metal,
    required this.screen,
    required this.onScreen,
    required this.pop,
    required this.onPop,
    required this.knob,
    required this.knobRim,
    this.logo = const [],
    this.polished = false,
  });

  final String id;
  final String name;
  final Brightness brightness;

  /// The window background.
  final Color canvas;

  /// The deepest insets: meter wells, screens, sunken fields.
  final Color well;

  /// Panels and cards.
  final Color surface;

  /// Raised panels, headers and rails.
  final Color surfaceAlt;

  /// Selected or hovered raised parts.
  final Color surfaceHigh;

  /// Hairlines and quiet borders.
  final Color line;

  /// Borders that need to read: focused fields, panel frames.
  final Color lineStrong;

  /// Disabled text and icons.
  final Color inkFaint;

  /// Captions and hints.
  final Color inkMuted;

  /// Secondary text, icons, labels.
  final Color inkSoft;

  /// Primary text.
  final Color ink;

  /// The main action colour: buttons, selection, the playhead.
  final Color accent;

  /// A deeper accent for fills behind accent text and gradients.
  final Color accentDeep;

  /// On, active, armed: the colour that says "this one".
  final Color highlight;

  /// Record, delete, clipping.
  final Color danger;

  /// Warnings and "check this".
  final Color warning;

  /// A liquid-metal sheen for raised panels, top to bottom.
  final List<Color> metal;

  /// Little LCD readouts (capture names): a backlit screen and its text.
  /// Light palettes use a pale backlit LCD with dark segments.
  final Color screen;
  final Color onScreen;

  /// The strongest fill: the selected tab, ON switches, filled buttons and
  /// selected chips, top to bottom. Light text on dark palettes; glossy
  /// accent in light ones, so nothing turns into a black pill.
  final List<Color> pop;

  /// Text and icons on [pop].
  final Color onPop;

  /// A knob cap, as a radial gradient from its highlight outwards.
  final List<Color> knob;

  /// The ring around a knob cap.
  final Color knobRim;

  /// The wordmark as a chrome gradient, left to right; empty keeps the
  /// glowing outline the dark look uses.
  final List<Color> logo;

  /// The gloss over a [pop] fill, like a candy Aqua button: a bright upper
  /// half that ends in a soft edge. Lay it over the fill, under the label.
  BoxDecoration popGloss(BorderRadius radius) => BoxDecoration(
        borderRadius: radius,
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x99ffffff),
            Color(0x26ffffff),
            Color(0x00ffffff),
            Color(0x00ffffff),
            Color(0x1affffff),
          ],
          stops: [0, .46, .52, .85, 1],
        ),
      );

  /// The barely-there edge of a raised part (a pedal, a rack unit, a
  /// panel). Depth comes from [raise], not from an outline.
  Color get edge => ink.withValues(alpha: isLight ? .10 : .13);

  /// The soft shadow that lifts a part off what it sits on.
  List<BoxShadow> get raise => isLight
      ? [
          BoxShadow(
              color: inkSoft.withValues(alpha: .20),
              blurRadius: 10,
              offset: const Offset(0, 3)),
        ]
      : const [
          BoxShadow(
              color: Color(0x73000000), blurRadius: 12, offset: Offset(0, 4)),
        ];

  /// [pop] as a top-to-bottom gradient.
  LinearGradient get popSheen => LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: pop);

  /// A dark palette whose panels are polished metal (like a light one)
  /// rather than glowing glass.
  final bool polished;

  bool get isLight => brightness == Brightness.light;

  /// Raised panels are metal: every light palette, and polished dark ones.
  bool get chrome => isLight || polished;

  /// Metal for a raised panel; null in a glowing dark palette, where panels
  /// keep their own glow gradients.
  LinearGradient? get metalSheen => chrome
      ? LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            for (final c in metal) c.withValues(alpha: c.a * Aero.panelOpacity)
          ])
      : null;

  /// The shadow under a raised metal panel, with a lit top edge.
  List<BoxShadow> get metalShadow => isLight
      ? [
          BoxShadow(
              color: inkSoft.withValues(alpha: .16),
              blurRadius: 14,
              offset: const Offset(0, 4)),
          const BoxShadow(
              color: Color(0xccffffff), blurRadius: 0, offset: Offset(0, -1)),
        ]
      : const [
          BoxShadow(
              color: Color(0xcc000000), blurRadius: 18, offset: Offset(0, 6)),
          BoxShadow(
              color: Color(0x30ffffff), blurRadius: 0, offset: Offset(0, -1)),
        ];

  /// The current look: the dark blue the app shipped with.
  static const deepBlue = AeroPalette(
    id: 'deep-blue',
    name: 'Deep Blue',
    brightness: Brightness.dark,
    canvas: Color(0xff030a1a),
    well: Color(0xff04101f),
    surface: Color(0xff071b42),
    surfaceAlt: Color(0xff0a2a57),
    surfaceHigh: Color(0xff103d76),
    line: Color(0xff1d4f86),
    lineStrong: Color(0xff3f7fb8),
    inkFaint: Color(0xff5d6f8a),
    inkMuted: Color(0xff8fa6c4),
    inkSoft: Color(0xffbceeff),
    ink: Color(0xffeffbff),
    accent: Color(0xff29b9ff),
    accentDeep: Color(0xff126dc3),
    highlight: Color(0xffc9ff68),
    danger: Color(0xffff7892),
    warning: Color(0xffffc46b),
    metal: [Color(0xff113a72), Color(0xff08214c)],
    screen: Color(0xff04101f),
    onScreen: Color(0xff8dfcff),
    pop: [Color(0xffeffbff), Color(0xffbceeff)],
    onPop: Color(0xff030a1a),
    knob: [Color(0xffbceeff), Color(0xff126dc3), Color(0xff0a2a57)],
    knobRim: Color(0xffbceeff),
  );

  /// Y2K liquid metal: an off-white blue room, brushed-silver panels, deep
  /// electric blue and a holographic violet.
  static const liquidChrome = AeroPalette(
    id: 'liquid-chrome',
    name: 'Liquid Chrome',
    brightness: Brightness.light,
    canvas: Color(0xffe8eef6),
    well: Color(0xffd6e0ec),
    surface: Color(0xfff7f9fc),
    surfaceAlt: Color(0xffe2e9f3),
    surfaceHigh: Color(0xffd0dcea),
    line: Color(0xffb9c7d8),
    lineStrong: Color(0xff8ea2bc),
    inkFaint: Color(0xff9aa6b7),
    inkMuted: Color(0xff65758c),
    inkSoft: Color(0xff3a4a62),
    ink: Color(0xff0c1726),
    accent: Color(0xff1b74e4),
    accentDeep: Color(0xff0b4fae),
    highlight: Color(0xff7a3cff),
    danger: Color(0xffd7263d),
    warning: Color(0xffb86200),
    metal: [Color(0xffffffff), Color(0xffe4ebf4), Color(0xffc8d3e1)],
    screen: Color(0xffd3e4f5),
    onScreen: Color(0xff0b3f8c),
    pop: [Color(0xff6cb4ff), Color(0xff1b74e4)],
    onPop: Color(0xffffffff),
    knob: [Color(0xffffffff), Color(0xffdfe7f1), Color(0xff9fb0c6)],
    knobRim: Color(0xff8ea2bc),
    logo: [Color(0xff0b4fae), Color(0xff1b74e4), Color(0xff9cc8ff), Color(0xff1b74e4), Color(0xff0b4fae)],
  );

  /// Icier and brighter: frosted aqua plastic with a fresh green.
  static const aquaFrost = AeroPalette(
    id: 'aqua-frost',
    name: 'Aqua Frost',
    brightness: Brightness.light,
    canvas: Color(0xffecf4f8),
    well: Color(0xffd8e8ef),
    surface: Color(0xfffafdfe),
    surfaceAlt: Color(0xffe1eef4),
    surfaceHigh: Color(0xffcbe2ec),
    line: Color(0xffb3cfdb),
    lineStrong: Color(0xff7fa9bb),
    inkFaint: Color(0xff94a9b4),
    inkMuted: Color(0xff5b7584),
    inkSoft: Color(0xff2f4b5a),
    ink: Color(0xff0a1c24),
    accent: Color(0xff0091c2),
    accentDeep: Color(0xff006a92),
    highlight: Color(0xff2f9e1e),
    danger: Color(0xffd1304a),
    warning: Color(0xffb36a00),
    metal: [Color(0xffffffff), Color(0xffe3f0f6), Color(0xffc4dbe6)],
    screen: Color(0xffcdeee8),
    onScreen: Color(0xff0b4a44),
    pop: [Color(0xff4fd2f5), Color(0xff0091c2)],
    onPop: Color(0xffffffff),
    knob: [Color(0xffffffff), Color(0xffdcecf2), Color(0xff98b9c7)],
    knobRim: Color(0xff7fa9bb),
    logo: [Color(0xff006a92), Color(0xff0091c2), Color(0xff9feaff), Color(0xff0091c2), Color(0xff006a92)],
  );

  /// Liquid chains on black: near-black, polished silver, white-hot
  /// highlights and an icy blue for "on".
  static const blackChrome = AeroPalette(
    id: 'black-chrome',
    name: 'Black Chrome',
    brightness: Brightness.dark,
    polished: true,
    canvas: Color(0xff050506),
    well: Color(0xff000000),
    surface: Color(0xff0d0e11),
    surfaceAlt: Color(0xff16181c),
    surfaceHigh: Color(0xff23262c),
    line: Color(0xff2e3239),
    lineStrong: Color(0xff5c626c),
    inkFaint: Color(0xff4e545e),
    inkMuted: Color(0xff8b919b),
    inkSoft: Color(0xffc5cad2),
    ink: Color(0xfff3f5f8),
    accent: Color(0xffd3dbe6),
    accentDeep: Color(0xff4a515c),
    highlight: Color(0xff8fd0ff),
    danger: Color(0xffff4d6a),
    warning: Color(0xffffb547),
    metal: [Color(0xff2f333a), Color(0xff16181c), Color(0xff0a0b0d)],
    screen: Color(0xff000000),
    onScreen: Color(0xffdbe8ff),
    pop: [Color(0xffffffff), Color(0xffa3abb7)],
    onPop: Color(0xff050506),
    knob: [Color(0xffffffff), Color(0xff9aa2ae), Color(0xff272a30)],
    knobRim: Color(0xff6d737d),
    logo: [Color(0xff7d8590), Color(0xffffffff), Color(0xff5d646e), Color(0xffeef1f5), Color(0xff8c949f)],
  );

  /// Chrome on black with a holographic sheen: lavender, and cyan for "on".
  static const holoNoir = AeroPalette(
    id: 'holo-noir',
    name: 'Holo Noir',
    brightness: Brightness.dark,
    polished: true,
    canvas: Color(0xff07060b),
    well: Color(0xff020104),
    surface: Color(0xff100e17),
    surfaceAlt: Color(0xff191622),
    surfaceHigh: Color(0xff262134),
    line: Color(0xff312b44),
    lineStrong: Color(0xff625a82),
    inkFaint: Color(0xff514b68),
    inkMuted: Color(0xff8f89a8),
    inkSoft: Color(0xffcdc8e2),
    ink: Color(0xfff5f3ff),
    accent: Color(0xffb895ff),
    accentDeep: Color(0xff5b33c9),
    highlight: Color(0xff6ff0ff),
    danger: Color(0xffff5c8a),
    warning: Color(0xffffc061),
    metal: [Color(0xff332d45), Color(0xff17141f), Color(0xff0a090f)],
    screen: Color(0xff000000),
    onScreen: Color(0xffd2c2ff),
    pop: [Color(0xffffffff), Color(0xffc6b4ff)],
    onPop: Color(0xff07060b),
    knob: [Color(0xffffffff), Color(0xffa69ec6), Color(0xff2a2540)],
    knobRim: Color(0xff7a72a0),
    logo: [Color(0xff8f7cff), Color(0xffffffff), Color(0xff6ff0ff), Color(0xfff5f3ff), Color(0xffb895ff)],
  );

  static const all = [deepBlue, liquidChrome, aquaFrost, blackChrome, holoNoir];

  static AeroPalette byId(String? id) =>
      all.firstWhere((p) => p.id == id, orElse: () => deepBlue);
}

/// The app's lettering. Body text stays plain for reading; [display]
/// (Orbitron, a wide techno face) is for the logo, panel titles and the
/// names of pedals and presets.
abstract final class AeroType {
  static const display = 'Orbitron';

  /// Dot-matrix lettering for the little capture-name screens.
  static const lcd = 'Doto';
  static const lcdWeight = [FontVariation('wght', 900), FontVariation('ROND', 100)];

  /// Orbitron is a variable font: its weight is an axis, so set it here as
  /// well as `fontWeight`.
  static const bold = [FontVariation('wght', 700)];
  static const black = [FontVariation('wght', 900)];
}

/// The palette in use. Read colours as `Aero.c.accent`; change the look with
/// [Aero.use], which repaints the whole app and remembers the choice.
abstract final class Aero {
  static final palette = ValueNotifier<AeroPalette>(AeroPalette.byId(
      Platform.environment['AERO_PALETTE'] ??
          PracticeMemory.instance.get<String>('ui:palette')));

  static AeroPalette get c => palette.value;

  /// What sits behind the panels; any background goes with any palette.
  static final backdrop = ValueNotifier<AeroBackdrop>(AeroBackdrop.byName(
      Platform.environment['AERO_BACKDROP'] ??
          PracticeMemory.instance.get<String>('ui:backdrop')));

  static void useBackdrop(AeroBackdrop next) {
    if (next == backdrop.value) return;
    backdrop.value = next;
    PracticeMemory.instance.set('ui:backdrop', next.name);
  }

  /// Main panels let a patterned background show through.
  static double get panelOpacity =>
      backdrop.value == AeroBackdrop.glow ? 1 : .6;

  static void use(AeroPalette next) {
    if (next == palette.value) return;
    palette.value = next;
    PracticeMemory.instance.set('ui:palette', next.id);
  }
}

/// Repaints everything below [child] when the palette changes: colours are
/// read while building and painting, so every element rebuilds and every
/// painter repaints.
class AeroPaletteScope extends StatefulWidget {
  const AeroPaletteScope({required this.child, super.key});
  final Widget child;

  @override
  State<AeroPaletteScope> createState() => _AeroPaletteScopeState();
}

class _AeroPaletteScopeState extends State<AeroPaletteScope> {
  @override
  void initState() {
    super.initState();
    Aero.palette.addListener(_changed);
    Aero.backdrop.addListener(_changed);
  }

  @override
  void dispose() {
    Aero.palette.removeListener(_changed);
    Aero.backdrop.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    void visit(Element element) {
      element.markNeedsBuild();
      element.renderObject?.markNeedsPaint();
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
