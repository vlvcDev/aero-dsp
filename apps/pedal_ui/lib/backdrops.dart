part of 'main.dart';

/// What sits behind the panels. Chosen separately from the palette (any
/// background works with any palette) and drawn from the palette's colours.
/// Over a patterned background the main panels are partly see-through.
/// All of them are still pictures: painted once and cached, so they cost
/// nothing while you play.
enum AeroBackdrop {
  glow('Glow', 'The original soft glow and ripple lines'),
  liquid('Liquid Metal', 'Blurred chrome blobs'),
  holo('Holographic', 'An iridescent sheen across one edge'),
  bubbles('Glass Bubbles', 'Glossy see-through bubbles drifting up');

  const AeroBackdrop(this.label, this.hint);
  final String label;
  final String hint;

  static AeroBackdrop byName(String? name) => AeroBackdrop.values
      .firstWhere((b) => b.name == name, orElse: () => AeroBackdrop.glow);
}

/// Holographic foil colours: the same in every palette, like the sticker.
const _holoFoil = [
  Color(0xff9b7bff),
  Color(0xff5fe8ff),
  Color(0xffc9ffe9),
  Color(0xffff9bd8),
  Color(0xff8fb8ff),
];

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter(this.backdrop, this.palette);

  final AeroBackdrop backdrop;
  final AeroPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    switch (backdrop) {
      case AeroBackdrop.glow:
        _ripples(canvas, size);
      case AeroBackdrop.liquid:
        _liquid(canvas, size);
      case AeroBackdrop.holo:
        _holo(canvas, size);
      case AeroBackdrop.bubbles:
        _bubbles(canvas, size);
    }
  }

  void _ripples(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = palette.inkSoft.withValues(alpha: .16);
    final path = Path()
      ..moveTo(-30, size.height * .27)
      ..cubicTo(size.width * .19, size.height * .06, size.width * .36,
          size.height * .48, size.width * .58, size.height * .22)
      ..cubicTo(size.width * .75, size.height * .02, size.width * .87,
          size.height * .36, size.width + 30, size.height * .13);
    canvas.drawPath(path, paint);
    canvas.drawPath(path.shift(const Offset(0, 9)),
        paint..color = palette.accent.withValues(alpha: .1));
    canvas.drawCircle(Offset(size.width * .16, size.height * .78), 96,
        paint..color = palette.inkSoft.withValues(alpha: .08));
  }

  /// A smooth closed blob through [points] (Catmull-Rom as cubics).
  static Path _blob(List<Offset> points) {
    final path = Path()..moveTo(points[0].dx, points[0].dy);
    final n = points.length;
    for (var i = 0; i < n; i++) {
      final p0 = points[(i - 1 + n) % n], p1 = points[i];
      final p2 = points[(i + 1) % n], p3 = points[(i + 2) % n];
      path.cubicTo(
          p1.dx + (p2.dx - p0.dx) / 6,
          p1.dy + (p2.dy - p0.dy) / 6,
          p2.dx - (p3.dx - p1.dx) / 6,
          p2.dy - (p3.dy - p1.dy) / 6,
          p2.dx,
          p2.dy);
    }
    return path..close();
  }

  static List<Offset> _ring(Offset c, double r, int seed, {double wobble = .32}) {
    final random = math.Random(seed);
    const count = 7;
    return [
      for (var i = 0; i < count; i++)
        c +
            Offset.fromDirection(i / count * math.pi * 2,
                r * (1 - wobble / 2 + random.nextDouble() * wobble)),
    ];
  }

  /// Liquid chrome: blobs banded like reflections in polished metal,
  /// softened so they read as depth rather than objects.
  void _liquid(Canvas canvas, Size size) {
    final dark = !palette.isLight;
    final s = size.shortestSide;
    final blobs = [
      (Offset(size.width * .86, size.height * .12), s * .42, 3),
      (Offset(size.width * .08, size.height * .92), s * .36, 11),
      (Offset(size.width * .52, size.height * 1.02), s * .22, 7),
      (Offset(size.width * .38, size.height * .02), s * .14, 19),
    ];
    final deep = dark ? const Color(0xff000000) : palette.lineStrong;
    final shine = dark ? palette.ink : const Color(0xffffffff);
    for (final (center, radius, seed) in blobs) {
      final path = _blob(_ring(center, radius, seed));
      final bounds = path.getBounds();
      // Bands of dark and bright, like a horizon reflected in chrome.
      final fill = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            shine.withValues(alpha: dark ? .75 : 1),
            palette.inkMuted.withValues(alpha: dark ? .45 : .5),
            deep.withValues(alpha: dark ? .95 : .55),
            shine.withValues(alpha: dark ? .9 : 1),
            palette.accent.withValues(alpha: dark ? .35 : .35),
            deep.withValues(alpha: dark ? .9 : .5),
          ],
          stops: const [0, .3, .44, .52, .72, 1],
        ).createShader(bounds)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
      canvas.drawPath(path, fill);
      // A bright rim on the upper left: the specular edge.
      canvas.save();
      canvas.clipPath(path);
      canvas.drawPath(
          path.shift(Offset(radius * .06, radius * .08)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = radius * .05
            ..color = shine.withValues(alpha: dark ? .7 : .9)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * .03));
      canvas.restore();
    }
  }

  /// Holographic foil: an iridescent band across the top right and a
  /// fainter one low on the left.
  void _holo(Canvas canvas, Size size) {
    final dark = !palette.isLight;
    final strength = dark ? .62 : .75;
    void band(Offset from, Offset to, double width, double alpha) {
      final rect = Rect.fromPoints(from, to).inflate(width);
      final paint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            for (final c in _holoFoil) c.withValues(alpha: alpha),
          ],
        ).createShader(rect)
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, width * .35);
      final path = Path()
        ..moveTo(from.dx, from.dy)
        ..quadraticBezierTo((from.dx + to.dx) / 2 + width,
            (from.dy + to.dy) / 2 - width, to.dx, to.dy);
      canvas.drawPath(path, paint);
    }

    band(Offset(size.width * .45, -size.height * .1),
        Offset(size.width * 1.1, size.height * .55), size.shortestSide * .22, strength);
    band(Offset(size.width * .62, -size.height * .1),
        Offset(size.width * 1.1, size.height * .32), size.shortestSide * .06, strength * 1.4);
    band(Offset(-size.width * .1, size.height * .7),
        Offset(size.width * .35, size.height * 1.1), size.shortestSide * .14, strength * .6);
  }

  /// Glass bubbles: clear spheres with a tinted rim, a glossy highlight
  /// and a little caustic glint underneath, clustered low and to the sides.
  void _bubbles(Canvas canvas, Size size) {
    final dark = !palette.isLight;
    final s = size.shortestSide;
    // (x, y) as fractions of the window, radius as a fraction of its short side.
    const bubbles = [
      (.9, .2, .2), (.97, .55, .09), (.78, .9, .14), (.06, .78, .17),
      (.2, .97, .08), (.33, .86, .045), (.62, .97, .06), (.7, .06, .05),
      (.5, .12, .03), (.12, .4, .05), (.86, .7, .035), (.42, .99, .025),
    ];
    final rim = dark ? palette.inkSoft : palette.accent;
    final shine = dark ? palette.ink : const Color(0xffffffff);
    for (final (fx, fy, fr) in bubbles) {
      final c = Offset(size.width * fx, size.height * fy);
      final r = s * fr;
      final ball = Rect.fromCircle(center: c, radius: r);
      // Clear in the middle, tinted toward the rim.
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(-.2, -.25),
              radius: .95,
              colors: [
                shine.withValues(alpha: dark ? .05 : .35),
                rim.withValues(alpha: dark ? .1 : .22),
                rim.withValues(alpha: dark ? .45 : .75),
              ],
              stops: const [0, .7, 1],
            ).createShader(ball));
      // A thin bright edge, brighter on top.
      canvas.drawCircle(
          c,
          r - .75,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = math.max(1.5, r * .045)
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                shine.withValues(alpha: dark ? .7 : 1),
                rim.withValues(alpha: dark ? .3 : .6),
                highlightTint.withValues(alpha: dark ? .5 : .7),
              ],
            ).createShader(ball));
      // The window reflection: a soft white crescent, upper left.
      canvas.save();
      canvas.translate(c.dx - r * .38, c.dy - r * .42);
      canvas.rotate(-.6);
      canvas.drawOval(
          Rect.fromCenter(center: Offset.zero, width: r * .62, height: r * .3),
          Paint()
            ..color = shine.withValues(alpha: dark ? .65 : 1)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * .03));
      canvas.restore();
      // A small glint on the lower right, where light comes through.
      canvas.drawCircle(
          c + Offset(r * .5, r * .52),
          r * .08,
          Paint()
            ..color = shine.withValues(alpha: dark ? .3 : .7)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * .05));
    }
  }

  /// The bubble colour where it catches the room: the palette's highlight.
  Color get highlightTint => palette.highlight;

  @override
  bool shouldRepaint(covariant _BackdropPainter old) =>
      old.backdrop != backdrop || old.palette != palette;
}

