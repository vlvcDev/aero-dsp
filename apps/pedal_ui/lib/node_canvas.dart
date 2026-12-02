part of 'main.dart';

/// A node card on the canvas (compact: icon tile, name, summary).
const patchNodeWidth = 240.0;
const patchNodeHeight = 66.0;

/// Where cables meet a node: its input on the left edge, its output on the
/// right, both at mid-height.
const patchInputAnchor = Offset(0, patchNodeHeight / 2);
const patchOutputAnchor = Offset(patchNodeWidth, patchNodeHeight / 2);

/// Column and row pitch of the automatic layout (room for cables between).
const patchColumnPitch = patchNodeWidth + 64;
const patchRowPitch = patchNodeHeight + 46;

/// Signal-flow columns, parallel rows, and wrapped bands for long chains.
/// Works on incomplete drafts too; it never changes audio connections.
Map<int, Offset> arrangePatchNodes(List nodes, {int columns = 6}) {
  columns = math.max(1, columns);
  final byId = {for (final node in nodes) node['id'] as int: node as Map};
  final remaining = byId.keys.toList()..sort();
  final depths = <int, int>{};
  final layers = <List<int>>[];
  while (remaining.isNotEmpty) {
    final ready = remaining
        .where((id) => (byId[id]!['inputs'] as List).every((source) =>
            !byId.containsKey(source) || depths.containsKey(source)))
        .toList();
    // Invalid cyclic drafts should still be visible and editable.
    if (ready.isEmpty) ready.add(remaining.first);
    for (final id in ready) {
      final parents = (byId[id]!['inputs'] as List)
          .where(depths.containsKey)
          .map((source) => depths[source]!);
      final depth = parents.isEmpty ? 0 : parents.reduce(math.max) + 1;
      depths[id] = depth;
      while (layers.length <= depth) {
        layers.add([]);
      }
      layers[depth].add(id);
      remaining.remove(id);
    }
  }
  // Keep branches near their parents, with stable ID ordering for ties.
  final rows = <int, double>{};
  for (final layer in layers) {
    double parentRow(int id) {
      final parents = (byId[id]!['inputs'] as List)
          .where(rows.containsKey)
          .map((source) => rows[source]!);
      return parents.isEmpty
          ? 0
          : parents.reduce((a, b) => a + b) / parents.length;
    }

    layer.sort((a, b) {
      final order = parentRow(a).compareTo(parentRow(b));
      return order == 0 ? a.compareTo(b) : order;
    });
    for (var i = 0; i < layer.length; i++) {
      rows[layer[i]] = i.toDouble();
    }
  }
  final positions = <int, Offset>{};
  var top = 32.0;
  for (var start = 0; start < layers.length; start += columns) {
    final band = layers.skip(start).take(columns).toList();
    final height = band.map((layer) => layer.length).reduce(math.max);
    for (var column = 0; column < band.length; column++) {
      final layer = band[column];
      for (var row = 0; row < layer.length; row++) {
        positions[layer[row]] = Offset(32 + column * patchColumnPitch,
            top + ((height - layer.length) / 2 + row) * patchRowPitch);
      }
    }
    top += height * patchRowPitch + 60;
  }
  return positions;
}

/// Layout belongs to the editor, never to the audio graph or render callback.
class PatchCanvas extends StatefulWidget {
  const PatchCanvas(
      {super.key,
      required this.document,
      required this.label,
      required this.onSelect,
      required this.onConnect,
      required this.onMoveStart,
      this.selected,
      this.controller});
  final PatchDocument document;
  final String Function(Map) label;
  final ValueChanged<int> onSelect;
  final void Function(int, int) onConnect;
  final VoidCallback onMoveStart;
  final int? selected;

  /// Given by Patch Lab's floating layout: the canvas then has no toolbar
  /// or background of its own (the editor's pills drive it, and the app's
  /// backdrop shows through), and fits the patch inside
  /// [PatchCanvasController.fitPadding].
  final PatchCanvasController? controller;
  @override
  State<PatchCanvas> createState() => _PatchCanvasState();
}

/// Drives a [PatchCanvas] from outside: zoom, fit, the cable being
/// connected, and the view for a mini-map. Notifies on node position changes.
class PatchCanvasController extends ChangeNotifier {
  final view = TransformationController();
  _PatchCanvasState? _canvas;

