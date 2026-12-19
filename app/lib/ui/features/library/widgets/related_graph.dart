import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';
import '../view_models/literature_graph.dart';

const _arrowLength = 10.0;

/// The inspector and the compact item sheet share the same graph. Only
/// reachable items enter the drawing, regardless of the current list filter.
class RelatedGraph extends StatefulWidget {
  const RelatedGraph({
    super.key,
    required this.vm,
    required this.item,
    required this.onOpen,
  });

  final LibraryViewModel vm;
  final LiteratureItem item;
  final ValueChanged<LiteratureItem> onOpen;

  @override
  State<RelatedGraph> createState() => _RelatedGraphState();
}

class _RelatedGraphState extends State<RelatedGraph> {
  LibraryViewModel get vm => widget.vm;
  late List<LiteratureItem> _library;
  Future<List<DocLinkModel>>? _request;
  List<DocLinkModel>? _manual;
  late LiteratureGraph _graph;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    vm.citations.addListener(_update);
    _load();
  }

  @override
  void didUpdateWidget(RelatedGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vm != vm) {
      oldWidget.vm.citations.removeListener(_update);
      vm.citations.addListener(_update);
    }
    if (oldWidget.item != widget.item ||
        oldWidget.vm != vm ||
        !identical(_library, vm.allItems) ||
        !identical(_request, vm.graphLinks())) {
      _load();
    }
  }

  @override
  void dispose() {
    vm.citations.removeListener(_update);
    super.dispose();
  }

  void _load({bool refresh = false}) {
    _library = vm.allItems;
    unawaited(vm.citations.load(_library, widget.item, refresh: refresh));
    final request = vm.graphLinks(refresh: refresh);
    if (!identical(request, _request)) {
      _request = request;
      _manual = null;
      _failed = false;
      _readLinks(request);
    }
    _update();
  }

  Future<void> _readLinks(Future<List<DocLinkModel>> request) async {
    try {
      final links = await request;
      if (!mounted || request != _request) return;
      _manual = links;
    } catch (e) {
      if (!mounted || request != _request) return;
      _failed = true;
      debugPrint('Could not read manual relations: $e');
    }
    _update();
  }

  void _update() {
    setState(() {
      _graph = LiteratureGraph(
        root: widget.item,
        lookup: vm.findItemById,
        citations: vm.citations,
        links: _manual ?? const [],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final scan = vm.citations;
    final busy = scan.busy || (_manual == null && !_failed);
    final failed = scan.failed || _failed;
    return ColoredBox(
      color: PasteColors.surface,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12, right: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    failed
                        ? '部分关系读取失败'
                        : scan.busy
                        ? '正在分析引用  ${scan.completed} / ${scan.total}'
                        : '${_graph.nodes.length} 个条目  ·  ${_graph.edges.length} 条连线',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: failed
                          ? PasteColors.crimson
                          : PasteColors.inkMuted,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '重新匹配关系',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: busy ? null : () => _load(refresh: true),
                ),
              ],
            ),
          ),
          if (busy)
            LinearProgressIndicator(
              minHeight: 2,
              value: scan.busy && scan.total != 0
                  ? scan.completed / scan.total
                  : null,
            )
          else
            const Divider(height: 1),
          Expanded(
            child: GraphViewport(
              key: ValueKey(widget.item.id),
              graph: _graph,
              onOpen: widget.onOpen,
            ),
          ),
          if (!busy && !failed && _graph.edges.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 2, 8, 12),
              child: Text(
                '暂无关系，可在「相关」中添加关联',
                style: TextStyle(fontSize: 12, color: PasteColors.inkMuted),
              ),
            ),
        ],
      ),
    );
  }
}

/// The transform maps graph points to logical screen pixels. Node drags
/// change one graph point; all other gestures act on the camera.
class GraphViewport extends StatefulWidget {
  const GraphViewport({super.key, required this.graph, required this.onOpen});
  final LiteratureGraph graph;
  final ValueChanged<LiteratureItem> onOpen;

  @override
  State<GraphViewport> createState() => _GraphViewportState();
}

