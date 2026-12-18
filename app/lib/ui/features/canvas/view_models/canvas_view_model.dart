import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../../../data/repositories/canvas_repository.dart';
import '../../../../data/services/android_platform_service.dart';
import '../../../../data/services/clipboard_image_service.dart';
import '../../../../data/services/paste_ffi_service.dart'
    show PasteFfiException;
import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/library_models.dart';
import '../../../core/responsive.dart';
import 'canvas_history.dart';

enum CanvasTool {
  panSelect(LogicalKeyboardKey.keyV),
  textSelect(LogicalKeyboardKey.keyS),
  pen(LogicalKeyboardKey.keyP),
  highlighter(LogicalKeyboardKey.keyH),
  eraser(LogicalKeyboardKey.keyE),
  lasso(LogicalKeyboardKey.keyL),
  shape(LogicalKeyboardKey.keyG),
  placeNote(LogicalKeyboardKey.keyT);

  const CanvasTool(this.shortcut);
  final LogicalKeyboardKey shortcut;

  static CanvasTool? fromKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.keyN || key == LogicalKeyboardKey.keyM) {
      return placeNote;
    }
    return values.where((tool) => tool.shortcut == key).firstOrNull;
  }
}

enum EraserMode { partial, wholeStroke }

enum InkShape { line, rectangle, ellipse }

enum LassoHitPart { moveBody, deleteButton }

enum SheetEdge { left, right, top, bottom }

enum NoteHitPart { body, editButton, deleteButton, resizeRight }

enum ImageHitPart { body, deleteButton, resizeBottomRight }

class HighResPdfTile {
  const HighResPdfTile({
    required this.pageIndex,
    required this.pageSubRect,
    required this.image,
    required this.zoom,
  });

  final int pageIndex;
  final RectPt pageSubRect;
  final ui.Image image;
  final double zoom;
}

class TextSelectionDraft {
  const TextSelectionDraft({
    required this.pageIndex,
    required this.rects,
    required this.text,
  });

  final int pageIndex;
  final List<RectPt> rects;
  final String text;

  RectPt get boundingRect {
    if (rects.isEmpty) return const RectPt(x: 0, y: 0, w: 0, h: 0);
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final r in rects) {
      minX = math.min(minX, r.x);
      minY = math.min(minY, r.y);
      maxX = math.max(maxX, r.maxX);
      maxY = math.max(maxY, r.maxY);
    }
    return RectPt.fromMinMax(minX, minY, maxX, maxY);
  }
}

/// A single pen-down gesture can leave the page and return. Keep separate
/// runs of ink so no line joins the exit and re-entry points along the edge.
class _InkPath {
  _InkPath(this.bounds, StrokePoint first)
    : segments = [
        [first],
      ],
      _last = first;

  final ui.Rect? bounds;
  final List<List<StrokePoint>> segments;
  StrokePoint _last;

  bool add(StrokePoint point) {
    final prev = _last;
    final r = bounds;
    if (r != null) {
      bool inside(StrokePoint p) =>
          p.x >= r.left && p.x <= r.right && p.y >= r.top && p.y <= r.bottom;
      final wasInside = inside(prev);
      final isInside = inside(point);
      if (!wasInside || !isInside) {
        _last = point;
        if (!wasInside && !isInside) return false;
        final from = wasInside ? prev : point;
        final to = wasInside ? point : prev;
        final dx = to.x - from.x;
        final dy = to.y - from.y;
        var t = 1.0;
        if (dx != 0) {
          t = math.min(t, ((dx > 0 ? r.right : r.left) - from.x) / dx);
        }
        if (dy != 0) {
          t = math.min(t, ((dy > 0 ? r.bottom : r.top) - from.y) / dy);
        }
        final edge = CanvasViewModel._lerpStrokePoint(from, to, t);
        if (wasInside) {
          if (t > 0) segments.last.add(edge);
        } else {
          segments.add([if (t > 0) edge, point]);
        }
        return true;
      }
    }
    final dx = point.x - prev.x;
    final dy = point.y - prev.y;
    if (dx * dx + dy * dy < 0.28) return false;
    segments.last.add(point);
    _last = point;
    return true;
  }
}

ui.Offset _fitPosition(
  ui.Offset pos,
  ui.Size size,
  ui.Rect bounds,
) => ui.Offset(
  pos.dx.clamp(bounds.left, math.max(bounds.left, bounds.right - size.width)),
  pos.dy.clamp(bounds.top, math.max(bounds.top, bounds.bottom - size.height)),
);

class CanvasViewModel extends ChangeNotifier {
  CanvasViewModel({
    required LiteratureItem item,
    required String? pdfPath,
    required CanvasRepository repository,
    required ClipboardImageService clipboardService,
    this.initialPage,
    this.onDemandFetchItem,
  }) : _item = item,
       _repo = repository,
       _clipboard = clipboardService {
    _pdfPath = pdfPath;
    if (item.isStandaloneNote) _tool = CanvasTool.pen;
  }

  static const double noteHeaderHeightPt = 0.0;
  static const double noteBodyPadPt = 0.0;

  LiteratureItem _item;
  LiteratureItem get item => _item;

  void updateTitle(String title) {
    _item = item.copyWith(title: title);
    notifyListeners();
  }

  String? _pdfPath;
  String? get pdfPath => _pdfPath;
  final int? initialPage;
  final Future<String?> Function(LiteratureItem item)? onDemandFetchItem;
  final CanvasRepository _repo;
  final ClipboardImageService _clipboard;

  CanvasStateModel _canvas = const CanvasStateModel(itemId: '');
  CanvasStateModel get canvas => _canvas;

  PdfDocument? _pdfDoc;
  PdfDocument? get pdfDoc => _pdfDoc;

  List<PdfPageMetrics> _pageMetrics = const [];
  DocumentLayout _layout = const DocumentLayout(
    pages: [],
    worldWidthPt: 1200,
    worldHeightPt: 1000,
  );
  DocumentLayout get layout => _layout;
  bool get currentPageHasPdf =>
      _layout.pages.isNotEmpty &&
      _layout.pages[currentVisiblePage(_lastViewportSize)].hasPdf;

  // Camera state: screen = world * zoom + pan
  ui.Offset _pan = const ui.Offset(40, 24);
  ui.Offset get pan => _pan;

  double _zoom = 0.85;
  double get zoom => _zoom;

  double _dpr = 1.75;
  double get _effectiveDpr => math.max(_dpr, 1.75);
  Size _lastViewportSize = const Size(1280, 800);
  int? _pendingJumpPage;

  // Active tool & ink configuration
  CanvasTool _tool = defaultTargetPlatform == TargetPlatform.android
      ? CanvasTool.pen
      : CanvasTool.panSelect;
  CanvasTool get tool => _tool;

  int _penColorArgb = 0xFFDC2626;
  int get penColorArgb => _penColorArgb;

  final _recentInkColors = <int>[];
  List<int> get recentInkColors => List.unmodifiable(_recentInkColors);

  // Record the final choice, skipping intermediate positions of the RGB sliders.
  void rememberInkColor() {
    _recentInkColors.remove(_penColorArgb);
    _recentInkColors.insert(0, _penColorArgb);
    if (_recentInkColors.length > 6) _recentInkColors.removeLast();
  }

  double _penWidthPt = 2.0;
  double _highlighterWidthPt = 12.0;
  bool _pressureEnabled = true;
  bool get pressureEnabled => _pressureEnabled;
  bool _rectangularLasso = false;
  bool get rectangularLasso => _rectangularLasso;
  InkShape _shape = InkShape.line;
  InkShape get shape => _shape;

  StrokeTool get strokeTool {
    if (tool == CanvasTool.highlighter) return StrokeTool.highlighter;
    if (tool == CanvasTool.shape || !pressureEnabled) return StrokeTool.marker;
    return StrokeTool.pen;
  }

  double get penWidthPt =>
      tool == CanvasTool.highlighter ? _highlighterWidthPt : _penWidthPt;

  // Jetpack's stock pressure curve differs from drawVectorStroke. Use the
  // same vector renderer before and after lift for pressure ink. Fixed-width
  // brushes can still use the front buffer when there are no paper edges to clip.
  bool canUseNativeInk(Size viewport) {
    if (tool != CanvasTool.pen && tool != CanvasTool.highlighter) return false;
    if (strokeTool == StrokeTool.pen || viewport.isEmpty) return false;
    if (_layout.isInfinite) return true;
    final topLeft = screenToWorld(ui.Offset.zero);
    final bottomRight = screenToWorld(viewport.bottomRight(ui.Offset.zero));
    return _layout.pages.any((page) {
      final r = page.sheetWorldRect;
      return r.x <= topLeft.dx &&
          r.y <= topLeft.dy &&
          r.maxX >= bottomRight.dx &&
          r.maxY >= bottomRight.dy;
    });
  }

  FingerAction get fingerAction => AndroidPlatformService.instance.fingerAction;

  // Phone / narrow-pane reading focus mode (fits PDF full-width + edge note badges)
  bool _focusMode = false;
  bool get focusMode => _focusMode;

  bool _isFetchingRemote = false;
  bool get isFetchingRemote => _isFetchingRemote;

  final _history = CanvasHistory();
  bool get canUndo => _history.canUndo;
  bool get canRedo => _history.canRedo;
  NoteBlockModel? _noteBeforeDrag;
  ImageBlockModel? _imageBeforeDrag;
  List<StrokeModel>? _strokesBeforeDrag;

  // Dual-mode eraser configuration & live gesture state
  EraserMode _eraserMode = EraserMode.partial;
  EraserMode get eraserMode => _eraserMode;

  double _eraserRadiusPt = 10.0;
  double get eraserRadiusPt => _eraserRadiusPt;

  ui.Offset? _eraserCursorWorld;
  ui.Offset? get eraserCursorWorld => _eraserCursorWorld;
  ui.Offset? _lastEraseWorld;
  final Set<String> _eraseOriginalStrokeIds = {};
  final Map<String, StrokeModel> _erasePreSnapshots = {};
  final Set<String> _pendingEraseDeletedIds = {};
  final Set<String> _pendingEraseUpsertedIds = {};
  int _splitPieceCounter = 0;

  // Ink lasso selection & drag state
  final List<ui.Offset> _activeLassoWorld = [];
  List<ui.Offset> get activeLassoWorld => _activeLassoWorld;
  final Set<String> _selectedStrokeIds = {};
  ui.Offset _lassoOvershoot = ui.Offset.zero;
  Set<String> get selectedStrokeIds => _selectedStrokeIds;
  bool get hasLassoSelection => _selectedStrokeIds.isNotEmpty;

  // Preferred note format for unified single note tool (switchable inside editor)
  NoteFormat _preferredNoteFormat = NoteFormat.markdown;
  NoteFormat get preferredNoteFormat => _preferredNoteFormat;

  String? _hoveredNoteId;
  String? get hoveredNoteId => _hoveredNoteId;

  // Active in-progress stroke (page-local coordinates)
  int? _activeStrokePage;
  int? get activeStrokePage => _activeStrokePage;
  late ui.Offset _strokeStart;

  final _inkRepaint = ValueNotifier<int>(0);
  Listenable get inkRepaint => _inkRepaint;
  _InkPath? _activeInk;
  List<List<StrokePoint>> get activeInkSegments =>
      _activeInk?.segments ?? const [];
  List<StrokePoint> get activeStrokePoints =>
      activeInkSegments.lastOrNull ?? const [];
  int _lastPointTimeMs = 0;

  // Permanent base PDF page textures (high-DPI capped up to 3600px)
  final Map<int, ui.Image> _pdfBaseImages = {};
  final Map<int, double> _pdfBaseScales = {};
  final Set<int> _pdfBaseInFlight = {};
  ui.Image? pdfImageForPage(int pageIndex) => _pdfBaseImages[pageIndex];

  // Crisp viewport-clipped sub-region PDF tile when zoom exceeds base page DPI
  HighResPdfTile? _highResTile;
  HighResPdfTile? get highResTile => _highResTile;
  int _highResTileSeq = 0;

  // Loaded PDF page raw text for selection + search indexing
  final Map<int, PdfPageRawText> _pdfPageTexts = {};
  final Set<int> _pdfTextsInFlight = {};

  // Active PDF text selection state
  int? _selPage;
  int? _selAnchorChar;
  TextSelectionDraft? _selectionDraft;
  TextSelectionDraft? get selectionDraft => _selectionDraft;
  String? _selectedHighlightId;
  String? get selectedHighlightId => _selectedHighlightId;
  HighlightModel? get selectedHighlight => _selectedHighlightId == null
      ? null
      : _canvas.highlights
            .where((h) => h.id == _selectedHighlightId)
            .firstOrNull;

  // Rendered offline Typst/Markdown bitmaps keyed by noteId (generation-guarded)
  final Map<String, TypstRenderResult> _noteRenders = {};
  final Map<String, ui.Image> _lastValidNoteImages = {};
  final Map<String, int> _noteRenderSeq = {};
  int _nextRenderSeq = 0;
  TypstRenderResult? renderResultForNote(String noteId) => _noteRenders[noteId];
  ui.Image? displayImageForNote(String noteId) =>
      _noteRenders[noteId]?.image ?? _lastValidNoteImages[noteId];

  // Decoded spatial image textures (keyed by sha256.ext)
  final Map<String, ui.Image> _decodedImages = {};
  final Set<String> _decodingImages = {};
  final Map<String, String> _imagePaths = {};

  ui.Image? decodedImageFor(ImageBlockModel img) =>
      _decodedImages['${img.imgSha256}.${img.ext}'];

