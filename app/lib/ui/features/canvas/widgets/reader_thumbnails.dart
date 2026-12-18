import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import '../view_models/pdf_page_cache.dart';
import 'canvas_painters.dart' show drawVectorStroke;

class ReaderThumbnails extends StatefulWidget {
  const ReaderThumbnails({
    super.key,
    required this.vm,
    required this.current,
    required this.active,
    required this.selected,
    required this.onToggle,
    required this.onNavigate,
    required this.onPaste,
    required this.onMove,
  });

  final CanvasViewModel vm;
  final int current;
  final bool active;
  final Set<String> selected;
  final ValueChanged<String> onToggle;
  final ValueChanged<int> onNavigate;
  final ValueChanged<String?>? onPaste;
  final void Function(Set<String>, String?) onMove;

  @override
  State<ReaderThumbnails> createState() => _ReaderThumbnailsState();
}

class _ReaderThumbnailsState extends State<ReaderThumbnails> {
  static const _pagesPerScreen = 4;
  static const _maxAspectRatio = 1.7;
  static const _gutter = 40.0;
  static const _verticalPadding = 9.0;
  static const _pasteHeight = 36.0;

  final _scroll = ScrollController();
  final _images = ValueNotifier(0);
  late final _cache = PdfPageCache(() => _images.value++);
  final _markup = <int, List<CanvasElement>>{};
  CanvasStateModel? _snapshot;
  List<PageLayout>? _pages;
  List<PdfPage?>? _document;
  (int, int, int)? _window;
  int? _firstRowOnResize;
  double _extent = 0;
  int _pixels = 0;
  bool _scheduled = false;
  bool _reveal = false;
  bool get _pasting => widget.onPaste != null;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_schedule);
    _update(reveal: true);
  }

  @override
  void didUpdateWidget(ReaderThumbnails oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update(
      reveal:
          oldWidget.current != widget.current ||
          (oldWidget.onPaste != null) != _pasting ||
          widget.active != oldWidget.active,
    );
  }

  void _update({required bool reveal}) {
    final vm = widget.vm;
    if (_snapshot != vm.canvas) {
      _snapshot = vm.canvas;
      _markup.clear();
      for (final list in [
        vm.canvas.highlights,
        vm.canvas.images,
        vm.canvas.notes,
        vm.canvas.strokes,
      ]) {
        for (final element in list) {
          (_markup[element.pageIndex] ??= []).add(element);
        }
      }
    }
    if (_pages != vm.layout.pages || _document != vm.sourcePages || reveal) {
      if (_document != vm.sourcePages) _cache.clear();
      _document = vm.sourcePages;
      _pages = vm.layout.pages;
      _window = null;
      _reveal = true;
    }
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final height = position.viewportDimension;
      if (_reveal) {
        _reveal = false;
        var offset = _firstRowOnResize == null
            ? _scroll.offset
            : _firstRowOnResize! * _extent;
        _firstRowOnResize = null;
        final top = _extent * widget.current;
        // In paste mode the insertion button is the primary target. Keep
        // adjacent insertion points in view if the button is already visible.
        final target = top + (_pasting ? _pasteHeight : _extent);
        if (top < offset) {
          offset = top;
        } else if (target > offset + height) {
          offset = top - math.max(0.0, height - _extent);
        }
        offset = offset.clamp(0.0, position.maxScrollExtent);
        if (offset != _scroll.offset) _scroll.jumpTo(offset);
      }
      final doc = widget.vm.sourcePages;
      if (doc.isEmpty) return;
      final pages = widget.vm.layout.pages;
      final start = math.max(0, (_scroll.offset / _extent).floor() - 1);
      final end = widget.active
          ? math.min(
              pages.length,
              ((_scroll.offset + height) / _extent).ceil() + 1,
            )
          : 0;
      if (_window == (start, end, _pixels)) return;
      _window = (start, end, _pixels);
      // Keep this cache independent from the full-resolution reading viewport.
      final scales = <int, double>{};
      for (var i = start; i < end; i++) {
        final source = pages[i].pdfIndex;
        if (source == null) continue;
        final pdf = doc.elementAtOrNull(source);
        if (pdf == null) continue;
        scales[source] = _pixels / math.max(pdf.width, pdf.height);
      }
      _cache.update(doc, scales);
    });
  }

  @override
  void dispose() {
    _cache.dispose();
    _images.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Widget _pasteButton(String? before) => SizedBox(
    height: _pasteHeight,
    child: Center(
      child: OutlinedButton(
        key: ValueKey('paste-before-${before ?? 'end'}'),
        onPressed: () => widget.onPaste?.call(before),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(72, 30),
          foregroundColor: PasteColors.readerAccent,
          side: const BorderSide(color: PasteColors.readerAccent),
          backgroundColor: Colors.white,
        ),
        child: const Text('粘贴', style: TextStyle(fontSize: 12)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _buildList);

  Widget _buildList(BuildContext context, BoxConstraints constraints) {
    final pages = widget.vm.layout.pages;
    // The list already excludes the header. Reserve the controls inside
    // each of four rows, keeping page numbers usable in very short windows.
    final controls = 2 * _verticalPadding + (_pasting ? _pasteHeight : 0);
    final height = math.max(
      72.0,
      constraints.maxHeight / _pagesPerScreen - controls,
    );
    final extent = height + controls;
    if (extent != _extent) {
      // Retain the first visible page across resizes. Reusing a pixel offset
      // at the new row height can leave two partial previews at the edges.
      if (_extent > 0 && _scroll.hasClients) {
        _firstRowOnResize ??= (_scroll.offset / _extent).round();
      }
      _extent = extent;
      _reveal = true;
    }

    // Round up in steps to reuse cached images as the sidebar is dragged.
    final width = math.min(
      constraints.maxWidth - 2 * _gutter,
      height * _maxAspectRatio,
    );
    final pixels =
        math.max(width, height) * MediaQuery.devicePixelRatioOf(context);
    _pixels = ((pixels / 128).ceil() * 128).clamp(320, 1536);
    _schedule();
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: Scrollbar(
          controller: _scroll,
          interactive: true,
          child: _pasting
              ? CustomScrollView(
                  controller: _scroll,
                  key: const ValueKey('reader-paste'),
                  slivers: [
                    SliverFixedExtentList.builder(
                      itemCount: pages.length,
                      itemExtent: _extent,
                      itemBuilder: (context, index) => _row(pages[index]),
                    ),
                    SliverToBoxAdapter(child: _pasteButton(null)),
                  ],
                )
              : ReorderableListView.builder(
                  scrollController: _scroll,
                  key: const ValueKey('reader-thumbnails'),
                  itemCount: pages.length,
                  itemExtent: _extent,
                  buildDefaultDragHandles: false,
                  itemBuilder: (context, index) => _row(pages[index]),
                  proxyDecorator: (child, index, animation) => Material(
                    type: MaterialType.transparency,
                    child: Opacity(opacity: .82, child: child),
                  ),
                  onReorderItem: (from, to) {
                    if (from == to || !widget.vm.canExport) return;
                    final id = pages[from].id;
                    final ids = widget.selected.contains(id)
                        ? {...widget.selected}
                        : {id};
                    // Flutter's destination excludes the dragged page. The
                    // page log addresses a gap in the original list.
                    final gap = to > from ? to + 1 : to;
                    widget.onMove(ids, pages.elementAtOrNull(gap)?.id);
                  },
                ),
        ),
      ),
    );
  }

  Widget _draggable(int index, Widget child) {
    if (_pasting || !widget.vm.canExport) return child;
    return switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia =>
        ReorderableDelayedDragStartListener(index: index, child: child),
      _ => ReorderableDragStartListener(index: index, child: child),
    };
  }

  Widget _row(PageLayout page) {
    final index = page.pageIndex;
    final active = widget.current == index;
    final selected = widget.selected.contains(page.id);
    void toggle() => widget.onToggle(page.id);
    return Column(
      key: ValueKey(page.id),
      children: [
        if (_pasting) _pasteButton(page.id),
        Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: _gutter,
                child: _pasting
                    ? null
                    : Checkbox(
                        key: ValueKey('select-page-${page.id}'),
                        semanticLabel: '选择第 ${index + 1} 页',
                        activeColor: PasteColors.readerAccent,
                        value: selected,
                        onChanged: (_) => toggle(),
                      ),
              ),
              Flexible(
                child: _draggable(
                  index,
                  Semantics(
                    button: true,
                    selected: active,
                    label: '第 ${index + 1} 页',
                    child: InkWell(
                      key: ValueKey('thumbnail-${page.id}'),
                      onTap: () => widget.onNavigate(index),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: _verticalPadding,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: _preview(page, active),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: _gutter - 10),
            ],
          ),
        ),
      ],
    );
  }

  Widget _preview(PageLayout page, bool active) {
    final markup = _markup[page.pageIndex] ?? const <CanvasElement>[];
    const color = PasteColors.readerAccent;
    final bounds = _bounds(page, markup, widget.vm);
    final corners = BorderRadius.circular(active ? 15 : 12);
    final border = active ? color : const Color(0xFFBCBBC2);
    return AspectRatio(
      aspectRatio: bounds.size.aspectRatio.clamp(.5, _maxAspectRatio),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: corners,
          boxShadow: const [
            BoxShadow(
              color: Color(0x24000000),
              blurRadius: 4,
              offset: Offset(0, 1),
            ),
          ],
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: corners,
          border: Border.all(color: border, width: active ? 5 : 1),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: _ThumbnailPaint(
                widget.vm,
                page,
                markup,
                bounds,
                _cache,
                _images,
              ),
            ),
            Positioned(
              bottom: 9,
              left: 0,
              right: 0,
              child: Center(
                child: _pageNumber(page.pageIndex + 1, active ? color : null),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pageNumber(int number, Color? color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 1),
    decoration: BoxDecoration(
      color: color ?? const Color(0xEEE6E7EA),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      '$number',
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: color == null ? PasteColors.ink : Colors.white,
      ),
    ),
  );
}