class _GraphViewportState extends State<GraphViewport> {
  late List<Offset> _points = widget.graph.layout();
  Size _size = Size.zero;
  Offset _pan = Offset.zero;
  double _zoom = 1;
  double _stretch = 1;
  double _lastScale = 1;
  int? _drag;
  int? _hover;
  int? _selected;
  bool _changed = false;

  @override
  void didUpdateWidget(GraphViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.graph, widget.graph)) return;
    final layout = widget.graph.layout();
    // Citation batches can reorder the nodes while a finger is still down.
    int? remap(int? index) {
      if (index == null) return null;
      final id = oldWidget.graph.nodes[index].id;
      final next = widget.graph.nodes.indexWhere((item) => item.id == id);
      return next < 0 ? null : next;
    }

    _selected = remap(_selected);
    _drag = remap(_drag);
    if (_changed) {
      // The citation scan reports batches. Preserve any manual layout and
      // don't move the camera while someone is exploring the graph.
      final previous = {
        for (final (i, item) in oldWidget.graph.nodes.indexed)
          item.id: _points[i],
      };
      for (final (i, item) in widget.graph.nodes.indexed) {
        layout[i] = previous[item.id] ?? layout[i];
      }
    }
    _points = layout;
    _hover = null;
    if (!_changed) _fit();
  }

  void _fit() {
    if (_size.isEmpty) return;
    final bounds = _points.fold(
      Rect.fromPoints(_points.first, _points.first),
      (r, p) => r.expandToInclude(Rect.fromPoints(p, p)),
    );
    // Arrange rings as ellipses to use the height of a narrow inspector.
    // Keep this aspect ratio fixed while the user zooms and moves nodes.
    final sx = math.min(
      1.5,
      math.max(1, _size.width - 112) / math.max(1, bounds.width),
    );
    final sy = math.min(
      1.5,
      math.max(1, _size.height - 118) / math.max(1, bounds.height),
    );
    _stretch = (sy / sx).clamp(.55, 3.5);
    _zoom = math.min(sx, sy / _stretch);
    _pan = _size.center(Offset.zero) - _project(bounds.center);
    _changed = false;
  }

  Offset _project(Offset point) => point.scale(_zoom, _zoom * _stretch);

  void _zoomAt(Offset focus, double factor, {Offset delta = Offset.zero}) {
    final scale = (_zoom * factor).clamp(.00001, 6.0);
    _pan = focus - (focus - delta - _pan) * (scale / _zoom);
    _zoom = scale;
    _changed = true;
  }

  void _scroll(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      if (!mounted) return;
      setState(
        () => _zoomAt(
          e.localPosition,
          math.exp((-e.scrollDelta.dy / 360).clamp(-1, 1)),
        ),
      );
    });
  }

  void _move(ScaleUpdateDetails d) {
    setState(() {
      if (d.pointerCount > 1) _drag = null;
      if (_drag case final i?) {
        _points[i] += d.focalPointDelta.scale(
          1 / _zoom,
          1 / (_zoom * _stretch),
        );
        _changed = true;
      } else {
        _zoomAt(
          d.localFocalPoint,
          d.scale / _lastScale,
          delta: d.focalPointDelta,
        );
      }
      _lastScale = d.scale;
    });
  }

  Widget _button(String label, IconData icon, VoidCallback action) =>
      IconButton(
        tooltip: label,
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 17),
        onPressed: () => setState(action),
      );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              if (_size != c.biggest) {
                final old = _size;
                _size = c.biggest;
                if (_changed) {
                  _pan += _size.center(Offset.zero) - old.center(Offset.zero);
                } else {
                  _fit();
                }
              }
              final positions = [
                for (final point in _points) _project(point) + _pan,
              ];
              final graph = widget.graph;
              final radius = [
                for (final (i, d) in graph.degree.indexed)
                  i == 0
                      ? 10.0
                      : (5 + math.sqrt(d)).clamp(6.0, 10.0) *
                            _zoom.clamp(.6, 1.0),
              ];
              return ClipRect(
                child: Listener(
                  onPointerSignal: _scroll,
                  onPointerUp: (_) => _drag = null,
                  onPointerCancel: (_) => _drag = null,
                  child: RawGestureDetector(
                    behavior: HitTestBehavior.opaque,
                    gestures: {
                      TapGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            TapGestureRecognizer
                          >(
                            TapGestureRecognizer.new,
                            (tap) =>
                                tap.onTap = () =>
                                    setState(() => _selected = null),
                          ),
                      ScaleGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            ScaleGestureRecognizer
                          >(ScaleGestureRecognizer.new, (scale) {
                            // A drawer claims horizontal drags at touch slop.
                            // Scale normally waits for twice that distance, so
                            // claim the drag earlier only within this viewport.
                            final slop =
                                MediaQuery.gestureSettingsOf(context)
                                    .touchSlop ??
                                kTouchSlop;
                            scale
                              ..gestureSettings = DeviceGestureSettings(
                                touchSlop: math.min(4.0, slop / 3),
                              )
                              ..dragStartBehavior = DragStartBehavior.down
                              ..onStart = (_) {
                                _lastScale = 1;
                              }
                              ..onUpdate = _move;
                          }),
                    },
                    child: CustomPaint(
                      painter: _Connections(
                        graph.edges,
                        positions,
                        radius,
                        _hover,
                        _selected,
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [..._nodes(positions)],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const Divider(height: 1),
        ColoredBox(
          color: PasteColors.toolbarBg,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: DefaultTextStyle.merge(
                      style: const TextStyle(
                        fontSize: 12,
                        color: PasteColors.inkMuted,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CustomPaint(
                            size: Size(20, 12),
                            painter: _RelationMark(),
                          ),
                          SizedBox(width: 4),
                          Text('引用'),
                          SizedBox(width: 12),
                          CustomPaint(
                            size: Size(18, 12),
                            painter: _RelationMark(manual: true),
                          ),
                          SizedBox(width: 4),
                          Text('手动关联'),
                        ],
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _button(
                      '缩小图谱',
                      Icons.remove_rounded,
                      () => _zoomAt(_size.center(Offset.zero), .8),
                    ),
                    _button('适配图谱', Icons.fit_screen_outlined, _fit),
                    _button(
                      '放大图谱',
                      Icons.add_rounded,
                      () => _zoomAt(_size.center(Offset.zero), 1.25),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Rect? _titleRect(
    Offset p,
    List<Rect> occupied,
    bool preferAbove,
    bool root,
    double height,
  ) {
    final width = math.min(root ? 206.0 : 148.0, _size.width - 12);
    if (width < 40) return null;
    // Leave room for an incoming arrow even on a vertical connection.
    final gap = (root ? 18.0 : 12.0) + _arrowLength;
    Rect? best;
    for (final above in [preferAbove, !preferAbove]) {
      final top = above ? p.dy - height - gap : p.dy + gap;
      if (top < 0 || top + height > _size.height) continue;
      var left = 5.0, right = _size.width - 5;
      for (final box in occupied) {
        if (box.bottom < top || box.top > top + height) continue;
        if (box.center.dx < p.dx) {
          left = math.max(left, box.right + 3);
        } else {
          right = math.min(right, box.left - 3);
        }
        if (right - left < 65 || p.dx < left || p.dx > right) break;
      }
      final w = math.min(width, right - left);
      if (w < 65 || p.dx < left || p.dx > right) continue;
      final x = math.max(left, math.min(p.dx - w / 2, right - w));
      final rect = Rect.fromLTWH(x, top, w, height);
      if (w >= width * .86) return rect;
      if (best == null || w > best.width) best = rect;
    }
    if (best != null || !root) return best;
    return Rect.fromLTWH(
      (p.dx - width / 2).clamp(5, _size.width - width - 5),
      p.dy + height + gap < _size.height ? p.dy + gap : p.dy - height - gap,
      width,
      height,
    );
  }

  Iterable<Widget> _nodes(List<Offset> positions) sync* {
    final targetSize = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => 44.0,
      _ => 30.0,
    };
    final visible = (Offset.zero & _size).inflate(15);
    final lineHeight =
        (MediaQuery.textScalerOf(context).scale(12) * 1.22).ceilToDouble() + 1;
    final occupied = [
      for (final p in positions)
        if (visible.contains(p)) Rect.fromCircle(center: p, radius: 12),
    ];
    // Preserve the layout of other labels when a title expands. Draw the
    // selected node last so its full title stays readable in dense regions.
    Widget? selectedNode;
    for (final (i, position) in positions.indexed) {
      if (!visible.contains(position)) continue;
      final item = widget.graph.nodes[i];
      final name = item.title.trim();
      final title = name.isEmpty ? '未命名条目' : name;
      final selected = i == _selected;
      final primary = i == 0 || _hover == i;
      // Try a single line in tight gaps before deferring a title until zoom.
      int lines = i == 0 ? 3 : 2;
      Rect? rect;
      while (lines > 0) {
        rect = _titleRect(
          position,
          occupied,
          position.dy < positions.first.dy,
          i == 0,
          lines * lineHeight,
        );
        if (rect != null) break;
        lines--;
      }
      if (rect != null) occupied.add(rect);
      final dot = Rect.fromCenter(
        center: position,
        width: targetSize,
        height: targetSize,
      );
      final area = selected
          ? Offset.zero & _size
          : rect == null
          ? dot
          : dot.expandToInclude(rect);
      final node = Positioned.fromRect(
        key: ValueKey(item.id),
        rect: area,
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          hitTestBehavior: HitTestBehavior.deferToChild,
          onEnter: (_) => setState(() => _hover = i),
          onExit: (_) {
            if (_hover == i) setState(() => _hover = null);
          },
          child: Listener(
            onPointerDown: (_) => _drag = i,
            child: Semantics(
              selected: selected,
              label: rect == null && !selected ? title : null,
              child: GestureDetector(
                onTap: () => setState(() => _selected = i),
                onDoubleTap: () => widget.onOpen(item),
                child: Stack(
                  children: [
                    Positioned.fromRect(
                      rect: dot.shift(-area.topLeft),
                      child: ColoredBox(
                        key: ValueKey('graph-node-${item.id}'),
                        color: Colors.transparent,
                      ),
                    ),
                    if (selected)
                      Positioned.fill(
                        child: CustomSingleChildLayout(
                          delegate: _TitleLayout(
                            position,
                            preferBelow: rect == null || rect.top > position.dy,
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: Text(
                              title,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.3,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0,
                                backgroundColor: PasteColors.surface,
                                color: PasteColors.accent,
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (rect != null)
                      Positioned.fromRect(
                        rect: rect.shift(-area.topLeft),
                        child: Align(
                          alignment: rect.top < position.dy
                              ? Alignment.bottomCenter
                              : Alignment.topCenter,
                          child: Text(
                            title,
                            maxLines: lines,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.22,
                              letterSpacing: 0,
                              backgroundColor: PasteColors.surface,
                              fontWeight: primary
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: primary
                                  ? PasteColors.accent
                                  : PasteColors.ink,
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
      if (selected) {
        selectedNode = node;
      } else {
        yield node;
      }
    }
    if (selectedNode != null) yield selectedNode;
  }
}

/// Keep the expanded title next to its node without moving the graph.
class _TitleLayout extends SingleChildLayoutDelegate {
  const _TitleLayout(this.point, {required this.preferBelow});

  final Offset point;
  final bool preferBelow;
  static const _gap = 18.0 + _arrowLength;
  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final size = constraints.biggest;
    final room = math.max(point.dy, size.height - point.dy);
    return BoxConstraints(
      maxWidth: (size.width - 2 * _margin).clamp(0.0, 360.0),
      maxHeight: math.max(0, room - _margin - _gap),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: point,
    preferBelow: preferBelow,
    margin: _margin,
    verticalOffset: _gap,
  );

  @override
  bool shouldRelayout(_TitleLayout oldDelegate) =>
      point != oldDelegate.point || preferBelow != oldDelegate.preferBelow;
}

class _Connections extends CustomPainter {
  const _Connections(
    this.edges,
    this.positions,
    this.radius,
    this.hover,
    this.selected,
  );
  final List<LiteratureEdge> edges;
  final List<Offset> positions;
  final List<double> radius;
  final int? hover;
  final int? selected;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..strokeCap = StrokeCap.round;
    final viewport = (Offset.zero & size).inflate(16);
    final active = hover ?? selected;
    bool primary(int i) => i == 0 || i == hover || i == selected;
    // Keep arrowheads outside the highlight ring.
    double inset(int i) => radius[i] + (primary(i) ? 7 : 2);
    for (final edge in edges) {
      final a = positions[edge.from], b = positions[edge.to];
      if (!Rect.fromPoints(a, b).inflate(8).overlaps(viewport)) continue;
      final delta = b - a;
      final distance = delta.distance;
      final from = inset(edge.from), to = inset(edge.to);
      if (distance <= from + to) continue;
      final dir = delta / distance;
      final highlighted = active == edge.from || active == edge.to;
      final alpha = highlighted
          ? 1.0
          : active == null
          ? .72
          : .16;
      paint.strokeWidth = highlighted ? 2 : 1.3;

      _drawConnection(
        canvas,
        size,
        paint,
        a + dir * from,
        dir,
        distance - from - to,
        forward: edge.forward,
        reverse: edge.reverse,
        manual: edge.manual,
        alpha: alpha,
      );
    }
    for (final (i, p) in positions.indexed) {
      if (!viewport.contains(p)) continue;
      if (i == selected) {
        canvas.drawCircle(p, radius[i] + 6, paint..color = PasteColors.accent);
      }
      if (primary(i)) {
        canvas.drawCircle(
          p,
          radius[i] + 5,
          paint..color = PasteColors.accentSoft,
        );
      }
      canvas.drawCircle(p, radius[i] + 1.4, paint..color = PasteColors.surface);
      canvas.drawCircle(
        p,
        radius[i],
        paint..color = primary(i) ? PasteColors.accent : PasteColors.inkMuted,
      );
    }
  }

  @override
  bool shouldRepaint(_Connections old) =>
      old.positions != positions ||
      old.hover != hover ||
      old.selected != selected ||
      old.edges != edges;
}

class _RelationMark extends CustomPainter {
  const _RelationMark({this.manual = false});

  final bool manual;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    _drawConnection(
      canvas,
      size,
      paint,
      size.centerLeft(Offset.zero),
      const Offset(1, 0),
      size.width,
      forward: !manual,
      manual: manual,
    );
  }

  @override
  bool shouldRepaint(_RelationMark old) => old.manual != manual;
}

// A single solid line carries both citation directions. A manual association
// can run alongside it, independently of which paper was discovered first.
void _drawConnection(
  Canvas canvas,
  Size size,
  Paint paint,
  Offset start,
  Offset dir,
  double length, {
  required bool forward,
  bool reverse = false,
  required bool manual,
  double alpha = 1,
}) {
  final citation = forward || reverse;
  final normal = Offset(-dir.dy, dir.dx);
  if (citation) {
    paint.color = PasteColors.accent.withValues(alpha: alpha);
    final a = manual ? start - normal * 3 : start;
    final b = a + dir * length;
    canvas.drawLine(a, b, paint);
    final arrowSize = math.min(_arrowLength, length * .4);
    final wing = normal * (arrowSize * .46);
    void arrow(Offset tip, Offset direction) {
      final base = tip - direction * arrowSize;
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(base.dx + wing.dx, base.dy + wing.dy)
          ..lineTo(base.dx - wing.dx, base.dy - wing.dy)
          ..close(),
        paint,
      );
    }

    if (forward) arrow(b, dir);
    if (reverse) arrow(a, -dir);
  }
  if (!manual) return;
  paint.color = PasteColors.emerald.withValues(alpha: alpha);
  final origin = citation ? start + normal * 3 : start;
  // Bound dash generation by the visible part of even highly zoomed edges.
  final axis = dir.dx.abs() >= dir.dy.abs();
  final value = axis ? origin.dx : origin.dy;
  final step = axis ? dir.dx : dir.dy;
  final low = (-16 - value) / step;
  final high = ((axis ? size.width : size.height) + 16 - value) / step;
  final first = math.max(0.0, math.min(low, high));
  final last = math.min(length, math.max(low, high));
  final period = length < 30 ? 6.0 : 9.0;
  for (double d = (first / period).floor() * period; d < last; d += period) {
    canvas.drawLine(
      origin + dir * d,
      origin + dir * math.min(d + period / 2, length),
      paint,
    );
  }
}
