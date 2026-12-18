import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerSignalEvent;
import 'package:material_ui/material_ui.dart';

import '../view_models/canvas_view_model.dart';

/// A scrollbar for the canvas camera. The PDF, its margins and any inserted
/// sheets all share the same coordinate system, including at non-unit zoom.
class ReaderScrollbar extends StatefulWidget {
  const ReaderScrollbar({
    super.key,
    required this.vm,
    required this.viewportSize,
    required this.stopWheel,
    required this.onPointerSignal,
    required this.child,
  });

  final CanvasViewModel vm;
  final Size viewportSize;
  final VoidCallback stopWheel;
  final ValueChanged<PointerSignalEvent> onPointerSignal;
  final Widget child;

  @override
  State<ReaderScrollbar> createState() => _ReaderScrollbarState();
}

class _ReaderScrollbarState extends State<ReaderScrollbar> {
  static const _inset = 5.0;
  static const _pagePadding = 20.0;
  Timer? _idle;
  bool _visible = true;
  bool _hover = false;
  int? _pointer;
  double _grab = 0;
  late double _lastY;
  late double _lastZoom;
  double _top = 0;
  double _bottom = 0;
  Object? _strokes;
  String? _sheet;
  double _inkTop = 0;
  double _inkBottom = 0;

  bool get _expanded => _hover || _pointer != null;

  // Infinite note pages share (0, 0) but each has its own camera and content.
  // Give a blank sheet room in both directions. As the user explores, keep
  // visited positions in range, without scanning every stroke on every pan.
  void _updateRange() {
    final vm = widget.vm;
    final layout = vm.layout;
    final active = layout.activeSheet;
    if (active == null) {
      _sheet = null;
      _top = layout.pages.first.sheetWorldRect.y * vm.zoom - _pagePadding;
      _bottom = layout.pages.last.sheetWorldRect.maxY * vm.zoom + _pagePadding;
      return;
    }
    final id = layout.pages[active].id;
    final height = widget.viewportSize.height;
    if (_sheet != id || _lastZoom != vm.zoom) {
      _sheet = id;
      _strokes = null;
      _top = -height;
      _bottom = 2 * height;
    }
    if (!identical(_strokes, vm.canvas.strokes)) {
      _strokes = vm.canvas.strokes;
      _inkTop = _inkBottom = 0;
      for (final stroke in vm.canvas.strokes) {
        if (stroke.pageIndex != active) continue;
        _inkTop = math.min(_inkTop, stroke.bbox.y);
        _inkBottom = math.max(_inkBottom, stroke.bbox.maxY);
      }
    }
    var minY = _inkTop;
    var maxY = _inkBottom;
    for (final image in vm.canvas.images) {
      if (image.pageIndex != active) continue;
      minY = math.min(minY, image.yPt);
      maxY = math.max(maxY, image.yPt + image.heightPt);
    }
    for (final note in vm.canvas.notes) {
      if (note.pageIndex != active) continue;
      minY = math.min(minY, note.anchor.yPt);
      maxY = math.max(maxY, note.anchor.yPt + vm.noteHeightPt(note));
    }
    _top = math.min(_top, math.min(-height, minY * vm.zoom - _pagePadding));
    _bottom = math.max(
      _bottom,
      math.max(2 * height, maxY * vm.zoom + _pagePadding),
    );
    _includeCamera();
  }

  void _includeCamera() {
    if (widget.vm.layout.activeSheet == null || _pointer != null) return;
    final y = -widget.vm.pan.dy;
    _top = math.min(_top, y);
    _bottom = math.max(_bottom, y + widget.viewportSize.height);
  }

  double get _extent => _bottom - _top - widget.viewportSize.height;

  bool get _canScroll =>
      widget.viewportSize.height > 60 + 2 * _inset && _extent > 0;

  @override
  void initState() {
    super.initState();
    _lastY = widget.vm.pan.dy;
    _lastZoom = widget.vm.zoom;
    _updateRange();
    widget.vm.viewportRepaint.addListener(_onPan);
    _show();
  }