Rect _pdfRect(PageLayout page) =>
    Rect.fromLTWH(0, 0, page.pdfWorldRect.w, page.pdfWorldRect.h);

Rect _noteRect(CanvasViewModel vm, NoteBlockModel n) => Rect.fromLTWH(
  n.anchor.xPt,
  n.anchor.yPt,
  n.anchor.widthPt,
  vm.noteHeightPt(n),
);

Rect _imageRect(ImageBlockModel img) =>
    Rect.fromLTWH(img.xPt, img.yPt, img.widthPt, img.heightPt);

Rect _bounds(PageLayout page, List<CanvasElement> markup, CanvasViewModel vm) {
  Rect? area = page.hasPdf ? _pdfRect(page) : null;
  for (final item in markup) {
    final rect = switch (item) {
      StrokeModel s => s.bbox.toUiRect(),
      NoteBlockModel n => _noteRect(vm, n),
      ImageBlockModel img => _imageRect(img),
      HighlightModel _ => null,
    };
    if (rect != null) area = area?.expandToInclude(rect) ?? rect;
  }
  if (area == null || area.isEmpty) return page.localSheetRect;
  if (vm.layout.isInfinite) return area.inflate(12);
  return page.hasPdf && area == _pdfRect(page) ? area : page.localSheetRect;
}

