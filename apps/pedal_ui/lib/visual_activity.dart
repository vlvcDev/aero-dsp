part of 'main.dart';

final aeroVisualRoutes = RouteObserver<ModalRoute<dynamic>>();

/// Pauses display-only animation below covered routes and inactive windows.
/// Audio, transport polling and recording are deliberately not controlled here.
class VisualActivity extends StatefulWidget {
  const VisualActivity({required this.child, super.key});
  final Widget child;

  @override
  State<VisualActivity> createState() => _VisualActivityState();
}

class _VisualActivityState extends State<VisualActivity>
    with WidgetsBindingObserver, RouteAware {
  ModalRoute<dynamic>? _route;
  bool _routeVisible = true;
  bool _windowActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _windowActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      aeroVisualRoutes.unsubscribe(this);
      _route = route;
      if (route != null) {
        aeroVisualRoutes.subscribe(this, route);
        _routeVisible = route.isCurrent;
      }
    }
  }

  void _setRouteVisible(bool visible) {
    if (_routeVisible != visible) setState(() => _routeVisible = visible);
  }

  @override
  void didPushNext() => _setRouteVisible(false);
  @override
  void didPopNext() => _setRouteVisible(true);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_windowActive != active) setState(() => _windowActive = active);
  }

  @override
  void dispose() {
    aeroVisualRoutes.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TickerMode(
        enabled: _routeVisible && _windowActive,
        child: widget.child,
      );
}

/// Hidden meter displays keep their last rendered view without subscribing to
/// every reading. The source itself continues serving audio tools normally.
class VisualValueListenableBuilder<T> extends StatelessWidget {
  const VisualValueListenableBuilder({
    required this.valueListenable,
    required this.builder,
    this.child,
    super.key,
  });
  final ValueListenable<T> valueListenable;
  final ValueWidgetBuilder<T> builder;
  final Widget? child;

  @override
  Widget build(BuildContext context) => TickerMode.valuesOf(context).enabled
      ? ValueListenableBuilder<T>(
          valueListenable: valueListenable, builder: builder, child: child)
      : builder(context, valueListenable.value, child);
}