  @override
  void didUpdateWidget(ReaderScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vm != widget.vm) {
      oldWidget.vm.viewportRepaint.removeListener(_onPan);
      widget.vm.viewportRepaint.addListener(_onPan);
    }
    _updateRange();
    // Page jumps and zoom changes rebuild the screen directly.
    if (!_canScroll) {
      // Removing a hovered MouseRegion doesn't send an exit event.
      _hover = false;
      _pointer = null;
    }
    if (_lastY != widget.vm.pan.dy ||
        _lastZoom != widget.vm.zoom ||
        oldWidget.viewportSize != widget.viewportSize) {
      _lastY = widget.vm.pan.dy;
      _lastZoom = widget.vm.zoom;
      _show();
    }
  }

  // On desktop, panning within one page only invalidates the paper painter.
  // Ignore PDF cache notifications that don't move the camera.
  void _onPan() {
    final y = widget.vm.pan.dy;
    if (y == _lastY) return;
    _includeCamera();
    setState(() => _lastY = y);
    _show();
  }

  void _show() {
    _idle?.cancel();
    if (!_visible) setState(() => _visible = true);
    if (_expanded) return;
    _idle = Timer(const Duration(milliseconds: 1400), () {
      setState(() => _visible = false);
    });
  }

  void _finish(PointerEvent event) {
    if (_pointer != event.pointer) return;
    setState(() => _pointer = null);
    _show();
  }

  @override
  void dispose() {
    _idle?.cancel();
    widget.vm.viewportRepaint.removeListener(_onPan);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vm = widget.vm;
    final size = widget.viewportSize;
    final touch = Theme.of(context).platform == TargetPlatform.android;
    final track = size.height - 2 * _inset;
    final start = -_top;
    final extent = _extent;
    final canScroll = _canScroll;
    final length = canScroll
        ? (track * size.height / (size.height + extent)).clamp(
            touch ? 44.0 : 36.0,
            track - 10,
          )
        : 0.0;
    final travel = track - length;
    final offset = canScroll
        ? ((start - vm.pan.dy) / extent).clamp(0.0, 1.0) * travel
        : 0.0;

    void moveTo(double fraction) {
      final y = start - fraction.clamp(0.0, 1.0) * extent;
      vm.panBy(Offset(0, y - vm.pan.dy), size);
    }

    final progress = canScroll ? offset / travel : 0.0;
    final step = canScroll ? size.height * .9 / extent : 0.0;
    String percent(double value) => '${(100 * value.clamp(0.0, 1.0)).round()}%';
    final handle = MouseRegion(
      cursor: SystemMouseCursors.basic,
      onEnter: (_) {
        setState(() => _hover = true);
        _show();
      },
      onExit: (_) {
        setState(() => _hover = false);
        _show();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (_pointer != null) return;
          widget.stopWheel();
          _grab = event.position.dy - offset;
          setState(() => _pointer = event.pointer);
        },
        onPointerMove: (event) {
          if (_pointer != event.pointer) return;
          // Global coordinates remain stable while the hit target itself moves.
          moveTo((event.position.dy - _grab) / travel);
        },
        onPointerUp: _finish,
        onPointerCancel: _finish,
        child: Semantics(
          label: vm.item.isStandaloneNote ? '笔记滚动条' : '论文滚动条',
          value: percent(progress),
          increasedValue: percent(progress + step),
          decreasedValue: percent(progress - step),
          onIncrease: () => moveTo(progress + step),
          onDecrease: () => moveTo(progress - step),
          child: _thumb(),
        ),
      ),
    );

    return Listener(
      onPointerHover: (_) => _show(),
      onPointerSignal: (_) => _show(),
      onPointerDown: (_) => _show(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (canScroll)
            IgnorePointer(
              ignoring: !_visible,
              child: Listener(
                onPointerSignal: widget.onPointerSignal,
                child: Stack(
                  children: [
                    Positioned(
                      top: _inset + offset,
                      right: 0,
                      width: touch ? 32 : 18,
                      height: length,
                      child: handle,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _thumb() => Padding(
    padding: const EdgeInsets.only(right: 2),
    child: Align(
      alignment: Alignment.centerRight,
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: Duration(milliseconds: _visible ? 80 : 220),
        child: AnimatedContainer(
          key: const ValueKey('reader-scroll-thumb'),
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
          width: _expanded ? 6 : 3,
          decoration: BoxDecoration(
            color: _expanded
                ? const Color(0x75727272)
                : const Color(0x60727272),
            borderRadius: BorderRadius.circular(6),
          ),
        ),
      ),
    ),
  );
}