class _ThumbnailPaint extends CustomPainter {
  _ThumbnailPaint(
    this.vm,
    this.page,
    this.markup,
    this.bounds,
    this.cache,
    Listenable images,
  ) : super(repaint: images);
  final CanvasViewModel vm;
  final PageLayout page;
  final List<CanvasElement> markup;
  final Rect bounds;
  final PdfPageCache cache;

  @override
  void paint(Canvas canvas, Size size) {
    if (bounds.isEmpty || size.isEmpty) return;
    final scale = math.min(
      size.width / bounds.width,
      size.height / bounds.height,
    );
    canvas.save();
    canvas.translate(
      (size.width - bounds.width * scale) / 2,
      (size.height - bounds.height * scale) / 2,
    );
    canvas.scale(scale);
    canvas.translate(-bounds.left, -bounds.top);
    void draw(ui.Image? image, Rect target) {
      if (image == null) return;
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        target,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }

    if (page.pdfIndex case final index?) draw(cache[index], _pdfRect(page));
    for (final item in markup) {
      switch (item) {
        case HighlightModel h:
          final paint = Paint()
            ..color = Color(h.colorArgb).withValues(alpha: .4);
          for (final rect in h.rects) {
            canvas.drawRect(rect.toUiRect(), paint);
          }
        case ImageBlockModel img:
          draw(vm.decodedImageFor(img), _imageRect(img));
        case NoteBlockModel n:
          final image = vm.displayImageForNote(n.id);
          if (image != null) {
            final a = n.anchor;
            draw(
              image,
              Rect.fromLTWH(
                a.xPt,
                a.yPt,
                a.widthPt,
                a.widthPt * image.height / image.width,
              ),
            );
          }
        case StrokeModel s:
          drawVectorStroke(
            canvas: canvas,
            origin: Offset.zero,
            points: s.points,
            tool: s.tool,
            color: Color(s.colorArgb).withValues(alpha: s.opacity),
            baseWidthPt: s.baseWidthPt,
          );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ThumbnailPaint oldDelegate) => true;
}