  /// What the editor's floating panels cover, so Fit keeps the patch clear
  /// of them.
  EdgeInsets fitPadding = EdgeInsets.zero;

  /// The output being connected, while a cable is in hand.
  int? get connecting => _canvas?._connecting;

  void zoom(double factor) => _canvas?.zoom(factor);
  void fit() => _canvas?.fit();
  void cancelConnection() => _canvas?._cancelConnection();

  /// The part of the patch on screen, in canvas coordinates.
  Rect? get visible {
    final box = _canvas?._viewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return MatrixUtils.transformRect(
        Matrix4.inverted(view.value), Offset.zero & box.size);
  }

  /// Pans so [scene] (a canvas point) sits in the middle of the free area.
  void centerOn(Offset scene) {
    final box = _canvas?._viewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final area = fitPadding.deflateRect(Offset.zero & box.size);
    final scale = this.scale;
    view.value = Matrix4.identity()
      ..translateByDouble(area.center.dx - scene.dx * scale,
          area.center.dy - scene.dy * scale, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// How far in the view is zoomed (1 = 100%).
  double get scale => view.value.storage[0];

  void _changed() => notifyListeners();

  @override
  void dispose() {
    view.dispose();
    super.dispose();
  }
}

class _PatchCanvasState extends State<PatchCanvas> {
  static const _extent = 6000.0;
  static const _width = patchNodeWidth;
  static const _height = patchNodeHeight;

  /// Sockets reach this far past the card's edges (their touch area).
  static const _reach = 18.0;

  /// The colour band with the kind's icon: in from the left edge, and
  /// wrapping a little past the top and bottom.
  static const _bandLeft = 10.0;
  static const _bandWidth = 52.0;
  static const _bandOverhang = 2.0;
  final _ownView = TransformationController();
  TransformationController get _view => widget.controller?.view ?? _ownView;
  final _viewport = GlobalKey();
  int? _connectingId;
  int? get _connecting => _connectingId;
  set _connecting(int? id) {
    if (id == _connectingId) return;
    _connectingId = id;
    widget.controller?._changed();
  }

  void _cancelConnection() => setState(() {
        _connecting = null;
        _pointer = null;
      });

  @override
  void initState() {
    super.initState();
    widget.controller?._canvas = this;
    // Floating panels cover the edges: start with the patch's corner in
    // the clear area rather than under them.
    final pad = widget.controller?.fitPadding;
    if (pad != null && _view.value.isIdentity()) {
      _view.value = Matrix4.translationValues(
          math.max(0, pad.left - 16), math.max(0, pad.top - 16), 0);
    }
  }

  @override
  void didUpdateWidget(PatchCanvas old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._canvas == this) old.controller!._canvas = null;
      widget.controller?._canvas = this;
    }
  }
  Offset? _pointer;
  Offset _grab = Offset.zero;
  Map<int, Offset> _routePositions = {};
  List<(int, int)> _routeEdges = [];
  List<Path> _routes = [];

  List<(int, int)> get _edges => [
        for (final node in widget.document.nodes)
          for (final source in node['inputs'] as List)
            (source as int, node['id'] as int),
      ];

  List<Path> routesFor(Map<int, Offset> positions, List<(int, int)> edges) {
    if (_routePositions.length != positions.length ||
        positions.entries.any((e) => _routePositions[e.key] != e.value) ||
        _routeEdges.length != edges.length ||
        Iterable<int>.generate(edges.length)
            .any((i) => _routeEdges[i] != edges[i])) {
      _routePositions = Map.of(positions);
      _routeEdges = List.of(edges);
      _routes = [
        for (final edge in edges) routePatchCable(positions, edge.$1, edge.$2),
      ];
    }
    return _routes;
  }

  @override
  void dispose() {
    if (widget.controller?._canvas == this) widget.controller!._canvas = null;
    _ownView.dispose();
    super.dispose();
  }

  Offset world(Offset global) {
    final box = _viewport.currentContext!.findRenderObject()! as RenderBox;
    return _view.toScene(box.globalToLocal(global));
  }

