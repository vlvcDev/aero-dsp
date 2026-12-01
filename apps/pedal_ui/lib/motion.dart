part of 'main.dart';

/// Small motions, all on springs (interruptible, no fixed durations):
///
/// - Press: things you press sink a few percent the moment a finger lands
///   (not on release), and spring back with a little bounce when it lifts.
/// - Pills slide between choices and stretch on the way (see
///   [_WorkspaceTabs]): the leading edge runs ahead of the trailing one.
/// - LEDs snap on with a brief bloom and fade off quickly, like real ones.
/// - Knobs track the finger exactly while dragged; they only glide when the
///   value changes by itself (a preset loads).
///
/// Every motion animates a transform or a tiny painted area, never opacity
/// or blur layers, and stops completely when nothing is touched. With the
/// system's reduce-motion setting on, everything jumps straight to its end
/// state.
abstract final class AeroSprings {
  /// Sinking under a finger: fast and critically damped (~80 ms, no
  /// wobble), so it reads as instant.
  static final press =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 1500, ratio: 1);

  /// Springing back up: a touch of overshoot, settling in ~300 ms.
  static final release =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 600, ratio: .55);

  /// Edges of a sliding pill: the leading edge is quick, the trailing one
  /// lazier, so the pill stretches in flight and gathers up on arrival.
  static final lead =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 900, ratio: .72);
  static final trail =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 360, ratio: .85);

  /// A value that changes by itself (a knob after a preset loads):
  /// smooth, no overshoot.
  static final glide =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 420, ratio: 1);

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// Runs [controller] to [target] on [spring], from wherever it is now and
/// at whatever speed it is moving, so a new touch can interrupt it.
void _springTo(AnimationController controller, double target,
    SpringDescription spring) {
  controller
      .animateWith(SpringSimulation(
          spring, controller.value, target, controller.velocity,
          tolerance: const Tolerance(distance: .0005, velocity: .01)))
      // A spring stops within a hair of its target; land exactly on it, so
      // a resting part has no leftover transform. (An interrupted spring
      // never completes, so this only runs when it settles.)
      .then((_) => controller.value = target);
}

/// Sinks [child] slightly while a pointer is down on it, then springs it
/// back. Taps still reach the child: this only listens.
class AeroPress extends StatefulWidget {
  const AeroPress(
      {required this.child, this.depth = .97, this.enabled = true, super.key});

  final Widget child;

  /// The scale at the bottom of the press: .97 for buttons and pills, a
  /// little deeper for a stomp switch.
  final double depth;
  final bool enabled;

  @override
  State<AeroPress> createState() => _AeroPressState();
}

class _AeroPressState extends State<AeroPress>
    with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  void _down(PointerDownEvent _) {
    if (!widget.enabled || AeroSprings.reduced(context)) return;
    _springTo(_scale, widget.depth, AeroSprings.press);
  }

  void _up([PointerEvent? _]) {
    if (_scale.value == 1 && !_scale.isAnimating) return;
    final travel = 1 - widget.depth;
    if (_scale.value > widget.depth + travel * .25) {
      // A quick click lifts before the press has shown. Finish sinking
      // first (as iOS buttons do), so every tap visibly lands; a new touch
      // still interrupts this.
      _scale
          .animateTo(widget.depth,
              duration: const Duration(milliseconds: 70),
              curve: Curves.easeOut)
          .then((_) => _springTo(_scale, 1, AeroSprings.release));
    } else {
      _springTo(_scale, 1, AeroSprings.release);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: AnimatedBuilder(
          animation: _scale,
          child: widget.child,
          // Always the same tree: swapping the transform in and out would
          // rebuild the child mid-tap and lose the gesture. At scale 1 it
          // paints without a layer, so it costs nothing at rest.
          builder: (context, child) =>
              Transform.scale(scale: _scale.value, child: child),
        ),
      );
}

/// A status LED: snaps on with a brief bloom that settles to a steady
/// glow, and fades off quickly. Paints only its own few pixels.
class AeroLed extends StatefulWidget {
  const AeroLed(
      {required this.on,
      required this.color,
      required this.offColor,
      required this.size,
      this.ring,
      super.key});

  final bool on;
  final Color color;
  final Color offColor;
  final double size;
  final Color? ring;

  @override
  State<AeroLed> createState() => _AeroLedState();
}

class _AeroLedState extends State<AeroLed> with SingleTickerProviderStateMixin {
  // 0 off, 1 steady on; above 1 is the bloom just after switching on.
  late final _light =
      AnimationController.unbounded(vsync: this, value: widget.on ? 1 : 0);

  @override
  void didUpdateWidget(AeroLed old) {
    super.didUpdateWidget(old);
    if (old.on == widget.on) return;
    if (AeroSprings.reduced(context)) {
      _light.value = widget.on ? 1 : 0;
    } else if (widget.on) {
      // Light up at once with a flare (1.6) that relaxes to steady.
      _light.value = 1.6;
      _springTo(_light, 1, AeroSprings.glide);
    } else {
      _light.animateTo(0,
          duration: const Duration(milliseconds: 140), curve: Curves.easeOut);
    }
  }