  // Selected & Editing note / image state
  String? _selectedNoteId;
  String? get selectedNoteId => _selectedNoteId;

  String? _editingNoteId;
  String? get editingNoteId => _editingNoteId;

  NoteBlockModel? get editingNote {
    if (_editingNoteId == null) return null;
    for (final n in _canvas.notes) {
      if (n.id == _editingNoteId) return n;
    }
    return null;
  }

  String? _selectedImageId;
  String? get selectedImageId => _selectedImageId;

  bool _isLoading = true;
  bool get isLoading => _isLoading;
  bool _editingPages = false;
  bool _exporting = false;
  bool get canExport =>
      !_isLoading && !_exporting && !_editingPages && _layout.pages.isNotEmpty;

  String? _toastMessage;
  String? get toastMessage => _toastMessage;

  Timer? _noteDebounce;
  String? _pendingTextId;
  Timer? _lodDebounce;
  bool _disposed = false;

  Future<void> initialize(Size viewportSize, double devicePixelRatio) async {
    _dpr = devicePixelRatio.clamp(1.0, 3.0);
    _lastViewportSize = viewportSize;
    _isLoading = true;
    notifyListeners();

    try {
      // On-demand sync also defers the canvas itself, even without a PDF.
      final missingPdf =
          item.pdfSha256 != null &&
          (_pdfPath == null || !File(_pdfPath!).existsSync());
      if (onDemandFetchItem != null && (item.isStandaloneNote || missingPdf)) {
        _isFetchingRemote = true;
        notifyListeners();
        try {
          final fetched = await onDemandFetchItem!(item);
          if (fetched != null && File(fetched).existsSync()) {
            _pdfPath = fetched;
          }
        } catch (e) {
          debugPrint('On-demand item fetch skipped: $e');
        } finally {
          _isFetchingRemote = false;
        }
      }

      if (_disposed) return;
      _canvas = await _repo.loadCanvas(item.id);
      if (_disposed) return;
      if (item.isStandaloneNote) {
        _pageMetrics = const [];
      } else if (_pdfPath != null && File(_pdfPath!).existsSync()) {
        _pdfDoc = await PdfDocument.openFile(_pdfPath!);
        _pageMetrics = [
          for (var i = 0; i < _pdfDoc!.pages.length; i++)
            PdfPageMetrics(
              pageIndex: i,
              widthPt: _pdfDoc!.pages[i].width,
              heightPt: _pdfDoc!.pages[i].height,
            ),
        ];
      } else {
        final pages = math.max(1, item.pageCount);
        _pageMetrics = [
          for (var i = 0; i < pages; i++)
            PdfPageMetrics(pageIndex: i, widthPt: 595.0, heightPt: 842.0),
        ];
      }

      _recomputeLayout();
      final isCompact = viewportSize.width < PasteBreakpoints.compactMax;
      _focusMode = isCompact && !item.isStandaloneNote;
      final targetPage = _pendingJumpPage ?? initialPage;
      _pendingJumpPage = null;
      if (item.isStandaloneNote) {
        fitCanvas(viewportSize);
      } else if (isCompact) {
        fitPdfBody(viewportSize);
      } else {
        fitReadingView(viewportSize);
      }
      if (targetPage != null) {
        jumpToPage(targetPage, viewportSize);
      }
      _isLoading = false;
      notifyListeners();

      ensureVisiblePagesRendered(viewportSize);
      for (final img in _canvas.images) {
        unawaited(_ensureImageDecoded(img));
      }
      await renderAllNotes();
    } catch (e) {
      _isLoading = false;
      _flash('画布加载失败：$e');
    }
  }

  void _recomputeLayout() {
    if (item.isStandaloneNote) {
      // A fresh CRDT defaults to PDF margins, which have no meaning here.
      if (_canvas.sheetConfig.sizeMode == CanvasSizeMode.margins) {
        _canvas = _canvas.copyWith(
          sheetConfig: _canvas.sheetConfig.copyWith(
            sizeMode: CanvasSizeMode.infinite,
          ),
        );
      }
      _layout = DocumentLayout.standalone(
        _canvas.sheetConfig,
        order: _canvas.pages,
      );
      return;
    }
    _layout = DocumentLayout.compute(
      _pageMetrics,
      _canvas.sheetConfig,
      order: _canvas.pages,
    );
  }

  void _clearNoteCache(String id) {
    _noteRenderSeq.remove(id);
    final image = _noteRenders.remove(id)?.image;
    final valid = _lastValidNoteImages.remove(id);
    image?.dispose();
    if (valid != image) valid?.dispose();
  }

  void _applyCanvasSnapshot(CanvasStateModel latest) {
    final oldPages = _layout.pages;
    final current = currentVisiblePage(_lastViewportSize);
    final liveNoteIds = latest.notes.map((n) => n.id).toSet();
    for (final staleId
        in _noteRenderSeq.keys
            .where((id) => !liveNoteIds.contains(id))
            .toList()) {
      _clearNoteCache(staleId);
    }
    if (!latest.highlights.any((h) => h.id == _selectedHighlightId)) {
      _selectedHighlightId = null;
    }
    if (!liveNoteIds.contains(_selectedNoteId)) _selectedNoteId = null;
    if (!liveNoteIds.contains(_editingNoteId)) _editingNoteId = null;
    if (!latest.images.any((img) => img.id == _selectedImageId)) {
      _selectedImageId = null;
    }
    _canvas = latest;
    _recomputeLayout();
    final pages = _layout.pages;
    if (oldPages.isEmpty || pages.isEmpty) return;
    if (oldPages.length == pages.length &&
        oldPages.every((p) => pages[p.pageIndex].id == p.id)) {
      return;
    }

    final positions = {for (final p in pages) p.id: p.pageIndex};
    _history.remapPages(oldPages, positions);
    _resetTextSelection();
    _noteBeforeDrag = null;
    _imageBeforeDrag = null;
    _strokesBeforeDrag = null;
    _selectedStrokeIds.clear();
    _activeLassoWorld.clear();
    final active = _activeStrokePage;
    if (active != null) {
      _activeStrokePage = positions[oldPages[active].id];
      if (_activeStrokePage == null) cancelActiveStroke();
    }
    // A sync may have inserted a page above the one currently on screen.
    final old = oldPages[current];
    final next =
        pages[positions[old.id] ?? math.min(current, pages.length - 1)];
    _pan += ui.Offset(
      (old.pdfWorldRect.x - next.pdfWorldRect.x) * _zoom,
      (old.pdfWorldRect.y - next.pdfWorldRect.y) * _zoom,
    );
  }

  Future<void> editPage(
    PageLayout page,
    PageAction action,
    Size viewportSize,
  ) async {
    if (_disposed ||
        _isLoading ||
        _editingPages ||
        _activeInk != null ||
        _lastEraseWorld != null) {
      return;
    }
    if (action == PageAction.delete && _layout.pages.length < 2) return;
    _editingPages = true;
    try {
      if (_pendingTextId != null) await _flushNoteEdits();
      if (_disposed) return;
      final latest = await _repo.editPage(
        item.id,
        sourceCount: item.isStandaloneNote ? 1 : _pageMetrics.length,
        pageId: page.id,
        action: action,
      );
      if (_disposed) return;
      _applyCanvasSnapshot(latest);
      _editingNoteId = _selectedNoteId = _selectedImageId = null;
      final pages = _layout.pages;
      final index = pages.indexWhere((p) => p.id == page.id);
      final target = switch (action) {
        PageAction.insertBefore => index - 1,
        PageAction.insertAfter => index + 1,
        PageAction.delete => math.min(page.pageIndex, pages.length - 1),
      };
      jumpToPage(target, viewportSize);
    } catch (e) {
      if (!_disposed) _flash('页面操作失败：$e');
    } finally {
      _editingPages = false;
    }
  }

  Future<void> exportPdf(
    Future<Uri?> Function(File file, String name) save,
  ) async {
    if (!canExport || _disposed) return;
    _exporting = true;
    notifyListeners();
    try {
      if (_pendingTextId != null) await _flushNoteEdits();
      if (_disposed) return;
      if (item.pdfSha256 != null &&
          _pdfDoc == null &&
          _layout.pages.any((p) => p.hasPdf)) {
        _flash('请先下载原始 PDF 附件后再导出');
        return;
      }
      final title = item.title
          .trim()
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
          .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
      final stem = title.isEmpty
          ? 'Paste'
          : String.fromCharCodes(title.runes.take(56));
      final name = item.isStandaloneNote ? '$stem.pdf' : '$stem-批注.pdf';
      final result = await _repo.withExportedPdf(
        itemId: item.id,
        title: item.title,
        pdfPath: _pdfPath,
        layout: _layout,
        save: (file) async => _disposed ? null : save(file, name),
      );
      if (!_disposed && result != null) _flash('PDF 已导出');
    } catch (e) {
      final message = e is PasteFfiException ? e.message : e.toString();
      if (!_disposed) _flash('导出 PDF 失败：$message');
    } finally {
      _exporting = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Reload merged CRDT strokes, highlights, notes, images & sheet config after
  /// a background cloud sync without disturbing current zoom, pan or active ink stroke.
  Future<void> reloadFromSync() async {
    if (_disposed) return;
    try {
      if (_pendingTextId != null) await _flushNoteEdits();
      if (_disposed) return;
      final latest = await _repo.loadCanvas(item.id);
      if (_disposed) return;

      if (_pdfDoc == null && pdfPath != null && File(pdfPath!).existsSync()) {
        try {
          _pdfDoc = await PdfDocument.openFile(pdfPath!);
          _pageMetrics = [
            for (var i = 0; i < _pdfDoc!.pages.length; i++)
              PdfPageMetrics(
                pageIndex: i,
                widthPt: _pdfDoc!.pages[i].width,
                heightPt: _pdfDoc!.pages[i].height,
              ),
          ];
        } catch (_) {}
      }

      if (_disposed) return;
      _applyCanvasSnapshot(latest);
      ensureVisiblePagesRendered(_lastViewportSize);
      _imagePaths.removeWhere((_, v) => v.isEmpty);
      notifyListeners();

      for (final img in _canvas.images) {
        unawaited(_ensureImageDecoded(img));
      }
      unawaited(renderAllNotes());
    } catch (e) {
      debugPrint('Canvas reload after sync failed: $e');
    }
  }

  void requestJumpToPage(int pageIndex) {
    if (_layout.pages.isEmpty) {
      _pendingJumpPage = pageIndex;
      return;
    }
    jumpToPage(pageIndex, _lastViewportSize);
  }

  // ---- Coordinate Conversions & Camera ----

  ui.Offset worldToScreen(double wx, double wy) =>
      ui.Offset(wx * _zoom + _pan.dx, wy * _zoom + _pan.dy);

  ui.Offset screenToWorld(ui.Offset screen) =>
      ui.Offset((screen.dx - _pan.dx) / _zoom, (screen.dy - _pan.dy) / _zoom);

  void panBy(ui.Offset screenDelta, Size viewportSize) {
    _lastViewportSize = viewportSize;
    _pan += screenDelta;
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize);
  }

  void zoomAt(ui.Offset focalScreen, double scaleFactor, Size viewportSize) {
    _lastViewportSize = viewportSize;
    final oldZoom = _zoom;
    final newZoom = (_zoom * scaleFactor).clamp(0.15, 6.0);
    if ((newZoom - oldZoom).abs() < 1e-5) return;

    final focalWorld = screenToWorld(focalScreen);
    _zoom = newZoom;
    _pan = ui.Offset(
      focalScreen.dx - focalWorld.dx * _zoom,
      focalScreen.dy - focalWorld.dy * _zoom,
    );
    // Drop stale high-res tile if zoom dropped back below threshold
    if (_zoom <= 1.10 && _highResTile != null) {
      _highResTile!.image.dispose();
      _highResTile = null;
    }
    notifyListeners();

    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize, rerenderNotes: true);
  }

  void _scheduleHighResLod(Size viewportSize, {bool rerenderNotes = false}) {
    _lodDebounce?.cancel();
    _lodDebounce = Timer(const Duration(milliseconds: 130), () {
      if (_disposed) return;
      if (_zoom > 1.15) {
        _renderHighResViewportTile(viewportSize);
      }
      if (rerenderNotes) {
        renderAllNotes();
      }
    });
  }