  void zoom(double factor) {
    final box = _viewport.currentContext!.findRenderObject()! as RenderBox;
    final center = box.size.center(Offset.zero);
    final scene = _view.toScene(center);
    // The x scale: the view never scales z, so getMaxScaleOnAxis would
    // never report less than 1 and zoom out would stop after one step.
    final scale = (_view.value.storage[0] * factor).clamp(.02, 2.0);
    _view.value = Matrix4.identity()
      ..translateByDouble(
          center.dx - scene.dx * scale, center.dy - scene.dy * scale, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  void fit() {
    final box = _viewport.currentContext!.findRenderObject()! as RenderBox;
    if (widget.document.nodes.isEmpty) return;
    final arranged = arrangePatchNodes(widget.document.nodes);
    if (arranged.entries
        .any((entry) => widget.document.positions[entry.key] != entry.value)) {
      widget.onMoveStart();
      setState(() {
        widget.document.positions
          ..clear()
          ..addAll(arranged);
      });
      widget.controller?._changed();
    }
    final positions =
        widget.document.nodes.map((n) => widget.document.positions[n['id']]!);
    if (positions.isEmpty) return;
    var bounds = Rect.fromLTRB(
        positions.map((p) => p.dx).reduce(math.min),
        positions.map((p) => p.dy).reduce(math.min),
        positions.map((p) => p.dx).reduce(math.max) + _width,
        positions.map((p) => p.dy).reduce(math.max) + _height);
    for (final route in routesFor(arranged, _edges)) {
      bounds = bounds.expandToInclude(route.getBounds());
    }
    bounds = bounds.inflate(24);
    final left = bounds.left, top = bounds.top;
    final right = bounds.right, bottom = bounds.bottom;
    // The free area: the whole viewport, less what floating panels cover
    // (unless they would leave too little to show anything).
    var area = Offset.zero & box.size;
    final padded = (widget.controller?.fitPadding ?? EdgeInsets.zero)
        .deflateRect(area);
    if (padded.width >= 120 && padded.height >= 80) area = padded;
    final scale = math
        .min(area.width / (right - left), area.height / (bottom - top))
        .clamp(.02, 1.0);
    _view.value = Matrix4.identity()
      ..translateByDouble(
          area.left + (area.width - (right - left) * scale) / 2 - left * scale,
          area.top + (area.height - (bottom - top) * scale) / 2 - top * scale,
          0,
          1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  Widget socket(int id, bool output) {
    final active = output && _connecting == id;
    final icon = Container(
        width: _reach * 2,
        height: _reach * 2,
        alignment: Alignment.center,
        child: Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: output
                ? (active ? Aero.c.highlight : Aero.c.inkSoft)
                : Aero.c.canvas,
            border: Border.all(
                color: active ? Aero.c.highlight : Aero.c.inkSoft, width: 2.5),
          ),
        ));
    if (output) {
      return Draggable<int>(
        key: ValueKey('patch-output-$id'),
        data: id,
        feedback: Material(
            color: Colors.transparent,
            child: Icon(Icons.radio_button_checked,
                color: Aero.c.highlight, size: 32)),
        onDragStarted: () => setState(() => _connecting = id),
        onDragUpdate: (details) =>
            setState(() => _pointer = world(details.globalPosition)),
        onDragEnd: (_) => setState(() {
          _connecting = null;
          _pointer = null;
        }),
        child: Tooltip(
            message: 'Output $id: drag to an input, or tap then tap an input',
            child: GestureDetector(
                onTap: () => setState(() {
                      _connecting = active ? null : id;
                      _pointer = null;
                    }),
                child: icon)),
      );
    }
    return DragTarget<int>(
      key: ValueKey('patch-input-$id'),
      onWillAcceptWithDetails: (details) =>
          widget.document.connectionError(details.data, id) == null,
      onAcceptWithDetails: (details) => widget.onConnect(details.data, id),
      builder: (context, candidates, rejected) => Tooltip(
          message: 'Input $id',
          child: InkWell(
            onTap: () {
              if (_connecting != null) widget.onConnect(_connecting!, id);
              setState(() {
                _connecting = null;
                _pointer = null;
              });
            },
            child: DecoratedBox(
                decoration: BoxDecoration(
                    color: candidates.isEmpty
                        ? Colors.transparent
                        : Aero.c.accentDeep,
                    borderRadius: BorderRadius.circular(20)),
                child: icon),
          )),
    );
  }

  /// One node: the card (drag to move, tap to edit) with its sockets on
  /// the edges.
  Widget _node(Map node, BoardView view, Map<int, Offset> positions,
      double canvasWidth, double canvasHeight) {
    final doc = widget.document;
    final id = node['id'] as int;
    final type = node['processor']['type'];
    final face = nodeFace(doc, node, view: view);
    final selected = widget.selected == id;
    final card = Opacity(
      opacity: face.on ? 1 : .55,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: Aero.c.surfaceAlt,
          border: Border.all(
              color:
                  selected ? Aero.c.highlight : face.color.withValues(alpha: .9),
              width: selected ? 2.5 : 1.5),
          boxShadow: selected
              ? [BoxShadow(color: Aero.c.highlight.withAlpha(0x66), blurRadius: 14)]
              : null,
        ),
        child: Row(children: [
          // Room for the band (drawn over the card, below).
          const SizedBox(width: _bandLeft + _bandWidth + 10),
          Expanded(
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(face.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Aero.c.ink,
                              fontWeight: FontWeight.w900,
                              fontSize: 13,
                              letterSpacing: .6)),
                    ),
                    if (face.number != null) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                            color: Aero.c.highlight,
                            borderRadius: BorderRadius.circular(8)),
                        child: Text('#${face.number}',
                            style: TextStyle(
                                color: Aero.c.surface,
                                fontSize: 10,
                                fontWeight: FontWeight.w900)),
                      ),
                    ],
                  ]),
                  if (face.summary.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(face.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Aero.c.inkSoft, fontSize: 10.5)),
                  ],
                ]),
          ),
          if (face.switchable)
            Padding(
              padding: const EdgeInsets.all(10),
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: face.on ? Aero.c.highlight : Aero.c.surfaceAlt,
                  boxShadow: face.on
                      ? [BoxShadow(color: Aero.c.highlight, blurRadius: 6)]
                      : null,
                ),
              ),
            )
          else
            const SizedBox(width: 12),
        ]),
      ),
    );
    // The kind's colour as a band around the node: full height, a few
    // pixels in from the left, wrapping over the top and bottom edges.
    final band = Positioned(
      left: _bandLeft,
      top: -_bandOverhang,
      bottom: -_bandOverhang,
      width: _bandWidth,
      child: IgnorePointer(
        child: Opacity(
          opacity: face.on ? 1 : .55,
          child: Container(
            decoration: BoxDecoration(
              // Lighter across the middle, darker where it turns over the
              // edges: it reads as wrapping round.
              gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.lerp(face.color, Colors.black, .35)!,
                    Color.lerp(face.color, Colors.white, .16)!,
                    face.color,
                    Color.lerp(face.color, Colors.black, .4)!,
                  ],
                  stops: const [
                    0,
                    .14,
                    .82,
                    1
                  ]),
              border: Border.symmetric(
                  vertical: BorderSide(
                      color: Color.lerp(face.color, Colors.black, .45)!)),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 4,
                    offset: Offset(2, 0))
              ],
            ),
            alignment: Alignment.center,
            child: Icon(face.icon, size: 32, color: Colors.white),
          ),
        ),
      ),
    );
    return Stack(clipBehavior: Clip.none, children: [
      Positioned(
        left: _reach,
        top: 0,
        width: _width,
        height: _height,
        child: Semantics(
          label: widget.label(node),
          child: Draggable<Offset>(
            key: ValueKey('patch-handle-$id'),
            data: doc.positions[id],
            onDragStarted: widget.onMoveStart,
            feedback: const SizedBox.shrink(),
            dragAnchorStrategy: (_, __, global) {
              // The node can be gone or renamed by the time a drag starts
              // (the engine reloaded the rig): grab it where it is drawn.
              _grab = world(global) -
                  (doc.positions[id] ?? positions[id] ?? world(global));
              return Offset.zero;
            },
            onDragUpdate: (d) {
              // Removed mid-drag: nothing to move.
              if (!doc.nodes.any((n) => n['id'] == id)) return;
              setState(() {
                final position = world(d.globalPosition) - _grab;
                doc.positions[id] = Offset(
                    position.dx.clamp(16, canvasWidth - _width - 16),
                    position.dy.clamp(16, canvasHeight - _height - 16));
              });
              widget.controller?._changed();
            },
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onSelect(id),
                  child:
                      Stack(clipBehavior: Clip.none, children: [card, band])),
            ),
          ),
        ),
      ),
      if (type != 'input')
        Positioned(
            left: 0, top: _height / 2 - _reach, child: socket(id, false)),
      if (type != 'output')
        Positioned(
            right: 0, top: _height / 2 - _reach, child: socket(id, true)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    for (var i = 0; i < doc.nodes.length; i++) {
      final id = doc.nodes[i]['id'] as int;
      doc.positions.putIfAbsent(
          id,
          () => Offset(
              32 + (i % 8) * patchColumnPitch, 32 + (i ~/ 8) * patchRowPitch));
    }
    final positions = <int, Offset>{
      for (final node in doc.nodes)
        node['id'] as int: doc.positions[node['id']]!,
    };
    final routes = routesFor(positions, _edges);
    final view = BoardView.fromDocument(doc.data);
    var canvasWidth = positions.values.fold(
        _extent, (size, position) => math.max(size, position.dx + _width + 32));
    var canvasHeight = positions.values.fold(_extent,
        (size, position) => math.max(size, position.dy + _height + 32));
    for (final route in routes) {
      final bounds = route.getBounds();
      canvasWidth = math.max(canvasWidth, bounds.right + 32);
      canvasHeight = math.max(canvasHeight, bounds.bottom + 32);
    }
    final viewer = InteractiveViewer(
      key: _viewport,
      transformationController: _view,
      constrained: false,
      minScale: .02,
      maxScale: 2,
      boundaryMargin: const EdgeInsets.all(double.infinity),
      alignment: Alignment.topLeft,
      child: SizedBox(
          width: canvasWidth,
          height: canvasHeight,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned.fill(
                child: IgnorePointer(
                    child: CustomPaint(
                        painter: _PatchCablePainter(
                            positions, routes, _connecting, _pointer)))),
            for (final node in doc.nodes)
              Positioned(
                  key: ValueKey('patch-node-${node['id']}'),
                  left: positions[node['id']]!.dx - _reach,
                  top: positions[node['id']]!.dy,
                  width: _width + _reach * 2,
                  height: _height,
                  child: _node(
                      node as Map, view, positions, canvasWidth, canvasHeight)),
          ])),
    );
    // Floating layout: edge to edge over the backdrop; the editor's pills
    // hold the zoom buttons and the hint.
    if (widget.controller != null) return ClipRect(child: viewer);
    return Column(children: [
      Row(children: [
        IconButton(
            tooltip: 'Zoom out',
            onPressed: () => zoom(1 / 1.2),
            icon: const Icon(Icons.remove)),
        IconButton(
            tooltip: 'Zoom in',
            onPressed: () => zoom(1.2),
            icon: const Icon(Icons.add)),
        IconButton(
            tooltip: 'Fit patch',
            onPressed: fit,
            icon: const Icon(Icons.fit_screen)),
        Expanded(
            child: Text(
                _connecting == null
                    ? 'Drag a node to move it • drag from an output dot to an input to connect • tap a node to edit'
                    : 'Choose an input socket',
                style: TextStyle(color: Aero.c.inkSoft, fontSize: 12))),
        if (_connecting != null)
          IconButton(
              tooltip: 'Cancel connection',
              onPressed: _cancelConnection,
              icon: const Icon(Icons.close)),
      ]),
      Expanded(
          child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ColoredBox(color: Aero.c.canvas, child: viewer))),
    ]);
  }
}

class _PatchCablePainter extends CustomPainter {
  const _PatchCablePainter(
      this.positions, this.routes, this.connecting, this.pointer);
  final Map<int, Offset> positions;
  final List<Path> routes;
  final int? connecting;
  final Offset? pointer;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Aero.c.accent
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    void cable(Offset start, Offset end) {
      final reach = math.max(60.0, (end.dx - start.dx).abs() * .45);
      canvas.drawPath(
          Path()
            ..moveTo(start.dx, start.dy)
            ..cubicTo(start.dx + reach, start.dy, end.dx - reach, end.dy,
                end.dx, end.dy),
          paint);
    }

    final outline = Paint()
      ..color = Aero.c.canvas
      ..strokeWidth = 7
      ..style = PaintingStyle.stroke;
    for (final route in routes) {
      canvas.drawPath(route, outline);
      canvas.drawPath(route, paint);
    }
    final from = positions[connecting];
    if (from != null && pointer != null) {
      paint.color = Aero.c.highlight;
      cable(from + patchOutputAnchor, pointer!);
    }
  }

  @override
  bool shouldRepaint(covariant _PatchCablePainter oldDelegate) => true;
}