  @override
  void dispose() {
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _LedPainter(_light, widget.color, widget.offColor,
              widget.ring, Aero.c.isLight),
        ),
      );
}

class _LedPainter extends CustomPainter {
  _LedPainter(this.light, this.color, this.offColor, this.ring, this.lightUi)
      : super(repaint: light);

  final Animation<double> light;
  final Color color;
  final Color offColor;
  final Color? ring;
  final bool lightUi;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final l = light.value.clamp(0.0, 2.0);
    final lit = l.clamp(0.0, 1.0);
    if (l > 0) {
      canvas.drawCircle(
          c,
          r * (1 + .55 * l),
          Paint()
            ..color = color.withValues(alpha: (lightUi ? .35 : .55) * lit +
                .25 * (l - 1).clamp(0.0, 1.0))
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * (.8 + .6 * l)));
    }
    canvas.drawCircle(c, r, Paint()..color = Color.lerp(offColor, color, lit)!);
    if (ring != null) {
      canvas.drawCircle(
          c,
          r - .5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = ring!);
    }
    // The lens: a small highlight, brighter when lit.
    canvas.drawCircle(
        c + Offset(-r * .3, -r * .32),
        r * .32,
        Paint()
          ..color =
              const Color(0xffffffff).withValues(alpha: .25 + .45 * lit));
  }

  @override
  bool shouldRepaint(covariant _LedPainter old) =>
      old.color != color || old.offColor != offColor || old.ring != ring;
}

/// Motion for things you grab and move: knobs, faders, blend sliders.
///
/// While a finger is down the part lifts a little, and it follows small
/// drag steps exactly (no smoothing: a control that lags the hand feels
/// broken). A big jump, such as a click partway along a track, glides
/// there quickly instead of teleporting, and keeps chasing the finger
/// until it catches up. Changes nobody is touching (a preset loading, a
/// double-click reset, the scroll wheel) glide smoothly.
class AeroGrip extends StatefulWidget {
  const AeroGrip(
      {required this.position,
      required this.builder,
      this.liftScale = .045,
      super.key});

  /// 0–1.
  final double position;

  /// How much the whole part grows when lifted; 0 when [builder] lifts
  /// only a piece of it (a slider's cap).
  final double liftScale;

  /// Draws the part at `position` and lifted by `lift` (0 resting, 1 held).
  final Widget Function(BuildContext context, double position, double lift)
      builder;

  @override
  State<AeroGrip> createState() => _AeroGripState();
}

class _AeroGripState extends State<AeroGrip> with TickerProviderStateMixin {
  late final _position =
      AnimationController.unbounded(vsync: this, value: widget.position);
  late final _lift = AnimationController.unbounded(vsync: this);
  var _held = false;

  @override
  void didUpdateWidget(AeroGrip old) {
    super.didUpdateWidget(old);
    final target = widget.position;
    if (old.position == target) return;
    final jump = (target - _position.value).abs() > .04;
    if (AeroSprings.reduced(context) ||
        (_held && !jump && !_position.isAnimating)) {
      _position.value = target;
    } else {
      _springTo(_position, target, _held ? AeroSprings.lead : AeroSprings.glide);
    }
  }

  @override
  void dispose() {
    _position.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _grab(PointerDownEvent _) {
    _held = true;
    if (!AeroSprings.reduced(context)) {
      _springTo(_lift, 1, AeroSprings.lead);
    }
  }

  void _let([PointerEvent? _]) {
    _held = false;
    _springTo(_lift, 0, AeroSprings.release);
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _grab,
        onPointerUp: _let,
        onPointerCancel: _let,
        child: AnimatedBuilder(
          animation: Listenable.merge([_position, _lift]),
          builder: (context, _) {
            final lift = _lift.value.clamp(0.0, 1.2);
            // Always a Transform, so the tree never changes shape mid-drag.
            return Transform.scale(
                scale: 1 + widget.liftScale * lift,
                child: widget.builder(context, _position.value, lift));
          },
        ),
      );
}

/// The shadow a knob cap casts, deeper as it lifts.
List<BoxShadow> _knobShadow(double lift) => Aero.c.isLight
    ? [
        BoxShadow(
            color: Aero.c.inkSoft.withValues(alpha: .25 + .15 * lift),
            blurRadius: 6 + 6 * lift,
            offset: Offset(0, 2 + 3 * lift)),
      ]
    : [
        BoxShadow(
            color: Aero.c.accent.withAlpha(0x88), blurRadius: 5 + 4 * lift),
        if (lift > 0)
          BoxShadow(
              color: const Color(0xff000000).withValues(alpha: .4 * lift),
              blurRadius: 10,
              offset: Offset(0, 4 * lift)),
      ];

/// The shadow under a slider cap, deeper as it lifts.
List<BoxShadow> _capShadow(double lift) => [
      BoxShadow(
          color: const Color(0xff000000)
              .withValues(alpha: (Aero.c.isLight ? .12 : .3) + .2 * lift),
          blurRadius: 3 + 6 * lift,
          offset: Offset(0, 1 + 2 * lift)),
    ];