  /// Comfortable initial reading view: keeps PDF body razor-sharp at 105%–175%
  /// scale (~54% viewport width) while preserving left margin clearance and
  /// spacious right-hand derivation area.
  void fitReadingView(Size viewportSize) {
    if (item.isStandaloneNote) return fitCanvas(viewportSize);
    _lastViewportSize = viewportSize;
    if (_layout.pages.isEmpty || viewportSize.width <= 0) return;
    final page = _layout.pages[currentVisiblePage(viewportSize)];
    if (!page.hasPdf) return fitCanvas(viewportSize);
    final pdf = page.pdfWorldRect;
    _zoom = ((viewportSize.width * 0.54) / math.max(100.0, pdf.w)).clamp(
      1.05,
      1.75,
    );
    final leftClearance = math.min(80.0, viewportSize.width * 0.08);
    final x = leftClearance - pdf.x * _zoom;
    _pan = ui.Offset(x, 20.0 - page.sheetWorldRect.y * _zoom);
    _clearHighResTile();
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize);
  }

  void fitCanvas(Size viewportSize) {
    _lastViewportSize = viewportSize;
    if (_layout.pages.isEmpty || viewportSize.width <= 0) return;
    final sheetW = math.max(100.0, _layout.worldWidthPt);
    final sheet =
        _layout.pages[currentVisiblePage(viewportSize)].sheetWorldRect;
    if (item.isStandaloneNote &&
        _layout.isInfinite &&
        _layout.pages.length == 1) {
      _zoom = 1;
      _pan = ui.Offset.zero;
    } else {
      _zoom = ((viewportSize.width - 56) / sheetW).clamp(0.25, 1.8);
      final centeredX = (viewportSize.width - sheetW * _zoom) * 0.5;
      _pan = ui.Offset(centeredX, _pagePanY(sheet, viewportSize));
    }
    _clearHighResTile();
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize, rerenderNotes: true);
  }

  /// Atomic pinch-to-zoom + two-finger pan transform for smooth 60/120Hz touch navigation.
  void zoomAndPanAt(
    ui.Offset focalScreen,
    double scaleFactor,
    ui.Offset panDelta,
    Size viewportSize,
  ) {
    _lastViewportSize = viewportSize;
    final newZoom = (_zoom * scaleFactor).clamp(0.15, 6.0);
    final focalWorld = screenToWorld(focalScreen);
    _zoom = newZoom;
    _pan = ui.Offset(
      focalScreen.dx - focalWorld.dx * _zoom + panDelta.dx,
      focalScreen.dy - focalWorld.dy * _zoom + panDelta.dy,
    );
    if (_zoom <= 1.10 && _highResTile != null) {
      _highResTile!.image.dispose();
      _highResTile = null;
    }
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize, rerenderNotes: true);
  }

  void setFocusMode(bool enabled, Size viewportSize) {
    _focusMode = enabled;
    if (enabled) {
      fitPdfBody(viewportSize);
    } else {
      fitCanvas(viewportSize);
    }
  }

  List<NoteBlockModel> notesForPage(int pageIndex) =>
      _canvas.notes.where((n) => n.anchor.pageIndex == pageIndex).toList();

  List<ImageBlockModel> imagesForPage(int pageIndex) =>
      _canvas.images.where((img) => img.pageIndex == pageIndex).toList();

  void focusOnNote(NoteBlockModel note, Size viewportSize) {
    _lastViewportSize = viewportSize;
    final rect = noteWorldRect(note);
    if (rect == null) return;
    _focusMode = false;
    _zoom = ((viewportSize.width * 0.84) / math.max(180.0, rect.w)).clamp(
      0.65,
      2.2,
    );
    _pan = ui.Offset(
      viewportSize.width * 0.5 - (rect.x + rect.w * 0.5) * _zoom,
      viewportSize.height * 0.35 - (rect.y + rect.h * 0.5) * _zoom,
    );
    _resetTextSelection();
    _selectedNoteId = note.id;
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize, rerenderNotes: true);
  }

  void fitPdfBody(Size viewportSize) {
    if (item.isStandaloneNote) return fitCanvas(viewportSize);
    _lastViewportSize = viewportSize;
    if (_layout.pages.isEmpty || viewportSize.width <= 0) return;
    final curIdx = currentVisiblePage(viewportSize);
    final page = _layout.pages[curIdx.clamp(0, _layout.pages.length - 1)];
    if (!page.hasPdf) return fitCanvas(viewportSize);
    final pdf = page.pdfWorldRect;
    final hPad = viewportSize.width < PasteBreakpoints.compactMax ? 16.0 : 96.0;
    _zoom = ((viewportSize.width - hPad) / math.max(100.0, pdf.w)).clamp(
      0.45,
      2.8,
    );
    final x = (viewportSize.width - pdf.w * _zoom) * 0.5 - pdf.x * _zoom;
    _pan = ui.Offset(x, _pagePanY(pdf, viewportSize));
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize, rerenderNotes: true);
  }

  // Keep the page under the navigation reference point even when zoomed out
  // far enough that several whole sheets fit on the screen.
  double _pagePanY(RectPt sheet, Size viewportSize) {
    final top = math.max(
      20.0,
      viewportSize.height * .35 - sheet.h * _zoom * .5,
    );
    return top - sheet.y * _zoom;
  }

  void jumpToPage(int pageIndex, Size viewportSize) {
    _lastViewportSize = viewportSize;
    if (pageIndex < 0 || pageIndex >= _layout.pages.length) return;
    _resetTextSelection();
    final p = _layout.pages[pageIndex];
    final sheet = p.sheetWorldRect;
    final midX = viewportSize.width * .5;
    final center = (midX - _pan.dx) / _zoom;
    final recenter =
        sheet.w * _zoom <= viewportSize.width ||
        center < sheet.x ||
        center > sheet.maxX;
    final nextX = recenter ? midX - sheet.center.dx * _zoom : _pan.dx;
    _pan = ui.Offset(nextX, _pagePanY(sheet, viewportSize));
    if (!p.hasPdf && _tool == CanvasTool.textSelect) _tool = CanvasTool.pen;
    notifyListeners();
    ensureVisiblePagesRendered(viewportSize);
    _scheduleHighResLod(viewportSize);
  }

  int currentVisiblePage(Size viewportSize) {
    if (_layout.pages.isEmpty) return 0;
    final centerWorld = screenToWorld(
      ui.Offset(viewportSize.width * 0.5, viewportSize.height * 0.35),
    );
    final mapped = _layout.worldToPageLocal(
      centerWorld.dx,
      centerWorld.dy,
      nearest: true,
    );
    return mapped?.pageIndex ?? 0;
  }

  void _clearHighResTile() {
    if (_highResTile != null) {
      _highResTile!.image.dispose();
      _highResTile = null;
    }
  }

  // ---- PDFium Base + High-Zoom Sub-Region Tile Rendering ----

  void ensureVisiblePagesRendered(Size viewportSize) {
    if (_pdfDoc == null || _layout.pages.isEmpty) return;
    final topLeft = screenToWorld(ui.Offset.zero);
    final botRight = screenToWorld(
      ui.Offset(viewportSize.width, viewportSize.height),
    );
    final viewRect = RectPt.fromMinMax(
      topLeft.dx - 200,
      topLeft.dy - 400,
      botRight.dx + 200,
      botRight.dy + 400,
    );

    for (final p in _layout.pages) {
      final source = p.pdfIndex;
      if (source == null) continue;
      final intersects =
          p.sheetWorldRect.y <= viewRect.maxY &&
          p.sheetWorldRect.maxY >= viewRect.y;
      if (!intersects) continue;

      if (!_pdfBaseImages.containsKey(source) &&
          !_pdfBaseInFlight.contains(source)) {
        _renderPdfBasePage(source);
      }
      if (!_pdfPageTexts.containsKey(source) &&
          !_pdfTextsInFlight.contains(source)) {
        _loadPdfPageText(source);
      }
    }
  }

  /// Renders a high-DPI base page texture (up to 3600px longest edge, ~288 DPI)
  /// so pages stay razor-sharp at normal reading zoom and never vanish at any zoom.
  Future<void> _renderPdfBasePage(int pageIndex) async {
    final doc = _pdfDoc;
    if (doc == null || pageIndex >= doc.pages.length) return;
    _pdfBaseInFlight.add(pageIndex);
    try {
      final page = doc.pages[pageIndex];
      final desiredScale = (2.6 * _effectiveDpr).clamp(2.8, 4.0);
      final maxSide = math.max(page.width, page.height);
      final safeScale = math.min(desiredScale, 3600.0 / math.max(1.0, maxSide));
      final w = (page.width * safeScale).round().clamp(200, 3600);
      final h = (page.height * safeScale).round().clamp(200, 3600);
      final pdfImg = await page.render(
        fullWidth: w.toDouble(),
        fullHeight: h.toDouble(),
        width: w,
        height: h,
      );
      if (pdfImg == null || _disposed) {
        pdfImg?.dispose();
        return;
      }
      final decoded = await _decodeBgraPdfImage(pdfImg);
      if (_disposed) {
        decoded.dispose();
        return;
      }
      final old = _pdfBaseImages[pageIndex];
      _pdfBaseImages[pageIndex] = decoded;
      _pdfBaseScales[pageIndex] = w / math.max(1.0, page.width);
      old?.dispose();
      notifyListeners();
    } finally {
      _pdfBaseInFlight.remove(pageIndex);
    }
  }

  /// When zoomed in (`zoom > 1.15`), renders ONLY the visible viewport slice
  /// of the focused PDF page whenever needed screen DPI exceeds the base texture
  /// (capped safely at 3200x2400px).
  Future<void> _renderHighResViewportTile(Size viewportSize) async {
    final doc = _pdfDoc;
    if (doc == null || _layout.pages.isEmpty || _zoom <= 1.15) return;

    final seq = ++_highResTileSeq;
    final topLeft = screenToWorld(ui.Offset.zero);
    final botRight = screenToWorld(
      ui.Offset(viewportSize.width, viewportSize.height),
    );
    final viewRect = ui.Rect.fromLTRB(
      topLeft.dx,
      topLeft.dy,
      botRight.dx,
      botRight.dy,
    );

    // Find the PDF page occupying the largest visible area in the viewport
    PageLayout? bestPage;
    var bestArea = 0.0;
    for (final p in _layout.pages) {
      if (!p.hasPdf) continue;
      final inter = p.pdfWorldRect.toUiRect().intersect(viewRect);
      if (inter.isEmpty) continue;
      final area = inter.width * inter.height;
      if (area > bestArea) {
        bestArea = area;
        bestPage = p;
      }
    }
    final pageIdx = bestPage?.pdfIndex;
    if (bestPage == null || pageIdx == null || pageIdx >= doc.pages.length) {
      return;
    }
    final page = doc.pages[pageIdx];
    final pdfRect = bestPage.pdfWorldRect;
    final interWorld = pdfRect.toUiRect().intersect(viewRect);
    if (interWorld.isEmpty) return;

    // Local pt bounds inside [0..page.width] x [0..page.height]
    final localL = (interWorld.left - pdfRect.x).clamp(0.0, page.width);
    final localT = (interWorld.top - pdfRect.y).clamp(0.0, page.height);
    final localR = (interWorld.right - pdfRect.x).clamp(0.0, page.width);
    final localB = (interWorld.bottom - pdfRect.y).clamp(0.0, page.height);
    final subW = localR - localL;
    final subH = localB - localT;
    if (subW < 2.0 || subH < 2.0) return;

    // Cap rendered tile pixel dimensions to stay safely within GPU texture limits
    var tileScale = (_zoom * _effectiveDpr * 1.15).clamp(2.4, 8.0);
    if (subW * tileScale > 3200.0) tileScale = 3200.0 / subW;
    if (subH * tileScale > 2400.0) tileScale = 2400.0 / subH;
    final baseScale = _pdfBaseScales[pageIdx] ?? 0.0;
    // Never overlay a softer tile over an already-sharper high-DPI base page
    if (tileScale <= math.max(2.0, baseScale * 1.05)) {
      if (_highResTile != null && _highResTile!.pageIndex == pageIdx) {
        _clearHighResTile();
        notifyListeners();
      }
      return;
    }

    final fullW = page.width * tileScale;
    final fullH = page.height * tileScale;
    final pxX = (localL * tileScale)
        .floor()
        .clamp(0, math.max(0, fullW.floor() - 1))
        .toInt();
    final pxY = (localT * tileScale)
        .floor()
        .clamp(0, math.max(0, fullH.floor() - 1))
        .toInt();
    final pxW = (subW * tileScale)
        .ceil()
        .clamp(1, math.max(1, fullW.ceil() - pxX))
        .toInt();
    final pxH = (subH * tileScale)
        .ceil()
        .clamp(1, math.max(1, fullH.ceil() - pxY))
        .toInt();

    try {
      final pdfImg = await page.render(
        x: pxX,
        y: pxY,
        width: pxW,
        height: pxH,
        fullWidth: fullW,
        fullHeight: fullH,
      );
      if (pdfImg == null || _disposed || seq != _highResTileSeq) {
        pdfImg?.dispose();
        return;
      }
      final decoded = await _decodeBgraPdfImage(pdfImg);
      if (_disposed || seq != _highResTileSeq) {
        decoded.dispose();
        return;
      }
      final subRectPt = RectPt(
        x: pxX / tileScale,
        y: pxY / tileScale,
        w: pxW / tileScale,
        h: pxH / tileScale,
      );
      final old = _highResTile;
      _highResTile = HighResPdfTile(
        pageIndex: pageIdx,
        pageSubRect: subRectPt,
        image: decoded,
        zoom: _zoom,
      );
      old?.image.dispose();
      notifyListeners();
    } catch (_) {
      // Base page texture stays visible on any transient failure
    }
  }

  static Future<ui.Image> _decodeBgraPdfImage(PdfImage pdfImg) {
    final completer = Completer<ui.Image>();
    final copy = Uint8List.fromList(pdfImg.pixels);
    final w = pdfImg.width;
    final h = pdfImg.height;
    pdfImg.dispose();
    ui.decodeImageFromPixels(
      copy,
      w,
      h,
      ui.PixelFormat.bgra8888,
      completer.complete,
    );
    return completer.future;
  }

  Future<void> _loadPdfPageText(int pageIndex) async {
    final doc = _pdfDoc;
    if (doc == null || pageIndex >= doc.pages.length) return;
    _pdfTextsInFlight.add(pageIndex);
    try {
      final raw = await doc.pages[pageIndex].loadText();
      if (raw != null && !_disposed) {
        _pdfPageTexts[pageIndex] = raw;
        if (raw.fullText.trim().isNotEmpty) {
          unawaited(_repo.indexPdfPageText(item.id, pageIndex, raw.fullText));
        }
      }
    } catch (_) {
      // Ignore pages without text layer
    } finally {
      _pdfTextsInFlight.remove(pageIndex);
    }
  }

  // ---- Tools & Custom Canvas Size Config ----

  void setTool(CanvasTool t) {
    if (item.isStandaloneNote && t == CanvasTool.textSelect) return;
    _tool = t;
    if (t != CanvasTool.textSelect) _resetTextSelection();
    if (t != CanvasTool.eraser) {
      _eraserCursorWorld = null;
    }
    if (t != CanvasTool.lasso && t != CanvasTool.panSelect) {
      _activeLassoWorld.clear();
      _selectedStrokeIds.clear();
    }
    if (t != CanvasTool.panSelect) {
      _hoveredNoteId = null;
    }
    notifyListeners();
  }

  void setHoveredNoteId(String? noteId) {
    if (_hoveredNoteId == noteId) return;
    _hoveredNoteId = noteId;
    notifyListeners();
  }

  void setPenColor(int argb) {
    _penColorArgb = argb;
    if (_selectedStrokeIds.isNotEmpty) {
      unawaited(recolorSelectedStrokes(argb));
      return;
    }
    notifyListeners();
  }

  void setPenWidth(double w) {
    if (tool == CanvasTool.highlighter) {
      _highlighterWidthPt = w.clamp(12.0, 40.0);
    } else {
      _penWidthPt = w;
    }
    notifyListeners();
  }

  void setPressureEnabled(bool enabled) {
    _pressureEnabled = enabled;
    notifyListeners();
  }

  void setRectangularLasso(bool enabled) {
    _rectangularLasso = enabled;
    notifyListeners();
  }

  void setShape(InkShape shape) {
    _shape = shape;
    notifyListeners();
  }

  void setFingerAction(FingerAction action) {
    unawaited(AndroidPlatformService.instance.saveFingerAction(action));
    notifyListeners();
  }

  void setEraserMode(EraserMode mode) {
    _eraserMode = mode;
    notifyListeners();
  }

  void setEraserRadiusPt(double radiusPt) {
    _eraserRadiusPt = radiusPt.clamp(4.0, 32.0);
    notifyListeners();
  }

  void updateEraserCursor(ui.Offset? screenPos) {
    final next = screenPos == null ? null : screenToWorld(screenPos);
    if (_eraserCursorWorld == next) return;
    _eraserCursorWorld = next;
    notifyListeners();
  }

  Future<void> updateSheetConfig(SheetConfig cfg) async {
    _applySheetConfig(cfg);
    await _repo.setSheetConfig(item.id, cfg);
  }

  void _applySheetConfig(SheetConfig cfg) {
    final current = currentVisiblePage(_lastViewportSize);
    final oldOrigin = _layout.pages.elementAtOrNull(current)?.pdfWorldRect;
    _canvas = _canvas.copyWith(sheetConfig: cfg);
    _recomputeLayout();
    if (oldOrigin != null) {
      final newOrigin = _layout.pages[current].pdfWorldRect;
      _pan += ui.Offset(
        (oldOrigin.x - newOrigin.x) * _zoom,
        (oldOrigin.y - newOrigin.y) * _zoom,
      );
    }
    notifyListeners();
  }

  /// Smooth interactive on-canvas dragging of any sheet edge (left/right/top/bottom).
  void resizeCanvasEdgeLocally(SheetEdge edge, ui.Offset worldDelta) {
    final cfg = _canvas.sheetConfig;
    if (cfg.sizeMode == CanvasSizeMode.infinite) return;

    SheetConfig next;
    if (cfg.sizeMode == CanvasSizeMode.customSize) {
      next = switch (edge) {
        SheetEdge.right => cfg.copyWith(
          presetName: 'custom',
          customWidthPt: (cfg.customWidthPt + worldDelta.dx).clamp(
            320.0,
            12000.0,
          ),
        ),
        SheetEdge.left => cfg.copyWith(
          presetName: 'custom',
          customWidthPt: (cfg.customWidthPt - worldDelta.dx).clamp(
            320.0,
            12000.0,
          ),
        ),
        SheetEdge.bottom => cfg.copyWith(
          presetName: 'custom',
          customHeightPt: (cfg.customHeightPt + worldDelta.dy).clamp(
            320.0,
            12000.0,
          ),
        ),
        SheetEdge.top => cfg.copyWith(
          presetName: 'custom',
          customHeightPt: (cfg.customHeightPt - worldDelta.dy).clamp(
            320.0,
            12000.0,
          ),
        ),
      };
    } else {
      next = switch (edge) {
        SheetEdge.left => cfg.copyWith(
          leftMarginPt: (cfg.leftMarginPt - worldDelta.dx).clamp(16.0, 5000.0),
        ),
        SheetEdge.right => cfg.copyWith(
          rightMarginPt: (cfg.rightMarginPt + worldDelta.dx).clamp(
            16.0,
            5000.0,
          ),
        ),
        SheetEdge.top => cfg.copyWith(
          topMarginPt: (cfg.topMarginPt - worldDelta.dy).clamp(16.0, 3000.0),
        ),
        SheetEdge.bottom => cfg.copyWith(
          bottomMarginPt: (cfg.bottomMarginPt + worldDelta.dy).clamp(
            16.0,
            3000.0,
          ),
        ),
      };
    }

    _applySheetConfig(next);
  }

  Future<void> commitSheetConfig() async {
    await _repo.setSheetConfig(item.id, _canvas.sheetConfig);
  }

  Future<void> updatePreamble(String preamble) async {
    _canvas = _canvas.copyWith(preamble: preamble);
    notifyListeners();
    await _repo.setPreamble(item.id, preamble);
    await renderAllNotes();
  }

  // ---- Deterministic World-Space Geometry & Hit-Testing ----

  double noteHeightPt(NoteBlockModel note) {
    final render = _noteRenders[note.id];
    final bmp = displayImageForNote(note.id);
    final bodyH = (bmp != null && bmp.width > 0 && bmp.height > 0)
        ? note.anchor.widthPt * (bmp.height / bmp.width)
        : (render != null && render.heightPt > 0)
        ? render.heightPt
        : 76.0;
    return noteHeaderHeightPt + bodyH + noteBodyPadPt * 2;
  }

  RectPt? noteWorldRect(NoteBlockModel note) {
    final origin = _layout.pageLocalToWorld(
      note.anchor.pageIndex,
      note.anchor.xPt,
      note.anchor.yPt,
    );
    if (origin == null) return null;
    return RectPt(
      x: origin.dx,
      y: origin.dy,
      w: note.anchor.widthPt,
      h: noteHeightPt(note),
    );
  }

  RectPt? imageWorldRect(ImageBlockModel img) {
    final origin = _layout.pageLocalToWorld(img.pageIndex, img.xPt, img.yPt);
    if (origin == null) return null;
    return RectPt(x: origin.dx, y: origin.dy, w: img.widthPt, h: img.heightPt);
  }

  ({NoteBlockModel note, NoteHitPart part})? hitTestNotes(
    double wx,
    double wy,
  ) {
    final handleTol = (11.0 / _zoom).clamp(4.0, 26.0);
    final badgeHitR = (11.0 / _zoom).clamp(5.0, 24.0);
    final badgeHitR2 = badgeHitR * badgeHitR * 1.35;
    final editOffset = (22.0 / _zoom).clamp(12.0, 42.0);

    for (var i = _canvas.notes.length - 1; i >= 0; i--) {
      final n = _canvas.notes[i];
      if (!_onSheet(n.anchor.pageIndex, wx, wy)) continue;
      final r = noteWorldRect(n);
      if (r == null) continue;
      final isSelected = _selectedNoteId == n.id || _editingNoteId == n.id;

      if (isSelected) {
        // Delete [x] badge centered at top-right corner (r.maxX, r.y)
        final dxDel = wx - r.maxX;
        final dyDel = wy - r.y;
        if (dxDel * dxDel + dyDel * dyDel <= badgeHitR2) {
          return (note: n, part: NoteHitPart.deleteButton);
        }
        // Edit [✎] badge centered to the left of [x] on top edge
        final dxEdit = wx - (r.maxX - editOffset);
        final dyEdit = wy - r.y;
        if (dxEdit * dxEdit + dyEdit * dyEdit <= badgeHitR2) {
          return (note: n, part: NoteHitPart.editButton);
        }
        // Right-edge width resize handle
        final resizeRect = RectPt(
          x: r.maxX - handleTol * 0.5,
          y: r.y + badgeHitR * 0.8,
          w: handleTol * 1.4,
          h: math.max(12.0, r.h - badgeHitR * 0.8),
        );
        if (_rectContains(resizeRect, wx, wy)) {
          return (note: n, part: NoteHitPart.resizeRight);
        }
      }

      if (_rectContains(r, wx, wy)) {
        return (note: n, part: NoteHitPart.body);
      }
    }
    return null;
  }

  ({ImageBlockModel image, ImageHitPart part})? hitTestImages(
    double wx,
    double wy,
  ) {
    final handleR = (11.0 / _zoom).clamp(5.0, 28.0);

    for (var i = _canvas.images.length - 1; i >= 0; i--) {
      final img = _canvas.images[i];
      if (!_onSheet(img.pageIndex, wx, wy)) continue;
      final r = imageWorldRect(img);
      if (r == null) continue;
      final isSelected = _selectedImageId == img.id;

      if (isSelected) {
        // Top-right delete circle
        final dxDel = wx - r.maxX;
        final dyDel = wy - r.y;
        if (dxDel * dxDel + dyDel * dyDel <= handleR * handleR * 1.35) {
          return (image: img, part: ImageHitPart.deleteButton);
        }
        // Bottom-right resize handle
        final dxRes = wx - r.maxX;
        final dyRes = wy - r.maxY;
        if (dxRes * dxRes + dyRes * dyRes <= handleR * handleR * 1.55) {
          return (image: img, part: ImageHitPart.resizeBottomRight);
        }
      }

      if (_rectContains(r, wx, wy)) {
        return (image: img, part: ImageHitPart.body);
      }
    }
    return null;
  }

  ({int pageIndex, SheetEdge edge})? hitTestSheetEdge(double wx, double wy) {
    if (_canvas.sheetConfig.sizeMode == CanvasSizeMode.infinite) return null;
    final tol = (9.0 / _zoom).clamp(4.0, 24.0);
    for (final p in _layout.pages) {
      final s = p.sheetWorldRect;
      if (wy >= s.y - tol && wy <= s.maxY + tol) {
        if ((wx - s.maxX).abs() <= tol) {
          return (pageIndex: p.pageIndex, edge: SheetEdge.right);
        }
        if ((wx - s.x).abs() <= tol) {
          return (pageIndex: p.pageIndex, edge: SheetEdge.left);
        }
      }
      if (wx >= s.x - tol && wx <= s.maxX + tol) {
        if ((wy - s.maxY).abs() <= tol) {
          return (pageIndex: p.pageIndex, edge: SheetEdge.bottom);
        }
        if ((wy - s.y).abs() <= tol) {
          return (pageIndex: p.pageIndex, edge: SheetEdge.top);
        }
      }
    }
    return null;
  }

  static bool _rectContains(RectPt r, double x, double y) =>
      x >= r.x && x <= r.maxX && y >= r.y && y <= r.maxY;

  bool _onSheet(int page, double x, double y) =>
      page >= 0 &&
      page < _layout.pages.length &&
      (_layout.isInfinite ||
          _rectContains(_layout.pages[page].sheetWorldRect, x, y));

  // ---- Vector Ink Drawing & Erasing ----

  void beginStroke(
    ui.Offset screenPos, {
    required double pressure,
    double tiltX = 0,
    double tiltY = 0,
  }) {
    cancelActiveStroke();
    final world = screenToWorld(screenPos);
    final mapped = _layout.worldToPageLocal(world.dx, world.dy);
    if (mapped == null) return;
    _activeStrokePage = mapped.pageIndex;
    _strokeStart = ui.Offset(mapped.localX, mapped.localY);
    _lastPointTimeMs = DateTime.now().millisecondsSinceEpoch;
    _activeInk = _InkPath(
      _layout.localBounds(mapped.pageIndex),
      StrokePoint(
        x: mapped.localX,
        y: mapped.localY,
        pressure: pressure.clamp(0.05, 1.0),
        tiltX: tiltX,
        tiltY: tiltY,
      ),
    );
    _inkRepaint.value++;
  }

  void appendStrokePoint(
    ui.Offset screenPos, {
    required double pressure,
    double tiltX = 0,
    double tiltY = 0,
  }) {
    final ink = _activeInk;
    final pageIdx = _activeStrokePage;
    if (ink == null || pageIdx == null || pageIdx >= _layout.pages.length) {
      return;
    }
    final world = screenToWorld(screenPos);
    final origin = _layout.pages[pageIdx].pdfWorldRect;
    final local = world - ui.Offset(origin.x, origin.y);
    if (tool == CanvasTool.shape) {
      final end = ink.bounds == null
          ? local
          : _fitPosition(local, ui.Size.zero, ink.bounds!);
      ink.segments.single
        ..clear()
        ..addAll(
          _shapeOutline(
            _strokeStart,
            end,
          ).map((p) => StrokePoint(x: p.dx, y: p.dy)),
        );
    } else {
      final now = DateTime.now().millisecondsSinceEpoch;
      final added = ink.add(
        StrokePoint(
          x: local.dx,
          y: local.dy,
          pressure: pressure.clamp(0.05, 1.0),
          tiltX: tiltX,
          tiltY: tiltY,
          dtMs: (now - _lastPointTimeMs).clamp(0, 60000),
        ),
      );
      if (!added) return;
      _lastPointTimeMs = now;
    }
    // Only repaint the transparent live ink layer for high-rate pen samples.
    _inkRepaint.value++;
  }

  // Shapes use the same page-local points as ink so erasing, selection, history
  // and sync all continue to operate on a single stroke.
  List<ui.Offset> _shapeOutline(ui.Offset start, ui.Offset end) {
    if ((end - start).distance * _zoom < 1) return [start];
    if (_shape == InkShape.line) return [start, end];
    if (_shape == InkShape.rectangle) return _rectangleOutline(start, end);
    final bounds = ui.Rect.fromPoints(start, end);
    final samples = (bounds.longestSide / 2).ceil().clamp(48, 256);
    return List.generate(samples + 1, (i) {
      final theta = 2 * math.pi * i / samples;
      return bounds.center +
          ui.Offset(
            math.cos(theta) * bounds.width / 2,
            math.sin(theta) * bounds.height / 2,
          );
    });
  }

  static List<ui.Offset> _rectangleOutline(ui.Offset start, ui.Offset end) => [
    start,
    ui.Offset(end.dx, start.dy),
    end,
    ui.Offset(start.dx, end.dy),
    start,
  ];

  Future<void> endStroke() async {
    final page = _activeStrokePage;
    final ink = _activeInk;
    cancelActiveStroke();
    if (page == null || ink == null) return;
    if (tool == CanvasTool.shape && ink.segments.single.length < 2) return;
    await _commitInk(page, ink, strokeTool, _penColorArgb, penWidthPt);
  }

  void cancelActiveStroke() {
    if (_activeInk == null) return;
    _activeStrokePage = null;
    _activeInk = null;
    _inkRepaint.value++;
  }

  Future<void> commitNativeStylusStroke(
    NativeStylusStrokeEvent event,
    ui.Offset viewportOriginGlobal,
  ) async {
    if (_disposed || event.samples.isEmpty || _layout.pages.isEmpty) return;
    ui.Offset toWorld(NativeStylusSample s) =>
        screenToWorld(ui.Offset(s.xLogical, s.yLogical) - viewportOriginGlobal);
    final first = toWorld(event.samples.first);
    final mapped = _layout.worldToPageLocal(first.dx, first.dy);
    if (mapped == null) return;
    final origin = _layout.pages[mapped.pageIndex].pdfWorldRect;
    StrokePoint toPoint(NativeStylusSample sample) {
      final world = toWorld(sample);
      return StrokePoint(
        x: world.dx - origin.x,
        y: world.dy - origin.y,
        pressure: sample.pressure.clamp(0.05, 1.0),
        tiltX: sample.tilt,
        dtMs: sample.dtMs,
      );
    }

    final ink = _InkPath(
      _layout.localBounds(mapped.pageIndex),
      toPoint(event.samples.first),
    );
    for (final sample in event.samples.skip(1)) {
      ink.add(toPoint(sample));
    }
    final brush = StrokeTool.fromWire(event.tool);
    final width =
        event.widthPt ??
        (brush == StrokeTool.highlighter ? _highlighterWidthPt : _penWidthPt);
    await _commitInk(mapped.pageIndex, ink, brush, event.colorArgb, width);
  }

  Future<void> _commitInk(
    int page,
    _InkPath ink,
    StrokeTool brush,
    int color,
    double width,
  ) async {
    final time = DateTime.now();
    final added = [
      for (final (index, points) in ink.segments.indexed)
        StrokeModel(
          id: 'st_${time.microsecondsSinceEpoch}_$index',
          pageIndex: page,
          tool: brush,
          colorArgb: color,
          baseWidthPt: width,
          opacity: brush == StrokeTool.highlighter ? 0.34 : 1.0,
          points: points,
          bbox: StrokeModel.computeBbox(points, width + 2.0),
          createdAt: time.millisecondsSinceEpoch,
        ),
    ];
    _canvas = _canvas.copyWith(strokes: [..._canvas.strokes, ...added]);
    _history.record(CanvasEdit(after: added));
    notifyListeners();
    for (final stroke in added) {
      await _repo.upsertStroke(item.id, stroke);
    }
  }

  Future<void> undo() => _replay(undoing: true);

  Future<void> redo() => _replay(undoing: false);

  Future<void> _replay({required bool undoing}) async {
    if (_editingPages || _lastEraseWorld != null || _activeInk != null) return;
    final edit = undoing ? _history.undo() : _history.redo();
    if (edit == null) return;
    _resetTextSelection();
    await _applyEdit(edit);
    if (!_disposed) _flash(undoing ? '已撤销' : '已重做');
  }

  Future<void> _commitEdit(CanvasEdit edit, {String? typingNoteId}) {
    _history.record(edit, typingNoteId: typingNoteId);
    return _applyEdit(edit);
  }

  // Apply the same delta to the view and the vault. In-place changes never
  // delete and recreate an existing object (in particular its Loro text).
  Future<void> _applyEdit(CanvasEdit edit) async {
    final deleted = edit.deleted.toList();
    for (final e in deleted) {
      switch (e) {
        case StrokeModel():
          _selectedStrokeIds.remove(e.id);
        case HighlightModel():
          if (_selectedHighlightId == e.id) _selectedHighlightId = null;
        case NoteBlockModel():
          if (_selectedNoteId == e.id) _selectedNoteId = null;
          if (_editingNoteId == e.id) _editingNoteId = null;
          if (_hoveredNoteId == e.id) _hoveredNoteId = null;
          if (_noteBeforeDrag?.id == e.id) _noteBeforeDrag = null;
          _clearNoteCache(e.id);
        case ImageBlockModel():
          if (_selectedImageId == e.id) _selectedImageId = null;
          if (_imageBeforeDrag?.id == e.id) _imageBeforeDrag = null;
      }
    }
    // A pending autosave must not overwrite an undo or recreate a deleted note.
    if (_pendingTextId != null &&
        edit.before
            .followedBy(edit.after)
            .whereType<NoteBlockModel>()
            .any((n) => n.id == _pendingTextId)) {
      _noteDebounce?.cancel();
      _pendingTextId = null;
    }
    _canvas = edit.applyTo(_canvas);
    notifyListeners();
    await Future.wait<void>([
      for (final e in deleted) _repo.deleteElement(item.id, e),
      for (final e in edit.after) _repo.saveElement(item.id, e),
    ]);
    if (_disposed) return;
    for (final img in edit.after.whereType<ImageBlockModel>()) {
      unawaited(_ensureImageDecoded(img));
    }
    for (final note in edit.after.whereType<NoteBlockModel>()) {
      if (_canvas.notes.contains(note)) {
        await renderNote(note, fitAfterEdit: true);
      }
    }
  }

  // ---- Dual-Mode Vector Eraser (Partial Swept-Segment vs Whole-Stroke) ----

  void beginEraseGesture(ui.Offset screenPos) {
    _eraseOriginalStrokeIds
      ..clear()
      ..addAll(_canvas.strokes.map((s) => s.id));
    _erasePreSnapshots
      ..clear()
      ..addEntries(_canvas.strokes.map((s) => MapEntry(s.id, s)));
    _pendingEraseDeletedIds.clear();
    _pendingEraseUpsertedIds.clear();
    final world = screenToWorld(screenPos);
    _lastEraseWorld = world;
    _eraserCursorWorld = world;
    _applyEraseAtWorld(world);
    notifyListeners();
  }

  void continueEraseGesture(ui.Offset screenPos) {
    final curr = screenToWorld(screenPos);
    final prev = _lastEraseWorld;
    _eraserCursorWorld = curr;
    _lastEraseWorld = curr;
    if (prev == null) {
      _applyEraseAtWorld(curr);
      notifyListeners();
      return;
    }

    final dist = (curr - prev).distance;
    final step = math.max(1.5, _eraserRadiusPt * 0.45);
    final steps = math.max(1, (dist / step).ceil());
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final sample = ui.Offset(
        prev.dx + (curr.dx - prev.dx) * t,
        prev.dy + (curr.dy - prev.dy) * t,
      );
      _applyEraseAtWorld(sample);
    }
    notifyListeners();
  }

  Future<void> finishEraseGesture() async {
    _lastEraseWorld = null;
    if (_tool != CanvasTool.eraser) {
      _eraserCursorWorld = null;
    }
    final toDelete = Set<String>.from(_pendingEraseDeletedIds);
    _selectedStrokeIds.removeAll(toDelete);
    final toUpsertIds = Set<String>.from(_pendingEraseUpsertedIds);
    final removedSnaps = [
      for (final id in toDelete)
        if (_erasePreSnapshots.containsKey(id)) _erasePreSnapshots[id]!,
    ];
    final addedSnaps = [
      for (final s in _canvas.strokes)
        if (toUpsertIds.contains(s.id)) s,
    ];
    if (removedSnaps.isNotEmpty || addedSnaps.isNotEmpty) {
      _history.record(CanvasEdit(before: removedSnaps, after: addedSnaps));
    }
    _pendingEraseDeletedIds.clear();
    _pendingEraseUpsertedIds.clear();
    _eraseOriginalStrokeIds.clear();
    _erasePreSnapshots.clear();
    notifyListeners();

    for (final id in toDelete) {
      await _repo.deleteStroke(item.id, id);
    }
    if (toUpsertIds.isNotEmpty) {
      for (final s in _canvas.strokes) {
        if (toUpsertIds.contains(s.id)) {
          await _repo.upsertStroke(item.id, s);
        }
      }
    }
  }

  /// A second finger or an Android cancellation can turn a provisional erase
  /// into navigation. Restore its changes before anything reaches the vault.
  void cancelEraseGesture() {
    if (_lastEraseWorld == null) return;
    final remaining = {
      for (final s in _canvas.strokes)
        if (!_pendingEraseUpsertedIds.contains(s.id)) s.id: s,
    };
    _canvas = _canvas.copyWith(
      strokes: [
        for (final original in _erasePreSnapshots.values)
          if (_pendingEraseDeletedIds.contains(original.id))
            original
          else
            ?remaining.remove(original.id),
        ...remaining.values,
      ],
    );
    _lastEraseWorld = null;
    _eraserCursorWorld = null;
    _eraseOriginalStrokeIds.clear();
    _erasePreSnapshots.clear();
    _pendingEraseDeletedIds.clear();
    _pendingEraseUpsertedIds.clear();
    notifyListeners();
  }

  void _applyEraseAtWorld(ui.Offset worldPos) {
    if (_layout.pages.isEmpty || _canvas.strokes.isEmpty) return;

    var mutated = false;
    final nextStrokes = <StrokeModel>[];
    final nowMicros = DateTime.now().microsecondsSinceEpoch;

    for (final s in _canvas.strokes) {
      if (!_onSheet(s.pageIndex, worldPos.dx, worldPos.dy)) {
        nextStrokes.add(s);
        continue;
      }
      final origin = _layout.pages[s.pageIndex].pdfWorldRect;
      final lx = worldPos.dx - origin.x;
      final ly = worldPos.dy - origin.y;
      final radius = _eraserRadiusPt + s.baseWidthPt * 0.35;

      // O(1) bbox reject
      if (lx < s.bbox.x - radius ||
          lx > s.bbox.maxX + radius ||
          ly < s.bbox.y - radius ||
          ly > s.bbox.maxY + radius) {
        nextStrokes.add(s);
        continue;
      }

      if (_eraserMode == EraserMode.wholeStroke) {
        if (_strokeHitsPoint(s, lx, ly, radius * radius)) {
          mutated = true;
          _markStrokeRemovedDuringErase(s.id);
          continue;
        }
        nextStrokes.add(s);
      } else {
        final pieces = clipPolylineOutsideCircle(s.points, lx, ly, radius);
        if (pieces == null) {
          nextStrokes.add(s);
          continue;
        }
        mutated = true;
        _markStrokeRemovedDuringErase(s.id);
        for (final piece in pieces) {
          final pieceId = 'st_${nowMicros}_${++_splitPieceCounter}';
          final splitStroke = s.copyWith(
            id: pieceId,
            points: piece,
            bbox: StrokeModel.computeBbox(piece, s.baseWidthPt + 2.0),
          );
          nextStrokes.add(splitStroke);
          _pendingEraseUpsertedIds.add(pieceId);
        }
      }
    }

    if (mutated) {
      _canvas = _canvas.copyWith(strokes: nextStrokes);
    }
  }

  void _markStrokeRemovedDuringErase(String strokeId) {
    if (_eraseOriginalStrokeIds.contains(strokeId)) {
      _pendingEraseDeletedIds.add(strokeId);
    } else {
      _pendingEraseUpsertedIds.remove(strokeId);
    }
  }

  /// Clips a stroke polyline against an eraser circle `(cx, cy, radius)`.
  /// Returns `null` if untouched; otherwise returns 0..N surviving disjoint pieces
  /// with exact linearly-interpolated boundary points (including pressure).
  static List<List<StrokePoint>>? clipPolylineOutsideCircle(
    List<StrokePoint> pts,
    double cx,
    double cy,
    double radius,
  ) {
    if (pts.isEmpty) return null;
    final r2 = radius * radius;
    if (pts.length == 1) {
      final dx = pts[0].x - cx;
      final dy = pts[0].y - cy;
      return dx * dx + dy * dy <= r2 ? const [] : null;
    }

    var touched = false;
    final pieces = <List<StrokePoint>>[];
    var cur = <StrokePoint>[];

    void appendPt(StrokePoint p) {
      if (cur.isNotEmpty) {
        final last = cur.last;
        final dx = p.x - last.x;
        final dy = p.y - last.y;
        if (dx * dx + dy * dy < 1e-4) return;
      }
      cur.add(p);
    }

    void flushCur() {
      if (cur.length >= 2 && _polylineLength(cur) >= 0.6) {
        pieces.add(cur);
      }
      cur = <StrokePoint>[];
    }

    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i];
      final b = pts[i + 1];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final fx = a.x - cx;
      final fy = a.y - cy;
      final qa = dx * dx + dy * dy;

      if (qa < 1e-8) {
        if (fx * fx + fy * fy <= r2) {
          touched = true;
          flushCur();
        } else {
          appendPt(a);
          appendPt(b);
        }
        continue;
      }

      final qb = 2.0 * (fx * dx + fy * dy);
      final qc = fx * fx + fy * fy - r2;
      final disc = qb * qb - 4.0 * qa * qc;
      if (disc <= 0.0) {
        appendPt(a);
        appendPt(b);
        continue;
      }

      final sqrtDisc = math.sqrt(disc);
      final t1 = (-qb - sqrtDisc) / (2.0 * qa);
      final t2 = (-qb + sqrtDisc) / (2.0 * qa);
      final u1 = t1.clamp(0.0, 1.0);
      final u2 = t2.clamp(0.0, 1.0);

      if (u2 <= u1 + 1e-5) {
        appendPt(a);
        appendPt(b);
        continue;
      }

      touched = true;
      if (u1 > 1e-4) {
        appendPt(a);
        appendPt(_lerpStrokePoint(a, b, u1));
        flushCur();
      } else {
        flushCur();
      }

      if (u2 < 1.0 - 1e-4) {
        appendPt(_lerpStrokePoint(a, b, u2));
        appendPt(b);
      }
    }

    flushCur();
    return touched ? pieces : null;
  }

  static StrokePoint _lerpStrokePoint(StrokePoint a, StrokePoint b, double t) =>
      StrokePoint(
        x: a.x + (b.x - a.x) * t,
        y: a.y + (b.y - a.y) * t,
        pressure: a.pressure + (b.pressure - a.pressure) * t,
        tiltX: a.tiltX + (b.tiltX - a.tiltX) * t,
        tiltY: a.tiltY + (b.tiltY - a.tiltY) * t,
        dtMs: (a.dtMs + (b.dtMs - a.dtMs) * t).round(),
      );

  static double _polylineLength(List<StrokePoint> pts) {
    var total = 0.0;
    for (var i = 1; i < pts.length; i++) {
      final dx = pts[i].x - pts[i - 1].x;
      final dy = pts[i].y - pts[i - 1].y;
      total += math.sqrt(dx * dx + dy * dy);
    }
    return total;
  }

  // ---- Ink Lasso Selection & Multi-Stroke Drag ----

  ui.Rect? get selectedStrokesWorldBounds {
    if (_selectedStrokeIds.isEmpty || _layout.pages.isEmpty) return null;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    var found = false;

    for (final s in _canvas.strokes) {
      if (!_selectedStrokeIds.contains(s.id)) continue;
      if (s.pageIndex < 0 || s.pageIndex >= _layout.pages.length) continue;
      final origin = _layout.pages[s.pageIndex].pdfWorldRect;
      minX = math.min(minX, origin.x + s.bbox.x);
      minY = math.min(minY, origin.y + s.bbox.y);
      maxX = math.max(maxX, origin.x + s.bbox.maxX);
      maxY = math.max(maxY, origin.y + s.bbox.maxY);
      found = true;
    }
    if (!found) return null;
    return ui.Rect.fromLTRB(minX - 4.0, minY - 4.0, maxX + 4.0, maxY + 4.0);
  }

  LassoHitPart? hitTestLassoSelection(double wx, double wy) {
    final bounds = selectedStrokesWorldBounds;
    if (bounds == null) return null;
    final hitR = (11.0 / _zoom).clamp(5.0, 26.0);
    final dxDel = wx - bounds.right;
    final dyDel = wy - bounds.top;
    if (dxDel * dxDel + dyDel * dyDel <= hitR * hitR * 1.4) {
      return LassoHitPart.deleteButton;
    }
    if (bounds.inflate(6.0 / _zoom).contains(ui.Offset(wx, wy))) {
      return LassoHitPart.moveBody;
    }
    return null;
  }

  void beginLasso(ui.Offset screenPos) {
    _lassoOvershoot = ui.Offset.zero;
    _selectedStrokeIds.clear();
    _activeLassoWorld
      ..clear()
      ..add(screenToWorld(screenPos));
    notifyListeners();
  }

  void appendLassoPoint(ui.Offset screenPos) {
    final w = screenToWorld(screenPos);
    if (rectangularLasso && _activeLassoWorld.isNotEmpty) {
      final outline = _rectangleOutline(_activeLassoWorld.first, w);
      _activeLassoWorld
        ..clear()
        ..addAll(outline);
      notifyListeners();
      return;
    }
    if (_activeLassoWorld.isNotEmpty) {
      final minDist = 2.0 / _zoom;
      if ((w - _activeLassoWorld.last).distance < minDist) return;
    }
    _activeLassoWorld.add(w);
    notifyListeners();
  }

  void endLasso() {
    if (_activeLassoWorld.length >= 3 && _layout.pages.isNotEmpty) {
      var minX = double.infinity;
      var minY = double.infinity;
      var maxX = double.negativeInfinity;
      var maxY = double.negativeInfinity;
      for (final p in _activeLassoWorld) {
        if (p.dx < minX) minX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy > maxY) maxY = p.dy;
      }
      final polyBounds = ui.Rect.fromLTRB(minX, minY, maxX, maxY);
      if (polyBounds.width > 3.0 / _zoom || polyBounds.height > 3.0 / _zoom) {
        for (final s in _canvas.strokes) {
          if (s.pageIndex < 0 || s.pageIndex >= _layout.pages.length) continue;
          final origin = _layout.pages[s.pageIndex].pdfWorldRect;
          final strokeRect = ui.Rect.fromLTWH(
            origin.x + s.bbox.x,
            origin.y + s.bbox.y,
            s.bbox.w,
            s.bbox.h,
          );
          if (!strokeRect.overlaps(polyBounds)) continue;
          if (!_layout.isInfinite &&
              !strokeRect.overlaps(
                _layout.pages[s.pageIndex].sheetWorldRect.toUiRect(),
              )) {
            continue;
          }
          if (_strokeInsidePolygon(s, origin, _activeLassoWorld)) {
            _selectedStrokeIds.add(s.id);
          }
        }
      }
    }
    _activeLassoWorld.clear();
    notifyListeners();
  }

  void clearLassoSelection() {
    if (_selectedStrokeIds.isEmpty && _activeLassoWorld.isEmpty) return;
    _selectedStrokeIds.clear();
    _activeLassoWorld.clear();
    notifyListeners();
  }

  void moveSelectedStrokesLocally(ui.Offset worldDelta) {
    if (_selectedStrokeIds.isEmpty || _layout.pages.isEmpty) return;
    final pages = _layout.pages;
    final groups = <int, ui.Rect>{};
    for (final s in _canvas.strokes) {
      if (!_selectedStrokeIds.contains(s.id) ||
          s.pageIndex < 0 ||
          s.pageIndex >= pages.length) {
        continue;
      }
      final origin = pages[s.pageIndex].pdfWorldRect;
      final points = StrokeModel.computeBbox(
        s.points,
        0,
      ).toUiRect().shift(ui.Offset(origin.x, origin.y));
      groups[s.pageIndex] =
          groups[s.pageIndex]?.expandToInclude(points) ?? points;
    }
    if (groups.isEmpty) return;

    // Keep the relative positions of selected strokes. Remember the pointer
    // motion through a gap so dragging a whole group to another page works.
    final requested = worldDelta + _lassoOvershoot;
    var delta = requested;
    int? destination;
    if (groups.length == 1) {
      final rect = groups.values.single;
      final target = rect.center + requested;
      final hit = _layout.worldToPageLocal(target.dx, target.dy);
      if (hit != null) {
        final sheet = pages[hit.pageIndex].sheetWorldRect;
        if (_layout.isInfinite ||
            (rect.width <= sheet.w && rect.height <= sheet.h)) {
          destination = hit.pageIndex;
        }
      }
    }
    if (!_layout.isInfinite) {
      for (final group in groups.entries) {
        final sheet = pages[destination ?? group.key].sheetWorldRect.toUiRect();
        final rect = group.value;
        delta =
            _fitPosition(rect.topLeft + delta, rect.size, sheet) - rect.topLeft;
      }
    }
    _lassoOvershoot = requested - delta;
    if (delta == ui.Offset.zero) return;
    _strokesBeforeDrag ??= _canvas.strokes
        .where((s) => _selectedStrokeIds.contains(s.id))
        .toList();

    final next = List<StrokeModel>.from(_canvas.strokes);
    for (final (index, s) in _canvas.strokes.indexed) {
      if (!_selectedStrokeIds.contains(s.id) ||
          !groups.containsKey(s.pageIndex)) {
        continue;
      }
      final page = destination ?? s.pageIndex;
      final oldOrigin = pages[s.pageIndex].pdfWorldRect;
      final origin = pages[page].pdfWorldRect;
      final dx = delta.dx + oldOrigin.x - origin.x;
      final dy = delta.dy + oldOrigin.y - origin.y;
      final points = [
        for (final p in s.points)
          StrokePoint(
            x: p.x + dx,
            y: p.y + dy,
            pressure: p.pressure,
            tiltX: p.tiltX,
            tiltY: p.tiltY,
            dtMs: p.dtMs,
          ),
      ];
      next[index] = s.copyWith(
        pageIndex: page,
        points: points,
        bbox: StrokeModel.computeBbox(points, s.baseWidthPt + 2.0),
      );
    }
    _canvas = _canvas.copyWith(strokes: next);
    notifyListeners();
  }

  Future<void> commitSelectedStrokes() async {
    _lassoOvershoot = ui.Offset.zero;
    final old = _strokesBeforeDrag;
    _strokesBeforeDrag = null;
    if (old == null) return;
    final ids = old.map((e) => e.id).toSet();
    final moved = _canvas.strokes.where((s) => ids.contains(s.id)).toList();
    if (old.length != moved.length) return;
    _history.record(CanvasEdit(before: old, after: moved));
    notifyListeners();
    for (final s in moved) {
      await _repo.upsertStroke(item.id, s);
    }
  }

  Future<void> recolorSelectedStrokes(int argb) async {
    if (_selectedStrokeIds.isEmpty) return;
    final strokes = _canvas.strokes
        .where((s) => _selectedStrokeIds.contains(s.id) && s.colorArgb != argb)
        .toList();
    if (strokes.isEmpty) return;
    await _commitEdit(
      CanvasEdit(
        before: strokes,
        after: [for (final s in strokes) s.copyWith(colorArgb: argb)],
      ),
    );
  }

  Future<void> deleteSelectedStrokes() async {
    if (_selectedStrokeIds.isEmpty) return;
    final strokes = _canvas.strokes
        .where((s) => _selectedStrokeIds.contains(s.id))
        .toList();
    await _commitEdit(CanvasEdit(before: strokes));
  }

  static bool _strokeInsidePolygon(
    StrokeModel s,
    RectPt origin,
    List<ui.Offset> poly,
  ) {
    final pts = s.points;
    if (pts.isEmpty) return false;
    var total = 0;
    var inside = 0;

    void testPt(double lx, double ly) {
      total++;
      if (_pointInPolygon(origin.x + lx, origin.y + ly, poly)) {
        inside++;
      }
    }

    for (var i = 0; i < pts.length; i++) {
      testPt(pts[i].x, pts[i].y);
      if (i + 1 < pts.length) {
        final a = pts[i];
        final b = pts[i + 1];
        final dist = math.sqrt(
          (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y),
        );
        final sub = (dist / 12.0).floor().clamp(0, 16);
        for (var k = 1; k <= sub; k++) {
          final t = k / (sub + 1);
          testPt(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
        }
      }
    }
    return total > 0 && inside * 100 >= total * 45;
  }

  static bool _pointInPolygon(double x, double y, List<ui.Offset> poly) {
    var inside = false;
    final n = poly.length;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final xi = poly[i].dx;
      final yi = poly[i].dy;
      final xj = poly[j].dx;
      final yj = poly[j].dy;
      final denom = yj - yi;
      final intersects =
          ((yi > y) != (yj > y)) &&
          (x < (xj - xi) * (y - yi) / (denom == 0.0 ? 1e-9 : denom) + xi);
      if (intersects) inside = !inside;
    }
    return inside;
  }

  static bool _strokeHitsPoint(StrokeModel s, double px, double py, double r2) {
    final pts = s.points;
    if (pts.isEmpty) return false;
    if (pts.length == 1) {
      final dx = px - pts[0].x;
      final dy = py - pts[0].y;
      return dx * dx + dy * dy <= r2;
    }
    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i];
      final b = pts[i + 1];
      final abx = b.x - a.x;
      final aby = b.y - a.y;
      final lenSq = abx * abx + aby * aby;
      final t = lenSq <= 1e-6
          ? 0.0
          : (((px - a.x) * abx + (py - a.y) * aby) / lenSq).clamp(0.0, 1.0);
      final cx = a.x + t * abx;
      final cy = a.y + t * aby;
      final dx = px - cx;
      final dy = py - cy;
      if (dx * dx + dy * dy <= r2) return true;
    }
    return false;
  }

  // ---- Native PDF Text Selection & Margin Derivation ----

  HighlightModel? hitTestHighlight(double wx, double wy) {
    final page = _layout.worldToPageLocal(wx, wy);
    if (page == null) return null;
    for (final h in _canvas.highlights.reversed) {
      if (h.pageIndex != page.pageIndex) continue;
      if (h.rects.any((r) => _rectContains(r, page.localX, page.localY))) {
        return h;
      }
    }
    return null;
  }

  void selectHighlight(String id) {
    _resetTextSelection();
    _selectedHighlightId = id;
    _selectedNoteId = _editingNoteId = _selectedImageId = null;
    _selectedStrokeIds.clear();
    notifyListeners();
  }

  void beginTextSelection(ui.Offset screenPos) {
    _resetTextSelection();
    _selectedNoteId = _editingNoteId = _selectedImageId = null;
    final world = screenToWorld(screenPos);
    final mapped = _layout.worldToPageLocal(world.dx, world.dy);
    if (mapped == null) {
      notifyListeners();
      return;
    }
    final charIdx = _nearestCharIndex(
      mapped.pageIndex,
      mapped.localX,
      mapped.localY,
    );
    if (charIdx == null) {
      notifyListeners();
      return;
    }
    _selPage = mapped.pageIndex;
    _selAnchorChar = charIdx;
    _updateTextSelectionRange(mapped.pageIndex, charIdx, charIdx);
  }

  void updateTextSelection(ui.Offset screenPos) {
    final pageIdx = _selPage;
    final anchor = _selAnchorChar;
    if (pageIdx == null || anchor == null) return;
    final world = screenToWorld(screenPos);
    final p = _layout.pages[pageIdx];
    final lx = world.dx - p.pdfWorldRect.x;
    final ly = world.dy - p.pdfWorldRect.y;
    final endIdx = _nearestCharIndex(pageIdx, lx, ly);
    if (endIdx == null) return;
    _updateTextSelectionRange(pageIdx, anchor, endIdx);
  }

  void _resetTextSelection() {
    _selPage = _selAnchorChar = null;
    _selectionDraft = null;
    _selectedHighlightId = null;
  }

  void clearTextSelection() {
    if (_selectionDraft == null &&
        _selPage == null &&
        _selectedHighlightId == null) {
      return;
    }
    _resetTextSelection();
    notifyListeners();
  }

  int? _nearestCharIndex(int pageIndex, double lx, double ly) {
    final source = _layout.pages[pageIndex].pdfIndex;
    if (source == null) return null;
    final raw = _pdfPageTexts[source];
    if (raw == null || raw.charRects.isEmpty || raw.fullText.isEmpty) {
      return null;
    }
    final pageH = _pageMetrics[source].heightPt;
    final pdfY = pageH - ly;

    var bestIdx = -1;
    var bestDist = double.infinity;
    for (var i = 0; i < raw.charRects.length; i++) {
      final r = raw.charRects[i];
      if (r.isEmpty || r.top - r.bottom < .1) continue;
      final cx = (r.left + r.right) * 0.5;
      final cy = (r.top + r.bottom) * 0.5;
      final dx = lx - cx;
      final dy = (pdfY - cy) * 2.2;
      final d2 = dx * dx + dy * dy;
      if (d2 < bestDist) {
        bestDist = d2;
        bestIdx = i;
      }
    }
    if (bestIdx < 0 || bestDist > 1600) return null;
    return bestIdx;
  }

  void _updateTextSelectionRange(int pageIndex, int a, int b) {
    final source = _layout.pages[pageIndex].pdfIndex;
    if (source == null) return;
    final raw = _pdfPageTexts[source];
    if (raw == null) return;
    final start = math.min(a, b).clamp(0, raw.fullText.length - 1);
    final end = math.max(a, b).clamp(0, raw.fullText.length - 1);
    final pageH = _pageMetrics[source].heightPt;

    final lineRects = <RectPt>[];
    ui.Rect? current;
    void finishLine() {
      final line = current;
      if (line == null) return;
      final padding = line.height * .18;
      lineRects.add(
        RectPt.fromMinMax(
          line.left - .5,
          line.top - padding,
          line.right + .5,
          line.bottom + padding,
        ),
      );
      current = null;
    }

    for (var i = start; i <= end && i < raw.charRects.length; i++) {
      final code = raw.fullText.codeUnitAt(i);
      if (code == 10 || code == 13) finishLine();
      // PDFium can report spaces as slivers only .01 pt high. Keep them
      // in the text but infer the painted gap from neighboring glyphs.
      if (code <= 32 || code == 0xA0 || code == 0x3000) continue;
      final cr = raw.charRects[i];
      if (cr.isEmpty || cr.top - cr.bottom < .1) continue;
      final glyph = ui.Rect.fromLTRB(
        cr.left,
        pageH - cr.top,
        cr.right,
        pageH - cr.bottom,
      );
      final row = current;
      if (row != null) {
        final height = math.max(row.height, glyph.height);
        final sameLine =
            glyph.top < row.bottom + height * .1 &&
            glyph.bottom > row.top - height * .1 &&
            glyph.left - row.right < height * 2 &&
            row.left - glyph.right < height * 2;
        if (!sameLine) finishLine();
      }
      current = current?.expandToInclude(glyph) ?? glyph;
    }
    finishLine();

    // PDFium returns tight glyph boxes. Share the small gap between
    // consecutive lines so wrapped highlights have one continuous contour.
    for (var i = 1; i < lineRects.length; i++) {
      final prev = lineRects[i - 1];
      final line = lineRects[i];
      final gap = line.y - prev.maxY;
      if (gap.abs() > math.min(prev.h, line.h) * .5 ||
          prev.x >= line.maxX ||
          line.x >= prev.maxX) {
        continue;
      }
      final mid = (line.y + prev.maxY) / 2;
      lineRects[i - 1] = RectPt.fromMinMax(prev.x, prev.y, prev.maxX, mid);
      lineRects[i] = RectPt.fromMinMax(line.x, mid, line.maxX, line.maxY);
    }

    final text = raw.fullText.substring(start, end + 1).trim();
    _selectionDraft = TextSelectionDraft(
      pageIndex: pageIndex,
      rects: lineRects,
      text: text,
    );
    notifyListeners();
  }

  HighlightModel _newHighlight(
    TextSelectionDraft draft, {
    int colorArgb = HighlightModel.defaultColor,
    String? linkedNoteId,
  }) => HighlightModel(
    id: 'hl_${DateTime.now().microsecondsSinceEpoch}',
    pageIndex: draft.pageIndex,
    rects: draft.rects,
    selectedText: draft.text,
    colorArgb: colorArgb,
    linkedNoteId: linkedNoteId,
    createdAt: DateTime.now().millisecondsSinceEpoch,
  );

  Future<HighlightModel?> commitSelectionHighlight({
    int colorArgb = HighlightModel.defaultColor,
    String? linkedNoteId,
  }) async {
    final draft = _selectionDraft;
    if (draft == null || draft.rects.isEmpty) return null;
    final hl = _newHighlight(
      draft,
      colorArgb: colorArgb,
      linkedNoteId: linkedNoteId,
    );
    _resetTextSelection();
    _selectedHighlightId = hl.id;
    await _commitEdit(CanvasEdit(after: [hl]));
    return hl;
  }

  Future<void> recolorHighlight(int colorArgb) async {
    final hl = selectedHighlight;
    if (hl == null || hl.colorArgb == colorArgb) return;
    await _commitEdit(
      CanvasEdit(
        before: [hl],
        after: [hl.copyWith(colorArgb: colorArgb)],
      ),
    );
  }

  Future<void> deriveFromSelectionInMargin() async {
    final existing = selectedHighlight;
    final draft = existing == null
        ? _selectionDraft
        : TextSelectionDraft(
            pageIndex: existing.pageIndex,
            rects: existing.rects,
            text: existing.selectedText,
          );
    if (draft == null || draft.rects.isEmpty) return;
    final linked = existing?.linkedNoteId;
    if (linked != null && _canvas.notes.any((n) => n.id == linked)) {
      selectNote(linked, openEditor: true);
      return;
    }
    final target = draft.boundingRect;
    final pageW = _layout.pages[draft.pageIndex].pdfWorldRect.w;
    final text = draft.text.replaceAll(RegExp(r'\s+'), ' ');
    final quote = text.runes.length > 90
        ? '${String.fromCharCodes(text.runes.take(90))}…'
        : text;

    final noteId = 'nt_${DateTime.now().microsecondsSinceEpoch}';
    final note = NoteBlockModel(
      id: noteId,
      format: NoteFormat.typst,
      anchor: SpatialAnchor(
        pageIndex: draft.pageIndex,
        xPt: pageW + 24.0,
        yPt: math.max(12.0, target.y - 12.0),
        widthPt: 380.0,
        targetRect: target,
        showConnector: true,
      ),
      content:
          '= 推导笔记\n#text(fill: luma(95), size: 9pt, ${jsonEncode(quote)})\n\n\$  \$',
      createdAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final highlight = existing ?? _newHighlight(draft);
    await _insertNote(
      note,
      oldHighlight: existing,
      highlight: highlight.copyWith(linkedNoteId: noteId),
    );
  }

  Future<void> deleteHighlight(String id) async {
    final hl = _canvas.highlights.where((h) => h.id == id).firstOrNull;
    if (hl != null) await _commitEdit(CanvasEdit(before: [hl]));
  }

  // ---- Spatial Typst & Markdown Note Blocks ----

  Future<void> createNoteAtScreen(
    ui.Offset screenPos, {
    NoteFormat? format,
  }) async {
    final world = screenToWorld(screenPos);
    final mapped = _layout.worldToPageLocal(world.dx, world.dy);
    if (mapped == null) return;

    final fmt = format ?? _preferredNoteFormat;
    final defaultContent = fmt == NoteFormat.typst
        ? '= 公式推导\n\$ integral_0^oo e^(-x^2) dif x = sqrt(pi) / 2 \$'
        : '### 批注笔记\n- 关键观察：\$\nabla_\\theta \\mathcal{L}(\\theta) = 0\$';

    final note = NoteBlockModel(
      id: 'nt_${DateTime.now().microsecondsSinceEpoch}',
      format: fmt,
      anchor: SpatialAnchor(
        pageIndex: mapped.pageIndex,
        xPt: mapped.localX,
        yPt: mapped.localY,
        widthPt: 340.0,
        showConnector: false,
      ),
      content: _layout.pages[mapped.pageIndex].hasPdf ? defaultContent : '',
      style: const NoteStyle(),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    _tool = CanvasTool.panSelect;
    await _insertNote(note);
  }

  NoteBlockModel _fitNote(NoteBlockModel note) {
    final anchor = note.anchor;
    final bounds = _layout.localBounds(anchor.pageIndex);
    if (bounds == null) return note;
    final width = math.min(bounds.width, anchor.widthPt);
    final pos = _fitPosition(
      ui.Offset(anchor.xPt, anchor.yPt),
      ui.Size(width, noteHeightPt(note)),
      bounds,
    );
    if (width == anchor.widthPt &&
        pos.dx == anchor.xPt &&
        pos.dy == anchor.yPt) {
      return note;
    }
    return note.copyWith(
      anchor: anchor.copyWith(xPt: pos.dx, yPt: pos.dy, widthPt: width),
    );
  }

  Future<void> _insertNote(
    NoteBlockModel note, {
    HighlightModel? oldHighlight,
    HighlightModel? highlight,
  }) async {
    _resetTextSelection();
    _selectedNoteId = _editingNoteId = note.id;
    _selectedImageId = null;
    await _commitEdit(
      CanvasEdit(before: [?oldHighlight], after: [?highlight, _fitNote(note)]),
      typingNoteId: note.id,
    );
  }

  void selectNote(String? noteId, {bool openEditor = false}) {
    if (_editingNoteId != noteId) _history.endTyping();
    _selectedNoteId = noteId;
    if (noteId != null) {
      _resetTextSelection();
      _selectedImageId = null;
    }
    if (openEditor) {
      _editingNoteId = noteId;
    } else if (noteId == null) {
      _editingNoteId = null;
    }
    notifyListeners();
  }

  void closeNoteEditor() {
    _history.endTyping();
    unawaited(_flushNoteEdits());
    _editingNoteId = null;
    notifyListeners();
  }

  void updateEditingNoteContent(String noteId, String newContent) {
    final list = List<NoteBlockModel>.from(_canvas.notes);
    final idx = list.indexWhere((n) => n.id == noteId);
    if (idx < 0) return;
    if (_pendingTextId != null && _pendingTextId != noteId) {
      unawaited(_flushNoteEdits());
    }
    if (list[idx].content == newContent) return;
    final updated = list[idx].copyWith(
      content: newContent,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _history.recordTyping(list[idx], updated);
    list[idx] = updated;
    _canvas = _canvas.copyWith(notes: list);
    _pendingTextId = noteId;
    notifyListeners();
    _noteDebounce?.cancel();
    _noteDebounce = Timer(const Duration(milliseconds: 130), _flushNoteEdits);
  }

  Future<void> _flushNoteEdits() async {
    _noteDebounce?.cancel();
    final id = _pendingTextId;
    _pendingTextId = null;
    if (id == null) return;
    // The block may have moved, changed format or been deleted since typing.
    final latest = _canvas.notes.where((n) => n.id == id).firstOrNull;
    if (latest == null) return;
    await _repo.upsertNote(item.id, latest);
    if (!_disposed && _canvas.notes.contains(latest)) {
      await renderNote(latest, fitAfterEdit: true);
    }
  }

  Future<void> updateNoteFormat(String noteId, NoteFormat format) async {
    _preferredNoteFormat = format;
    final note = _canvas.notes.where((n) => n.id == noteId).firstOrNull;
    if (note == null || note.format == format) return;
    await _commitEdit(
      CanvasEdit(
        before: [note],
        after: [note.copyWith(format: format)],
      ),
    );
  }

  Future<void> updateNoteStyle(String noteId, NoteStyle style) async {
    final note = _canvas.notes.where((n) => n.id == noteId).firstOrNull;
    if (note == null || note.style == style) return;
    await _commitEdit(
      CanvasEdit(
        before: [note],
        after: [note.copyWith(style: style)],
      ),
    );
  }

  void moveNoteLocally(String noteId, ui.Offset worldDelta) {
    final list = List<NoteBlockModel>.from(_canvas.notes);
    final idx = list.indexWhere((n) => n.id == noteId);
    if (idx < 0) return;
    final old = list[idx];
    _noteBeforeDrag ??= old;
    list[idx] = _fitNote(
      old.copyWith(
        anchor: old.anchor.copyWith(
          xPt: old.anchor.xPt + worldDelta.dx,
          yPt: old.anchor.yPt + worldDelta.dy,
        ),
      ),
    );
    _canvas = _canvas.copyWith(notes: list);
    notifyListeners();
  }

  void resizeNoteWidthLocally(String noteId, double worldDx) {
    final list = List<NoteBlockModel>.from(_canvas.notes);
    final idx = list.indexWhere((n) => n.id == noteId);
    if (idx < 0) return;
    final old = list[idx];
    _noteBeforeDrag ??= old;
    final bounds = _layout.localBounds(old.anchor.pageIndex);
    final maxWidth = bounds == null
        ? 1200.0
        : (bounds.right - old.anchor.xPt).clamp(140.0, 1200.0);
    final nextW = (old.anchor.widthPt + worldDx).clamp(140.0, maxWidth);
    list[idx] = _fitNote(
      old.copyWith(anchor: old.anchor.copyWith(widthPt: nextW)),
    );
    _canvas = _canvas.copyWith(notes: list);
    notifyListeners();
  }

  Future<void> commitNoteAnchor(String noteId, {bool rerender = false}) async {
    final note = _canvas.notes.where((n) => n.id == noteId).firstOrNull;
    final old = _noteBeforeDrag;
    _noteBeforeDrag = null;
    if (note == null) return;
    if (old?.id == note.id &&
        (old!.anchor.xPt != note.anchor.xPt ||
            old.anchor.yPt != note.anchor.yPt ||
            old.anchor.widthPt != note.anchor.widthPt)) {
      _history.record(
        CanvasEdit(
          before: [note.copyWith(anchor: old.anchor)],
          after: [note],
        ),
      );
      notifyListeners();
    }
    await _repo.updateNoteAnchor(item.id, note.id, note.anchor);
    if (rerender) {
      await renderNote(note, fitAfterEdit: true);
    }
  }

  Future<void> deleteNote(String noteId) async {
    final note = _canvas.notes.where((n) => n.id == noteId).firstOrNull;
    if (note == null) return;
    final linked = _canvas.highlights.where((h) => h.linkedNoteId == noteId);
    await _commitEdit(
      CanvasEdit(
        before: [note, ...linked],
        after: [for (final h in linked) h.copyWith(clearLink: true)],
      ),
    );
  }

  Future<void> renderAllNotes() async {
    for (final n in List<NoteBlockModel>.from(_canvas.notes)) {
      if (_disposed) return;
      await renderNote(n);
    }
  }

  Future<void> renderNote(
    NoteBlockModel note, {
    bool fitAfterEdit = false,
  }) async {
    final seq = ++_nextRenderSeq;
    _noteRenderSeq[note.id] = seq;
    final dpi = (_zoom * _effectiveDpr * 1.2).clamp(2.6, 5.5);
    try {
      final res = await _repo.renderNoteBlock(
        format: note.format,
        source: note.content,
        preamble: _canvas.preamble,
        widthPt: note.anchor.widthPt,
        dpiScale: dpi,
        darkMode: false,
      );
      if (_disposed || _noteRenderSeq[note.id] != seq) {
        res.image?.dispose();
        return;
      }
      final prev = _noteRenders[note.id];
      _noteRenders[note.id] = res;
      if (res.ok && res.image != null) {
        final prevValid = _lastValidNoteImages[note.id];
        _lastValidNoteImages[note.id] = res.image!;
        if (prevValid != null && prevValid != res.image) {
          prevValid.dispose();
        }
      } else if (prev?.image != null &&
          prev!.image != _lastValidNoteImages[note.id]) {
        prev.image?.dispose();
      }
      // The actual height is only known after typesetting. Reposition local
      // edits, but never rewrite stored anchors when loading or zooming.
      if (fitAfterEdit && !_layout.isInfinite) {
        final idx = _canvas.notes.indexWhere((n) => n.id == note.id);
        if (idx >= 0) {
          final current = _canvas.notes[idx];
          final fitted = _fitNote(current);
          if (!identical(fitted, current)) {
            _canvas = _canvas.copyWith(
              notes: [..._canvas.notes]..[idx] = fitted,
            );
            await _repo.updateNoteAnchor(item.id, note.id, fitted.anchor);
            if (_disposed) return;
          }
        }
      }
      notifyListeners();
    } catch (_) {
      // Preserve last valid rendered image
    }
  }

  // ---- Spatial Visual Assets (Decoded into GPU ui.Image Cache) ----

  Future<void> _ensureImageDecoded(ImageBlockModel img) async {
    final key = '${img.imgSha256}.${img.ext}';
    if (_decodedImages.containsKey(key) || _decodingImages.contains(key)) {
      return;
    }
    _decodingImages.add(key);
    try {
      final path = _imagePaths.putIfAbsent(
        key,
        () => _repo.resolveImagePath(img.imgSha256, img.ext) ?? '',
      );
      if (path.isEmpty || !File(path).existsSync()) return;
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      _decodedImages[key] = frame.image;
      notifyListeners();
    } catch (_) {
      // Ignore corrupt/missing images cleanly
    } finally {
      _decodingImages.remove(key);
    }
  }

  // Toolbar inserts have no pointer position. If the preferred spot is in a
  // page gap, use the nearest visible part of a sheet instead.
  ui.Offset? _imageTarget(Size viewport) {
    final preferred = screenToWorld(
      ui.Offset(viewport.width * 0.65, viewport.height * 0.42),
    );
    if (_layout.isInfinite) return preferred;
    final visible = ui.Rect.fromPoints(
      screenToWorld(ui.Offset.zero),
      screenToWorld(viewport.bottomRight(ui.Offset.zero)),
    );
    ui.Offset? target;
    var best = double.infinity;
    for (final page in _layout.pages) {
      final rect = visible.intersect(page.sheetWorldRect.toUiRect());
      if (rect.isEmpty) continue;
      if (rect.contains(preferred)) return preferred;
      final distance = (rect.center - preferred).distanceSquared;
      if (distance < best) {
        best = distance;
        target = rect.center;
      }
    }
    if (target == null) _flash('请先将纸张移回屏幕内再插入图片');
    return target;
  }

  ImageBlockModel _fitImage(ImageBlockModel image) {
    final bounds = _layout.localBounds(image.pageIndex);
    if (bounds == null) return image;
    final scale = math.min(
      1.0,
      math.min(bounds.width / image.widthPt, bounds.height / image.heightPt),
    );
    final size = ui.Size(image.widthPt * scale, image.heightPt * scale);
    final pos = _fitPosition(ui.Offset(image.xPt, image.yPt), size, bounds);
    return image.copyWith(
      xPt: pos.dx,
      yPt: pos.dy,
      widthPt: size.width,
      heightPt: size.height,
    );
  }

  Future<void> pasteClipboardImage(Size viewportSize) async {
    final target = _imageTarget(viewportSize);
    if (target == null) return;
    final clip = await _clipboard.readClipboardImage();
    if (clip == null) {
      _flash('剪贴板中未检测到图片（Linux 需安装 wl-paste 或 xclip）');
      return;
    }
    final stored = await _repo.putImageBytes(clip.bytes, ext: clip.ext);
    await _insertStoredImage(stored.sha256, stored.ext, stored.path, target);
    _flash('已从剪贴板粘贴图片');
  }

  Future<void> addImageFile(String filePath, Size viewportSize) async {
    final target = _imageTarget(viewportSize);
    if (target == null) return;
    final stored = await _repo.putImageFile(filePath);
    await _insertStoredImage(stored.sha256, stored.ext, stored.path, target);
    _flash('已插入图片素材');
  }

  Future<void> _insertStoredImage(
    String sha256,
    String ext,
    String diskPath,
    ui.Offset target,
  ) async {
    final mapped = _layout.worldToPageLocal(target.dx, target.dy);
    if (mapped == null) return;

    var aspect = 1.5;
    try {
      final rawBytes = await File(diskPath).readAsBytes();
      final codec = await ui.instantiateImageCodec(rawBytes);
      final frame = await codec.getNextFrame();
      aspect = frame.image.width / math.max(1, frame.image.height);
      _decodedImages['$sha256.$ext'] = frame.image;
      codec.dispose();
    } catch (_) {}

    final widthPt = math.min(320.0, 560.0 * aspect);
    final heightPt = widthPt / aspect;

    final img = ImageBlockModel(
      id: 'img_${DateTime.now().microsecondsSinceEpoch}',
      imgSha256: sha256,
      ext: ext,
      pageIndex: mapped.pageIndex,
      xPt: mapped.localX,
      yPt: mapped.localY,
      widthPt: widthPt,
      heightPt: heightPt,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );

    if (_disposed) return;
    _imagePaths['${img.imgSha256}.${img.ext}'] = diskPath;
    _resetTextSelection();
    _selectedImageId = img.id;
    _selectedNoteId = null;
    _editingNoteId = null;
    await _commitEdit(CanvasEdit(after: [_fitImage(img)]));
  }

  void selectImage(String? imageId) {
    _selectedImageId = imageId;
    if (imageId != null) {
      _resetTextSelection();
      _selectedNoteId = null;
      _editingNoteId = null;
    }
    notifyListeners();
  }

  void moveImageLocally(String imageId, ui.Offset worldDelta) {
    final list = List<ImageBlockModel>.from(_canvas.images);
    final idx = list.indexWhere((i) => i.id == imageId);
    if (idx < 0) return;
    final old = list[idx];
    _imageBeforeDrag ??= old;
    list[idx] = _fitImage(
      old.copyWith(xPt: old.xPt + worldDelta.dx, yPt: old.yPt + worldDelta.dy),
    );
    _canvas = _canvas.copyWith(images: list);
    notifyListeners();
  }

  void resizeImageLocally(String imageId, ui.Offset worldDelta) {
    final list = List<ImageBlockModel>.from(_canvas.images);
    final idx = list.indexWhere((i) => i.id == imageId);
    if (idx < 0) return;
    final old = list[idx];
    _imageBeforeDrag ??= old;
    final ratio = old.widthPt / math.max(1.0, old.heightPt);
    final bounds = _layout.localBounds(old.pageIndex);
    final maxW = bounds == null
        ? 2400.0
        : math
              .min(bounds.right - old.xPt, (bounds.bottom - old.yPt) * ratio)
              .clamp(1.0, 2400.0);
    final newW = (old.widthPt + worldDelta.dx)
        .clamp(math.min(60.0, maxW), maxW)
        .toDouble();
    list[idx] = _fitImage(old.copyWith(widthPt: newW, heightPt: newW / ratio));
    _canvas = _canvas.copyWith(images: list);
    notifyListeners();
  }

  Future<void> commitImage(String imageId) async {
    final img = _canvas.images.where((i) => i.id == imageId).firstOrNull;
    final old = _imageBeforeDrag;
    _imageBeforeDrag = null;
    if (img == null) return;
    if (old?.id == img.id &&
        (old!.xPt != img.xPt ||
            old.yPt != img.yPt ||
            old.widthPt != img.widthPt ||
            old.heightPt != img.heightPt)) {
      _history.record(CanvasEdit(before: [old], after: [img]));
      notifyListeners();
    }
    await _repo.upsertImage(item.id, img);
  }

  Future<void> deleteImage(String imageId) async {
    final img = _canvas.images.where((i) => i.id == imageId).firstOrNull;
    if (img != null) await _commitEdit(CanvasEdit(before: [img]));
  }

  void _flash(String msg) {
    _toastMessage = msg;
    notifyListeners();
  }

  void clearToast() {
    _toastMessage = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _inkRepaint.dispose();
    unawaited(_flushNoteEdits());
    _lodDebounce?.cancel();
    for (final img in _pdfBaseImages.values) {
      img.dispose();
    }
    _pdfBaseImages.clear();
    _clearHighResTile();
    for (final img in _decodedImages.values) {
      img.dispose();
    }
    _decodedImages.clear();
    final disposedImages = <ui.Image>{};
    for (final r in _noteRenders.values) {
      if (r.image != null && disposedImages.add(r.image!)) {
        r.image!.dispose();
      }
    }
    for (final img in _lastValidNoteImages.values) {
      if (disposedImages.add(img)) {
        img.dispose();
      }
    }
    _pdfDoc?.dispose();
    super.dispose();
  }
}
