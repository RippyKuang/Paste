import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' show PdfPageRenderCancellationToken;
import 'package:url_launcher/url_launcher.dart';

import '../../../../data/services/android_platform_service.dart';
import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/pdf_text.dart';
import '../../../core/responsive.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import '../view_models/pdf_links.dart';
import '../widgets/canvas_painters.dart';
import '../widgets/canvas_search_bar.dart';
import '../widgets/canvas_settings_dialog.dart';
import '../widgets/canvas_toolbar.dart';
import '../widgets/pdf_link_preview.dart';
import '../widgets/mobile_margin_notes_sheet.dart';
import '../widgets/inline_note_editor.dart';
import '../widgets/pdf_selection_toolbar.dart';
import '../widgets/reader_scrollbar.dart';
import '../widgets/reader_sidebar.dart';

enum _ActiveDragKind {
  none,
  panCanvas,
  pinchZoom,
  moveImage,
  resizeImage,
  moveNote,
  resizeSheetEdge,
  selectText,
  tapText,
  placeNote,
  drawInk,
  eraseInk,
  drawLasso,
  moveLassoStrokes,
}

/// Each notch adds its own smooth step. A new notch never restarts the
/// previous one, so their velocities add up during continuous scrolling.
class _WheelAxis {
  _WheelAxis([this._durationUs = 180000]);
  final int _durationUs;
  final _steps = <({int start, double distance})>[];
  double _direct = 0;

  bool get isIdle => _steps.isEmpty && _direct == 0;

  void clear() {
    _steps.clear();
    _direct = 0;
  }

  void add(double distance, int now, {required bool animate}) {
    if (distance == 0) return;
    // Reversing one axis must not interrupt the other.
    if (_steps.isNotEmpty && _steps.last.distance * distance < 0) {
      _steps.clear();
    }
    if (!animate) {
      _direct += distance;
      return;
    }
    if (_steps.isNotEmpty && _steps.last.start == now) {
      distance += _steps.removeLast().distance;
    }
    _steps.add((start: now, distance: distance));
  }

  double _progress(int age) {
    if (age >= _durationUs) return 1;
    final t = age / _durationUs;
    return t * t * (3 - 2 * t);
  }

  double advance(int previous, int now) {
    var delta = _direct;
    _direct = 0;
    for (final step in _steps) {
      delta +=
          step.distance *
          (_progress(now - step.start) - _progress(previous - step.start));
    }
    _steps.removeWhere((step) => now - step.start >= _durationUs);
    return delta;
  }
}

/// Unified Spatial Canvas reader tab supporting Desktop, Android Tablet (Jetpack Ink
/// front-buffered stylus + palm rejection), and Android Phone (Focus Mode + margin cards).
class SpatialCanvasScreen extends StatefulWidget {
  const SpatialCanvasScreen({
    super.key,
    required this.viewModel,
    required this.onBackToLibrary,
    this.isActiveTab = true,
    this.openWebLink = _openWebLink,
  });

  final CanvasViewModel viewModel;
  final VoidCallback onBackToLibrary;
  final bool isActiveTab;
  final Future<bool> Function(Uri) openWebLink;

  static Future<bool> _openWebLink(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  @override
  State<SpatialCanvasScreen> createState() => _SpatialCanvasScreenState();
}

class _SpatialCanvasScreenState extends State<SpatialCanvasScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _wheelTicker;
  final _wheelX = _WheelAxis();
  final _wheelY = _WheelAxis();
  final _zoomSteps = _WheelAxis(110000);
  Offset _zoomFocus = Offset.zero;
  int? _trackpad;
  double _trackpadScale = 1;
  Offset _trackpadFocus = Offset.zero;
  late int _wheelFrameUs;
  int _previousWheelUs = 0;
  Offset _wheelPan = Offset.zero;
  double _wheelZoom = 1;
  final FocusNode _focusNode = FocusNode();
  final FocusNode _editorFocus = FocusNode();
  final _searchFocus = FocusNode();
  final _searchController = TextEditingController();
  bool _searchOpen = false;
  double _sidebarWidth = 270;
  double _sidebarInset = 0;
  bool _sidebarOverlay = false;
  final GlobalKey _viewportKey = GlobalKey();
  bool _spacePressed = false;
  bool _initialized = false;
  Size _viewportSize = const Size(1280, 800);
  int _modalOpenCount = 0;

  // Deterministic pointer & multi-touch state machine
  _ActiveDragKind _dragKind = _ActiveDragKind.none;
  String? _dragEntityId;
  SheetEdge? _dragSheetEdge;
  Offset? _lastPointerPos;
  int? _dragPointer;
  int? _stylusPointer;
  bool _overlaySyncScheduled = false;

  // Multi-touch pinch-to-zoom / two-finger pan / two-or-three finger tap undo/redo
  final Map<int, Offset> _activeTouchPointers = {};
  Offset? _lastPinchMid;
  double? _lastPinchDist;
  int _multiTouchStartMs = 0;
  int _maxSimultaneousTouches = 0;
  double _multiTouchMovedDist = 0.0;

  ({Duration time, Offset pos, PointerDeviceKind kind})? _lastTextTap;

  PdfLinkHit? _pressedLink;
  PdfLinkHit? _previewHit;
  String? _preview;
  ui.Image? _previewImage;
  PdfPageRenderCancellationToken? _previewRender;
  Timer? _previewTimer;
  Timer? _dismissTimer;
  int _linkRequest = 0;

  // Dynamic hover cursor feedback
  MouseCursor _hoverCursor = SystemMouseCursors.basic;

  CanvasViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    _wheelTicker = createTicker(_advanceWheel);
    WidgetsBinding.instance.addObserver(this);
    vm.setReaderActive(widget.isActiveTab);
    vm.addListener(_onVmChanged);
    if (Platform.isAndroid) {
      AndroidPlatformService.instance.setNativeStrokeListener(
        vm.item.id,
        _handleNativeStylusStroke,
      );
    }
  }

  @override
  void didUpdateWidget(covariant SpatialCanvasScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActiveTab != widget.isActiveTab) {
      vm.setReaderActive(widget.isActiveTab);
      _stopWheel();
      _clearPreview(rebuild: false);
      if (widget.isActiveTab) _focusNode.requestFocus();
      _scheduleSyncStylusOverlay();
    }
  }

  Future<void> _handleNativeStylusStroke(NativeStylusStrokeEvent stroke) async {
    if (!mounted) return;
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = box != null ? box.localToGlobal(Offset.zero) : Offset.zero;
    await vm.commitNativeStylusStroke(stroke, origin);
  }

  void _scheduleSyncStylusOverlay() {
    if (!Platform.isAndroid || !widget.isActiveTab || _overlaySyncScheduled) {
      return;
    }
    _overlaySyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _overlaySyncScheduled = false;
      if (mounted && widget.isActiveTab) _syncAndroidStylusOverlay();
    });
  }

  void _syncAndroidStylusOverlay() {
    if (!Platform.isAndroid) return;
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final origin = box.localToGlobal(Offset.zero) * dpr;
    unawaited(
      AndroidPlatformService.instance.configureStylusOverlay(
        itemId: vm.item.id,
        enabled:
            widget.isActiveTab &&
            vm.canUseNativeInk(box.size) &&
            !vm.isLoading &&
            !_sidebarOverlay &&
            vm.editingNote == null &&
            _modalOpenCount == 0,
        canvasBoundsPx: origin & (box.size * dpr),
        tool: vm.strokeTool.wireValue,
        colorArgb: vm.penColorArgb,
        strokeWidthPx: vm.penWidthPt * vm.zoom * dpr,
        widthPt: vm.penWidthPt,
        opacity: vm.tool == CanvasTool.highlighter ? 0.34 : 1.0,
      ),
    );
  }

  void _setMenuOpen(bool open) {
    if (!mounted) return;
    if (open) {
      _stopWheel();
      _clearPreview(rebuild: false);
    }
    setState(() => _modalOpenCount += open ? 1 : -1);
    if (Platform.isAndroid && widget.isActiveTab) _syncAndroidStylusOverlay();
  }

  Future<void> _withOverlayPaused(Future<void> Function() action) async {
    _setMenuOpen(true);
    try {
      await action();
    } finally {
      _setMenuOpen(false);
    }
  }

  void _onVmChanged() {
    if (_previewHit != null &&
        (_previewAnchor != vm.linkBounds(_previewHit!) ||
            _previewTool != vm.tool ||
            vm.sidebarOpen && _sidebarOverlay)) {
      _clearPreview(rebuild: false);
    }
    final msg = vm.toastMessage;
    if (msg != null && mounted) {
      vm.clearToast();
      final compact =
          MediaQuery.sizeOf(context).width < PasteBreakpoints.compactMax;
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg, style: const TextStyle(fontSize: 13.5)),
            behavior: SnackBarBehavior.floating,
            // Keep the phone's page actions tappable during undo/redo feedback.
            margin: compact ? const EdgeInsets.fromLTRB(15, 5, 15, 58) : null,
            duration: const Duration(seconds: 2),
          ),
        );
    }
    if (Platform.isAndroid && mounted) {
      _scheduleSyncStylusOverlay();
    }
  }

  @override
  void didHaveMemoryPressure() => vm.releaseOffscreenPages();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clearPreview(rebuild: false);
    _wheelTicker.dispose();
    vm.removeListener(_onVmChanged);
    if (Platform.isAndroid) {
      AndroidPlatformService.instance.setNativeStrokeListener(vm.item.id, null);
    }
    if (Platform.isAndroid && widget.isActiveTab) {
      unawaited(
        AndroidPlatformService.instance.configureStylusOverlay(enabled: false),
      );
    }
    _searchController.dispose();
    _searchFocus.dispose();
    _editorFocus.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _openSearch() {
    if (vm.isLoading) return;
    final selected = vm.selectionDraft?.text;
    vm.clearTextSelection();
    if (vm.editingNote != null) vm.closeNoteEditor();
    if (selected != null) {
      _searchController.text = normalizePdfText(selected);
      vm.searchText(_searchController.text);
    }
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
    setState(() {
      _spacePressed = false;
      _searchOpen = true;
    });
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    setState(() => _searchOpen = false);
    _searchController.clear();
    vm.searchText('');
    _focusNode.requestFocus();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!widget.isActiveTab) return KeyEventResult.ignored;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final key = event.logicalKey;
    if (event is KeyDownEvent && ctrl && key == LogicalKeyboardKey.keyF) {
      _openSearch();
      return KeyEventResult.handled;
    }
    // Let the outline's text field handle typing, deletion and shortcuts.
    if (vm.sidebarOpen &&
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<ReaderOutline>() !=
            null &&
        key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (_editorFocus.hasFocus) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        vm.closeNoteEditor();
        _focusNode.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_searchOpen && event is KeyDownEvent) {
      if (key == LogicalKeyboardKey.escape) {
        _closeSearch();
        return KeyEventResult.handled;
      }
      final enter =
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter;
      if (key == LogicalKeyboardKey.f3 ||
          (enter &&
              _searchFocus.hasFocus &&
              _searchController.value.composing.isCollapsed)) {
        vm.moveSearch(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
        return KeyEventResult.handled;
      }
    }
    if (_searchFocus.hasFocus) return KeyEventResult.ignored;
    if (vm.sidebarOpen &&
        event is KeyDownEvent &&
        key == LogicalKeyboardKey.escape) {
      vm.setSidebarOpen(false);
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.space) {
      setState(() => _spacePressed = event is! KeyUpEvent);
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        vm.redo();
      } else {
        vm.undo();
      }
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
      vm.redo();
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyC) {
      final text =
          vm.selectionDraft?.text ?? vm.selectedHighlight?.selectedText;
      if (text != null) {
        Clipboard.setData(ClipboardData(text: text));
        return KeyEventResult.handled;
      }
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyV) {
      vm.pasteClipboardImage(_viewportSize);
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.digit0) {
      vm.fitCanvas(_viewportSize);
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.digit1) {
      vm.fitPdfBody(_viewportSize);
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.digit2) {
      vm.fitReadingView(_viewportSize);
      return KeyEventResult.handled;
    }

    if (!ctrl && !HardwareKeyboard.instance.isAltPressed) {
      final tool = CanvasTool.fromKey(event.logicalKey);
      if (tool != null) {
        vm.setTool(tool);
        return KeyEventResult.handled;
      }
      switch (event.logicalKey) {
        case LogicalKeyboardKey.delete:
        case LogicalKeyboardKey.backspace:
          if (vm.selectedHighlightId case final id?) {
            vm.deleteHighlight(id);
            return KeyEventResult.handled;
          }
          if (vm.hasLassoSelection) {
            vm.deleteSelectedStrokes();
            return KeyEventResult.handled;
          }
          if (vm.selectedImageId != null) {
            vm.deleteImage(vm.selectedImageId!);
            return KeyEventResult.handled;
          }
          if (vm.selectedNoteId != null) {
            vm.deleteNote(vm.selectedNoteId!);
            return KeyEventResult.handled;
          }
          break;
        case LogicalKeyboardKey.escape:
          if (_previewHit != null) {
            _clearPreview();
            return KeyEventResult.handled;
          }
          if (vm.reference != null) {
            _backFromLink();
            return KeyEventResult.handled;
          }
          if (vm.editingNote != null) {
            vm.closeNoteEditor();
            return KeyEventResult.handled;
          }
          if (vm.selectedHighlightId != null || vm.selectionDraft != null) {
            vm.clearTextSelection();
            return KeyEventResult.handled;
          }
          vm.clearLassoSelection();
          vm.clearTextSelection();
          vm.selectNote(null);
          vm.selectImage(null);
          vm.setTool(CanvasTool.panSelect);
          return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        MediaQuery.sizeOf(context).width < PasteBreakpoints.compactMax;
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: ColoredBox(
        color: PasteColors.toolbarBg,
        child: SafeArea(
          child: ListenableBuilder(
            listenable: vm,
            builder: (context, _) => LayoutBuilder(
              builder: (context, bounds) {
                _scheduleSyncStylusOverlay();
                // A landscape keyboard can leave room for only one row above the page.
                final tightSearch = _searchOpen && bounds.maxHeight < 220;
                final separatePages =
                    compact && !tightSearch && bounds.maxHeight >= 220;
                const navigationHeight = 48.0;
                final readerHeight =
                    bounds.maxHeight -
                    (tightSearch ? 0 : CanvasToolbar.height) -
                    (_searchOpen ? CanvasSearchBar.height : 0) -
                    (separatePages ? navigationHeight : 0);
                // Resolve the viewport once, before any child reads the camera.
                final reader = _buildReader(
                  context,
                  bounds.maxWidth,
                  readerHeight,
                );
                final page = vm.currentVisiblePage(_viewportSize);
                final navigation = PageNavigation(
                  vm: vm,
                  page: page,
                  viewportSize: _viewportSize,
                  onNotes: () => _openMobileMarginSheet(page),
                  onSearch: _openSearch,
                  onMenuVisibility: _setMenuOpen,
                  onDelete: _confirmDeletePage,
                );
                return Column(
                  children: [
                    if (!tightSearch)
                      CanvasToolbar(
                        vm: vm,
                        viewportSize: _viewportSize,
                        navigation: compact ? null : navigation,
                        onBack: widget.onBackToLibrary,
                        onSidebar: () {
                          _stopWheel();
                          vm.setSidebarOpen(!vm.sidebarOpen);
                        },
                        onMenuVisibility: _setMenuOpen,
                        onInsertImage: _pickAndInsertImage,
                        onCamera: Platform.isAndroid
                            ? _captureCameraPhoto
                            : null,
                        onSettings: _showSettings,
                        onExportPdf: _exportPdf,
                        onPreamble: () =>
                            _withOverlayPaused(_showPreambleDialog),
                      ),
                    if (_searchOpen)
                      CanvasSearchBar(
                        vm: vm,
                        controller: _searchController,
                        focusNode: _searchFocus,
                        onClose: _closeSearch,
                      ),
                    Expanded(child: reader),
                    if (separatePages)
                      DecoratedBox(
                        decoration: const BoxDecoration(
                          border: Border(
                            top: BorderSide(color: PasteColors.border),
                          ),
                        ),
                        child: SizedBox(
                          height: navigationHeight,
                          width: double.infinity,
                          child: Center(child: navigation),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReader(
    BuildContext context,
    double availableWidth,
    double height,
  ) {
    final compact = availableWidth < PasteBreakpoints.compactMax;
    final maxWidth = math.min(520.0, availableWidth * .5);
    final width = compact
        ? math.min(320.0, availableWidth * .88)
        : _sidebarWidth.clamp(216.0, maxWidth);
    final inset = vm.sidebarOpen && !compact ? width : 0.0;
    final changed = _sidebarInset != inset;
    _sidebarInset = inset;
    _sidebarOverlay = compact && vm.sidebarOpen;
    _updateViewport(context, Size(availableWidth - inset, height), changed);
    return Stack(
      children: [
        Positioned.fill(left: inset, child: _buildViewport()),
        if (_sidebarOverlay)
          Positioned.fill(
            child: GestureDetector(
              onTap: () => vm.setSidebarOpen(false),
              child: const ColoredBox(color: Color(0x330F172A)),
            ),
          ),
        if (vm.sidebarOpen)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: width,
            child: ReaderSidebar(
              vm: vm,
              viewportSize: () => _viewportSize,
              active: widget.isActiveTab,
              onMenuVisibility: _setMenuOpen,
              onResize: compact
                  ? null
                  : (delta) {
                      _stopWheel();
                      // Several pointer samples can arrive before the next layout.
                      setState(() {
                        final current = _sidebarWidth.clamp(216.0, maxWidth);
                        _sidebarWidth = (current + delta).clamp(
                          216.0,
                          maxWidth,
                        );
                      });
                    },
              onNavigate: (page, top) {
                _stopWheel();
                vm.jumpToPage(page, _viewportSize, pdfTop: top);
                if (compact) vm.setSidebarOpen(false);
              },
              onExport: (ids) => _exportPdf(selectedIds: ids),
              pickPdfs: () async {
                final files = await FilePicker.pickFiles(
                  type: FileType.custom,
                  allowedExtensions: ['pdf'],
                );
                return files.map((f) => f.path).whereType<String>().toList();
              },
              onDelete: _deleteSelectedPages,
            ),
          ),
      ],
    );
  }

  void _updateViewport(BuildContext context, Size size, bool sidebarChanged) {
    if (size.isEmpty || (_initialized && _viewportSize == size)) return;
    _clearPreview(rebuild: false);
    final previous = _viewportSize;
    _viewportSize = size;
    if (!_initialized) {
      _initialized = true;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) vm.initialize(_viewportSize, dpr);
      });
      return;
    }
    vm.resizeReader(previous, size, sidebarChanged: sidebarChanged);
    if (_searchFocus.hasFocus && vm.search?.current != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && size == _viewportSize && _searchFocus.hasFocus) {
          vm.moveSearch(0, viewportSize: size);
        }
      });
    }
  }

  // Only this box is drawable. Both Flutter and Jetpack Ink use its physical
  // bounds, so the fixed toolbar and navigation never receive ink.
  Widget _buildViewport() {
    final canvas = _buildUnifiedCanvasViewport();
    final showScrollbar =
        widget.isActiveTab && !vm.isLoading && vm.layout.pages.isNotEmpty;
    return ColoredBox(
      key: _viewportKey,
      color: PasteColors.desk,
      child: IgnorePointer(
        ignoring: _modalOpenCount > 0,
        child: showScrollbar
            ? ReaderScrollbar(
                vm: vm,
                viewportSize: _viewportSize,
                stopWheel: _stopWheel,
                onPointerSignal: _handlePointerSignal,
                child: canvas,
              )
            : canvas,
      ),
    );
  }

  Widget _buildUnifiedCanvasViewport() {
    if (vm.isLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            if (vm.isFetchingRemote) ...[
              const SizedBox(height: 12),
              Text(
                vm.item.isStandaloneNote ? '正在加载远端笔记…' : '正在按需拉取远端 PDF 与批注…',
                style: const TextStyle(
                  fontSize: 13,
                  color: PasteColors.inkMuted,
                ),
              ),
            ],
          ],
        ),
      );
    }

    final selectedNote = vm.selectedNote;
    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(
            child: MouseRegion(
              cursor: _computeEffectiveCursor(),
              onHover: _handlePointerHover,
              onExit: (_) {
                _dismissPreviewSoon();
                vm.updateEraserCursor(null);
                vm.setHoveredNoteId(null);
              },
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _handlePointerSignal,
                onPointerPanZoomStart: _startTrackpad,
                onPointerPanZoomUpdate: _updateTrackpad,
                onPointerPanZoomEnd: (e) {
                  if (_trackpad == e.pointer) _trackpad = null;
                },
                onPointerDown: _handlePointerDown,
                onPointerMove: _handlePointerMove,
                onPointerUp: _handlePointerUp,
                onPointerCancel: _handlePointerUp,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: SpatialPaperAndInkPainter(vm: vm),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: ActiveInkOverlayPainter(vm: vm),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (widget.isActiveTab && selectedNote != null)
            Positioned.fill(
              child: Listener(
                onPointerDown: (_) => _stopWheel(),
                // A tall field gets first chance to scroll its own text.
                onPointerSignal: (event) => GestureBinding
                    .instance
                    .pointerSignalResolver
                    .register(event, _handlePointerSignal),
                child: InlineNoteEditor(
                  key: ValueKey((selectedNote.id, vm.editingNoteId)),
                  vm: vm,
                  note: selectedNote,
                  focusNode: _editorFocus,
                  viewportSize: _viewportSize,
                  onDone: () {
                    vm.closeNoteEditor();
                    _focusNode.requestFocus();
                  },
                ),
              ),
            ),
          if (widget.isActiveTab &&
              _dragKind != _ActiveDragKind.selectText &&
              (vm.selectionDraft != null || vm.selectedHighlightId != null))
            PdfSelectionToolbar(
              key: ObjectKey(vm.selectionDraft),
              vm: vm,
              viewportSize: _viewportSize,
            ),
          if (widget.isActiveTab && _previewHit != null && _preview != null)
            if (vm.linkBounds(_previewHit!) case final rect?) ...[
              Positioned.fromRect(
                rect: rect,
                child: const IgnorePointer(
                  child: ColoredBox(color: Color(0x40609FFF)),
                ),
              ),
              PdfLinkPreview(
                bounds: rect,
                viewport: _viewportSize,
                text: _preview!,
                image: _previewImage,
                external: _previewHit!.mark.url != null,
                onTap: () {
                  if (_previewHit case final hit?) unawaited(_followLink(hit));
                },
                onEnter: () => _dismissTimer?.cancel(),
                onExit: _dismissPreviewSoon,
              ),
            ],
          if (widget.isActiveTab && vm.linkOriginPage != null)
            Positioned(
              left: 12,
              bottom: 12,
              child: Material(
                color: PasteColors.surface,
                elevation: 3,
                borderRadius: BorderRadius.circular(22),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                      label: Text('返回第 ${vm.linkOriginPage! + 1} 页'),
                      onPressed: _backFromLink,
                    ),
                    IconButton(
                      tooltip: '关闭跳转定位',
                      icon: const Icon(Icons.close_rounded, size: 17),
                      onPressed: () => vm.closeLink(_viewportSize),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _backFromLink() {
    _stopWheel();
    _clearPreview();
    vm.closeLink(_viewportSize, goBack: true);
    _focusNode.requestFocus();
  }

  Rect? _previewAnchor;
  CanvasTool? _previewTool;

  void _clearPreview({bool rebuild = true}) {
    _linkRequest++;
    _previewTimer?.cancel();
    _dismissTimer?.cancel();
    _previewHit = null;
    final visible = _preview != null;
    _preview = null;
    _previewRender?.cancel();
    _previewRender = null;
    _previewImage?.dispose();
    _previewImage = null;
    if (visible && mounted && rebuild) setState(() {});
  }

  void _dismissPreviewSoon() {
    if (_previewHit == null || _dismissTimer?.isActive == true) return;
    // Allow the mouse to cross the small gap between the number and popup.
    _dismissTimer = Timer(const Duration(milliseconds: 120), _clearPreview);
  }

  void _previewLink(PdfLinkHit hit, {bool touch = false}) {
    _dismissTimer?.cancel();
    if (_previewHit == hit) return;
    _clearPreview();
    _previewHit = hit;
    final request = _linkRequest;
    _previewAnchor = vm.linkBounds(hit);
    _previewTool = vm.tool;
    _previewTimer = Timer(Duration(milliseconds: touch ? 450 : 160), () async {
      if (touch) _pressedLink = null;
      if (hit.mark.url case final url?) {
        setState(() => _preview = url.toString());
        return;
      }
      final entry = await vm.resolveLink(
        hit,
        cancelled: () => request != _linkRequest,
      );
      if (!mounted || request != _linkRequest || entry == null) return;
      setState(() => _preview = vm.linkLabel(hit, entry));
      final visual = entry.visual;
      final page = vm.sourcePages.elementAtOrNull(entry.source);
      if (visual == null || page == null) return;
      final token = _previewRender = page.createCancellationToken();
      try {
        final image = await visual.render(page, token);
        if (!mounted || request != _linkRequest || token.isCanceled) {
          image?.dispose();
          return;
        }
        setState(() => _previewImage = image);
      } catch (error) {
        // Keep the clickable page label if a malformed PDF cannot render.
        debugPrint('PDF preview failed: $error');
      } finally {
        if (identical(_previewRender, token)) _previewRender = null;
      }
    });
  }

  Future<void> _followLink(PdfLinkHit hit) async {
    _stopWheel();
    _clearPreview();
    if (hit.mark.url case final url?) {
      if (!isPdfWebLink(url)) return;
      try {
        if (await widget.openWebLink(url)) return;
      } catch (_) {
        // No external browser registered for this device.
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('无法打开外部链接'),
          action: SnackBarAction(
            label: '复制网址',
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: url.toString())),
          ),
        ),
      );
      return;
    }
    final request = _linkRequest;
    final anchor = vm.linkBounds(hit);
    final tool = vm.tool;
    final entry = await vm.resolveLink(
      hit,
      cancelled: () => request != _linkRequest,
    );
    if (!mounted ||
        request != _linkRequest ||
        !widget.isActiveTab ||
        vm.linkBounds(hit) != anchor ||
        vm.tool != tool ||
        entry == null) {
      return;
    }
    vm.followLink(hit, entry, _viewportSize);
  }

  MouseCursor _computeEffectiveCursor() {
    if (_dragKind == _ActiveDragKind.panCanvas) {
      return SystemMouseCursors.grabbing;
    }
    if (_dragKind == _ActiveDragKind.moveImage ||
        _dragKind == _ActiveDragKind.moveNote ||
        _dragKind == _ActiveDragKind.moveLassoStrokes) {
      return SystemMouseCursors.move;
    }
    if (_dragKind == _ActiveDragKind.resizeImage) {
      return SystemMouseCursors.resizeUpLeftDownRight;
    }
    if (_dragKind == _ActiveDragKind.resizeSheetEdge) {
      return _dragSheetEdge == SheetEdge.left ||
              _dragSheetEdge == SheetEdge.right
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown;
    }
    if (_spacePressed) return SystemMouseCursors.grab;
    return switch (vm.tool) {
      CanvasTool.panSelect => _hoverCursor,
      CanvasTool.lasso => _hoverCursor,
      CanvasTool.textSelect =>
        _hoverCursor == SystemMouseCursors.click
            ? SystemMouseCursors.click
            : SystemMouseCursors.text,
      CanvasTool.pen ||
      CanvasTool.shape ||
      CanvasTool.highlighter ||
      CanvasTool.eraser => SystemMouseCursors.precise,
      CanvasTool.placeNote => SystemMouseCursors.click,
    };
  }

  void _handlePointerHover(PointerHoverEvent event) {
    if (vm.tool == CanvasTool.eraser) {
      vm.updateEraserCursor(event.localPosition);
    } else if (vm.eraserCursorWorld != null) {
      vm.updateEraserCursor(null);
    }

    if (_dragKind != _ActiveDragKind.none) return;
    PdfLinkHit? link;
    if (!_spacePressed &&
        !_wheelTicker.isActive &&
        (vm.tool == CanvasTool.panSelect || vm.tool == CanvasTool.textSelect)) {
      link = _pdfLinkAt(event.localPosition);
    }
    if (link != null) {
      vm.setHoveredNoteId(null);
      _previewLink(link);
      if (_hoverCursor != SystemMouseCursors.click) {
        setState(() => _hoverCursor = SystemMouseCursors.click);
      }
      return;
    }
    _dismissPreviewSoon();

    if (vm.tool == CanvasTool.lasso) {
      final world = vm.screenToWorld(event.localPosition);
      final lassoHit = vm.hitTestLassoSelection(world.dx, world.dy);
      final next = switch (lassoHit) {
        LassoHitPart.deleteButton => SystemMouseCursors.click,
        LassoHitPart.moveBody => SystemMouseCursors.move,
        null => SystemMouseCursors.precise,
      };
      if (next != _hoverCursor) setState(() => _hoverCursor = next);
      return;
    }

    if (vm.tool == CanvasTool.textSelect) {
      final world = vm.screenToWorld(event.localPosition);
      final next = vm.hitTestHighlight(world.dx, world.dy) != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.text;
      if (next != _hoverCursor) setState(() => _hoverCursor = next);
      return;
    }

    if (vm.tool != CanvasTool.panSelect) {
      vm.setHoveredNoteId(null);
      return;
    }
    final world = vm.screenToWorld(event.localPosition);
    MouseCursor next = SystemMouseCursors.grab;

    final lassoHit = vm.hitTestLassoSelection(world.dx, world.dy);
    if (lassoHit != null) {
      vm.setHoveredNoteId(null);
      next = lassoHit == LassoHitPart.deleteButton
          ? SystemMouseCursors.click
          : SystemMouseCursors.move;
    } else {
      final noteHit = vm.hitTestNotes(world.dx, world.dy);
      if (noteHit != null) {
        vm.setHoveredNoteId(noteHit.id);
        next = SystemMouseCursors.move;
      } else {
        vm.setHoveredNoteId(null);
        final imgHit = vm.hitTestImages(world.dx, world.dy);
        if (imgHit != null) {
          next = switch (imgHit.part) {
            ImageHitPart.resizeBottomRight =>
              SystemMouseCursors.resizeUpLeftDownRight,
            ImageHitPart.deleteButton => SystemMouseCursors.click,
            ImageHitPart.body => SystemMouseCursors.move,
          };
        } else if (vm.hitTestHighlight(world.dx, world.dy) != null) {
          next = SystemMouseCursors.click;
        } else {
          final edgeHit = vm.hitTestSheetEdge(world.dx, world.dy);
          if (edgeHit != null) {
            next =
                edgeHit.edge == SheetEdge.left ||
                    edgeHit.edge == SheetEdge.right
                ? SystemMouseCursors.resizeLeftRight
                : SystemMouseCursors.resizeUpDown;
          }
        }
      }
    }

    if (next != _hoverCursor) {
      setState(() => _hoverCursor = next);
    }
  }

  void _startTrackpad(PointerPanZoomStartEvent e) {
    if (_dragPointer != null ||
        _stylusPointer != null ||
        !widget.isActiveTab ||
        _modalOpenCount > 0) {
      return;
    }
    _stopWheel();
    _clearPreview();
    _trackpad = e.pointer;
    _trackpadScale = 1;
    _trackpadFocus = e.localPosition;
  }

  void _updateTrackpad(PointerPanZoomUpdateEvent e) {
    if (_trackpad != e.pointer ||
        !widget.isActiveTab ||
        _modalOpenCount > 0 ||
        !e.scale.isFinite ||
        e.scale <= 0) {
      return;
    }
    // Scale is cumulative from gesture start. Pan is already accelerated
    // by the OS and must not run through the mouse-wheel animation.
    final delta = e.localPanDelta;
    final factor = e.scale / _trackpadScale;
    if (factor == 1) {
      vm.panBy(delta, _viewportSize);
    } else {
      vm.zoomAndPanAt(_trackpadFocus, factor, delta, _viewportSize);
    }
    _trackpadFocus += delta;
    _trackpadScale = e.scale;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta == Offset.zero) {
      return;
    }
    _clearPreview();
    _trackpad = null;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl) {
      final dy = event.scrollDelta.dy;
      if (dy == 0) return;
      if (defaultTargetPlatform != TargetPlatform.windows ||
          MediaQuery.disableAnimationsOf(context)) {
        _stopWheel();
        vm.zoomAt(event.localPosition, dy < 0 ? 1.12 : 0.89, _viewportSize);
        return;
      }
      if (!_wheelX.isIdle || !_wheelY.isIdle) _stopWheel();
      _startWheel();
      _zoomFocus = event.localPosition;
      // Add logarithmic steps so opposite notches are exact inverses.
      _zoomSteps.add(
        (-dy / 100).clamp(-1.0, 1.0) * math.log(1.12),
        _previousWheelUs,
        animate: true,
      );
      return;
    }
    if (!_zoomSteps.isIdle) _stopWheel();

    // Merge a burst into one camera update per display frame. Precision
    // scrolling already has its own acceleration and inertia.
    final raw = -event.scrollDelta;
    final wheel =
        event.kind == PointerDeviceKind.mouse &&
        math.max(raw.dx.abs(), raw.dy.abs()) >= 20;
    // Flutter delivers 53 logical pixels per notch on Linux and 100 at
    // default Windows settings. Keep the OS multiplier for custom speeds.
    final gain = switch (defaultTargetPlatform) {
      TargetPlatform.linux => 120 / 53,
      TargetPlatform.windows => 120 / 100,
      _ => 1.7,
    };
    final delta = wheel ? raw * gain : raw;
    final animate = wheel && !MediaQuery.disableAnimationsOf(context);
    _startWheel();
    _wheelX.add(delta.dx, _previousWheelUs, animate: animate);
    _wheelY.add(delta.dy, _previousWheelUs, animate: animate);
  }

  void _startWheel() {
    if (_wheelTicker.isActive && _cameraChanged) _stopWheel();
    if (!_wheelTicker.isActive) {
      _wheelPan = vm.pan;
      _wheelZoom = vm.zoom;
      // A ticker's first elapsed time is zero. Move on that first frame.
      final rate = View.of(context).display.refreshRate;
      _wheelFrameUs = (1e6 / (rate > 0 ? rate : 60)).round();
      _previousWheelUs = -_wheelFrameUs;
      _wheelTicker.start();
    }
  }

  bool get _cameraChanged => vm.pan != _wheelPan || vm.zoom != _wheelZoom;

  void _advanceWheel(Duration elapsed) {
    // A page jump, fit command or other camera change takes precedence.
    if (_cameraChanged) {
      _stopWheel();
      return;
    }
    // If rendering missed a vsync, taking the entire catch-up step at once
    // makes a steady wheel appear to alternate between fast and slow frames.
    // Spread the excess over subsequent frames, at most one frame behind.
    final late = elapsed.inMicroseconds - _previousWheelUs - _wheelFrameUs;
    final carry = (late * 2 ~/ 3).clamp(0, _wheelFrameUs);
    final now = elapsed.inMicroseconds - carry;
    final delta = Offset(
      _wheelX.advance(_previousWheelUs, now),
      _wheelY.advance(_previousWheelUs, now),
    );
    final zoomStep = _zoomSteps.advance(_previousWheelUs, now);
    _previousWheelUs = now;
    if (_wheelX.isIdle && _wheelY.isIdle && _zoomSteps.isIdle) {
      _wheelTicker.stop();
    }
    if (delta != Offset.zero) vm.panBy(delta, _viewportSize);
    if (zoomStep != 0) vm.zoomAt(_zoomFocus, math.exp(zoomStep), _viewportSize);
    _wheelPan = vm.pan;
    _wheelZoom = vm.zoom;
  }

  void _stopWheel() {
    _wheelTicker.stop();
    _wheelX.clear();
    _wheelY.clear();
    _zoomSteps.clear();
    _trackpad = null;
  }

  void _editOrInsertNote(Offset position) {
    final world = vm.screenToWorld(position);
    final note = vm.hitTestNotes(world.dx, world.dy);
    if (note == null) {
      vm.createNoteAtScreen(position);
    } else {
      vm.selectNote(note.id, openEditor: true);
    }
  }

  PdfLinkHit? _pdfLinkAt(Offset pos, {bool touch = false}) {
    final hit = vm.pdfLinkAt(pos, touch: touch);
    if (hit == null) return null;
    final point = vm.screenToWorld(pos);
    if (vm.hitTestHighlight(point.dx, point.dy) != null ||
        vm.hitTestLassoSelection(point.dx, point.dy) != null ||
        vm.hitTestNotes(point.dx, point.dy) != null ||
        vm.hitTestImages(point.dx, point.dy) != null) {
      return null;
    }
    return hit;
  }

  void _handlePointerDown(PointerDownEvent event) {
    _stopWheel();
    _clearPreview();
    _focusNode.requestFocus();

    final isStylus =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    if (isStylus) {
      if (_stylusPointer != null) return;
      // A resting finger can arrive first; the pen then takes ownership.
      if (_activeTouchPointers.isNotEmpty) {
        _finishDrag(cancel: true);
        _activeTouchPointers.clear();
        _resetPinch();
      }
      _stylusPointer = event.pointer;
    } else if (_stylusPointer != null) {
      return;
    }

    if (event.kind == PointerDeviceKind.touch) {
      if (_activeTouchPointers.isEmpty) {
        _multiTouchStartMs = DateTime.now().millisecondsSinceEpoch;
        _multiTouchMovedDist = 0;
      }
      _activeTouchPointers[event.pointer] = event.localPosition;
      if (_activeTouchPointers.length >= 2) {
        if (_dragKind != _ActiveDragKind.pinchZoom) _finishDrag(cancel: true);
        _maxSimultaneousTouches = math.max(
          _maxSimultaneousTouches,
          _activeTouchPointers.length,
        );
        _dragKind = _ActiveDragKind.pinchZoom;
        _rebasePinch();
        return;
      }
    } else if (_dragPointer != null) {
      return;
    }
    _dragPointer = event.pointer;
    _lastPointerPos = event.localPosition;
    _dragKind = _ActiveDragKind.none;
    _dragEntityId = null;
    _dragSheetEdge = null;
    // The inline editor, frame and tools are siblings of this listener. A
    // pointer reaching the paper has therefore left the text box.
    if (vm.selectedNoteId != null) vm.selectNote(null);

    final isInkTool =
        vm.tool == CanvasTool.pen ||
        vm.tool == CanvasTool.highlighter ||
        vm.tool == CanvasTool.shape;
    final isMiddleOrSpace =
        _spacePressed ||
        (event.buttons & kMiddleMouseButton) != 0 ||
        (event.buttons & kSecondaryMouseButton) != 0;

    // 1. Stylus eraser tail or secondary barrel button -> instant dual-mode erase
    if (event.kind == PointerDeviceKind.invertedStylus ||
        (isStylus && (event.buttons & kSecondaryStylusButton) != 0)) {
      _dragKind = _ActiveDragKind.eraseInk;
      vm.beginEraseGesture(event.localPosition);
      return;
    }

    // 1b. Stylus primary barrel button -> instant freehand ink lasso selection/drag
    if (isStylus && (event.buttons & kPrimaryStylusButton) != 0) {
      final world = vm.screenToWorld(event.localPosition);
      if (vm.hasLassoSelection &&
          vm.hitTestLassoSelection(world.dx, world.dy) ==
              LassoHitPart.moveBody) {
        _dragKind = _ActiveDragKind.moveLassoStrokes;
        return;
      }
      _dragKind = _ActiveDragKind.drawLasso;
      vm.beginLasso(event.localPosition);
      return;
    }

    final touch = event.kind == PointerDeviceKind.touch;
    if (!isMiddleOrSpace &&
        (vm.tool == CanvasTool.textSelect ||
            vm.tool == CanvasTool.panSelect ||
            touch && vm.fingerAction != FingerAction.useTool)) {
      final link = _pdfLinkAt(event.localPosition, touch: touch);
      if (link != null) {
        vm.clearTextSelection();
        _dragKind = _ActiveDragKind.tapText;
        _pressedLink = link;
        if (touch) _previewLink(link, touch: true);
        return;
      }
    }

    // Wait for pointer-up to distinguish a click on existing text markup
    // from dragging through it to select a new range or pan the page.
    if (!isMiddleOrSpace &&
        (vm.tool == CanvasTool.textSelect || vm.tool == CanvasTool.panSelect)) {
      final world = vm.screenToWorld(event.localPosition);
      final hit = vm.hitTestHighlight(world.dx, world.dy);
      if (hit != null &&
          (vm.tool == CanvasTool.textSelect ||
              (vm.hitTestLassoSelection(world.dx, world.dy) == null &&
                  vm.hitTestNotes(world.dx, world.dy) == null &&
                  vm.hitTestImages(world.dx, world.dy) == null))) {
        _dragKind = _ActiveDragKind.tapText;
        _dragEntityId = hit.id;
        return;
      }
      vm.clearTextSelection();
      if (vm.tool == CanvasTool.textSelect) {
        _dragKind = _ActiveDragKind.tapText;
        return;
      }
    }

    if (event.kind == PointerDeviceKind.touch) {
      if (vm.tool == CanvasTool.placeNote || vm.tool == CanvasTool.panSelect) {
        final world = vm.screenToWorld(event.localPosition);
        final note = vm.hitTestNotes(world.dx, world.dy);
        if (vm.tool == CanvasTool.placeNote ||
            note != null && vm.fingerAction != FingerAction.useTool) {
          _dragKind = _ActiveDragKind.placeNote;
          _dragEntityId = note?.id;
          return;
        }
      }
      if (vm.linkOriginPage != null &&
          vm.fingerAction != FingerAction.useTool) {
        // A tap dismisses the jump. A drag still uses the configured finger
        // action, including erasing from the original contact point.
        _dragKind = _ActiveDragKind.tapText;
        return;
      }
      switch (vm.fingerAction) {
        case FingerAction.pan:
          _dragKind = _ActiveDragKind.panCanvas;
          return;
        case FingerAction.erase:
          _dragKind = _ActiveDragKind.eraseInk;
          vm.beginEraseGesture(event.localPosition);
          return;
        case FingerAction.useTool:
          break;
      }
    }

    // 3. Space / Middle / Right drag ALWAYS pans canvas exclusively
    if (isMiddleOrSpace) {
      _dragKind = _ActiveDragKind.panCanvas;
      setState(() {});
      return;
    }

    // 3b. Active Lasso Selection hit-testing (drag or delete selected ink strokes)
    if (vm.hasLassoSelection &&
        (vm.tool == CanvasTool.lasso || vm.tool == CanvasTool.panSelect)) {
      final world = vm.screenToWorld(event.localPosition);
      final lassoHit = vm.hitTestLassoSelection(world.dx, world.dy);
      if (lassoHit == LassoHitPart.deleteButton) {
        vm.deleteSelectedStrokes();
        return;
      }
      if (lassoHit == LassoHitPart.moveBody) {
        _dragKind = _ActiveDragKind.moveLassoStrokes;
        setState(() {});
        return;
      }
    }

    // 4. Select / Move / Resize mode (strict reverse-Z hit testing — NEVER double-drags!)
    if (vm.tool == CanvasTool.panSelect) {
      final world = vm.screenToWorld(event.localPosition);

      // The next tap on a selected block belongs to its inline editor.
      final note = vm.hitTestNotes(world.dx, world.dy);
      if (note != null) {
        vm.clearLassoSelection();
        vm.selectNote(note.id);
        _dragKind = _ActiveDragKind.moveNote;
        _dragEntityId = note.id;
        setState(() {});
        return;
      }

      // 4b. Check Images next
      final imgHit = vm.hitTestImages(world.dx, world.dy);
      if (imgHit != null) {
        vm.clearLassoSelection();
        final img = imgHit.image;
        if (imgHit.part == ImageHitPart.deleteButton) {
          vm.deleteImage(img.id);
          return;
        }
        if (imgHit.part == ImageHitPart.resizeBottomRight) {
          vm.selectImage(img.id);
          _dragKind = _ActiveDragKind.resizeImage;
          _dragEntityId = img.id;
          setState(() {});
          return;
        }
        vm.selectImage(img.id);
        _dragKind = _ActiveDragKind.moveImage;
        _dragEntityId = img.id;
        setState(() {});
        return;
      }

      // 4c. Check Canvas Sheet Edges (drag border directly to resize custom canvas!)
      final edgeHit = vm.hitTestSheetEdge(world.dx, world.dy);
      if (edgeHit != null) {
        vm.clearLassoSelection();
        _dragKind = _ActiveDragKind.resizeSheetEdge;
        _dragSheetEdge = edgeHit.edge;
        setState(() {});
        return;
      }

      // 4d. Empty desk / PDF background -> deselect & pan canvas exclusively
      vm.clearLassoSelection();
      vm.selectImage(null);
      vm.clearTextSelection();
      // Use the existing click/drag threshold while a jump is marked. Keep
      // the return button during a pan, even when it starts on the reference.
      _dragKind =
          vm.linkOriginPage != null &&
              (touch ||
                  event.kind == PointerDeviceKind.mouse &&
                      event.buttons == kPrimaryMouseButton)
          ? _ActiveDragKind.tapText
          : _ActiveDragKind.panCanvas;
      setState(() {});
      return;
    }

    // 6. Dual-Mode Eraser tool
    if (vm.tool == CanvasTool.eraser) {
      _dragKind = _ActiveDragKind.eraseInk;
      vm.beginEraseGesture(event.localPosition);
      return;
    }

    // 6b. Ink Lasso selection tool (start new freehand loop)
    if (vm.tool == CanvasTool.lasso) {
      _dragKind = _ActiveDragKind.drawLasso;
      vm.beginLasso(event.localPosition);
      return;
    }

    // 7. Unified Transparent Note / Formula block tool
    if (vm.tool == CanvasTool.placeNote) {
      _editOrInsertNote(event.localPosition);
      return;
    }

    // 8. Vector Ink drawing tools (unified pressure-sensitive ballpoint + highlighter)
    if (isInkTool) {
      _dragKind = _ActiveDragKind.drawInk;
      final pressure = isStylus && event.pressureMax > 0
          ? (event.pressure / event.pressureMax).clamp(0.05, 1.0)
          : 0.55;
      vm.beginStroke(
        event.localPosition,
        pressure: pressure,
        tiltX: event.tilt,
      );
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.kind == PointerDeviceKind.touch &&
        _activeTouchPointers.containsKey(event.pointer)) {
      final prevTouch = _activeTouchPointers[event.pointer]!;
      _activeTouchPointers[event.pointer] = event.localPosition;
      _multiTouchMovedDist += (event.localPosition - prevTouch).distance;
      if (_dragKind == _ActiveDragKind.pinchZoom) {
        if (_activeTouchPointers.length >= 2) {
          final pts = _activeTouchPointers.values.toList();
          final mid = (pts[0] + pts[1]) * 0.5;
          final dist = math.max(1.0, (pts[0] - pts[1]).distance);
          final prevMid = _lastPinchMid ?? mid;
          final prevDist = _lastPinchDist ?? dist;
          final scaleFactor = (dist / prevDist).clamp(0.7, 1.4);
          final panDelta = mid - prevMid;
          _lastPinchMid = mid;
          _lastPinchDist = dist;
          vm.zoomAndPanAt(mid, scaleFactor, panDelta, _viewportSize);
        }
        return;
      }
    }

    if (event.pointer != _dragPointer) return;
    final prev = _lastPointerPos;
    if ((_dragKind == _ActiveDragKind.tapText ||
            _dragKind == _ActiveDragKind.placeNote) &&
        prev != null) {
      final touch = event.kind == PointerDeviceKind.touch;
      final slop = touch ? kTouchSlop : 3.0;
      if ((event.localPosition - prev).distance < slop) return;
      _pressedLink = null;
      _clearPreview();
      vm.clearTextSelection();
      if (touch && vm.fingerAction == FingerAction.erase) {
        _dragKind = _ActiveDragKind.eraseInk;
        vm.beginEraseGesture(prev);
      } else if (vm.tool == CanvasTool.textSelect &&
          (!touch || vm.fingerAction == FingerAction.useTool)) {
        _dragKind = _ActiveDragKind.selectText;
        vm.beginTextSelection(prev);
      } else {
        _dragKind = _ActiveDragKind.panCanvas;
      }
    }
    _lastPointerPos = event.localPosition;
    final screenDelta = prev != null ? event.localPosition - prev : Offset.zero;
    final worldDelta = Offset(
      screenDelta.dx / vm.zoom,
      screenDelta.dy / vm.zoom,
    );

    switch (_dragKind) {
      case _ActiveDragKind.none:
      case _ActiveDragKind.tapText:
      case _ActiveDragKind.placeNote:
      case _ActiveDragKind.pinchZoom:
        return;
      case _ActiveDragKind.panCanvas:
        vm.panBy(screenDelta, _viewportSize);
      case _ActiveDragKind.moveImage:
        if (_dragEntityId != null) {
          vm.moveImageLocally(_dragEntityId!, worldDelta);
        }
      case _ActiveDragKind.resizeImage:
        if (_dragEntityId != null) {
          vm.resizeImageLocally(_dragEntityId!, worldDelta);
        }
      case _ActiveDragKind.moveNote:
        if (_dragEntityId != null) {
          vm.moveNoteLocally(_dragEntityId!, worldDelta);
        }
      case _ActiveDragKind.resizeSheetEdge:
        if (_dragSheetEdge != null) {
          vm.resizeCanvasEdgeLocally(_dragSheetEdge!, worldDelta);
        }
      case _ActiveDragKind.selectText:
        vm.updateTextSelection(event.localPosition);
      case _ActiveDragKind.eraseInk:
        vm.continueEraseGesture(event.localPosition);
      case _ActiveDragKind.drawLasso:
        vm.appendLassoPoint(event.localPosition);
      case _ActiveDragKind.moveLassoStrokes:
        vm.moveSelectedStrokesLocally(worldDelta);
      case _ActiveDragKind.drawInk:
        final isStylus = event.kind == PointerDeviceKind.stylus;
        final pressure = isStylus && event.pressureMax > 0
            ? (event.pressure / event.pressureMax).clamp(0.05, 1.0)
            : 0.55;
        vm.appendStrokePoint(
          event.localPosition,
          pressure: pressure,
          tiltX: event.tilt,
        );
    }
  }

  void _rebasePinch() {
    final pts = _activeTouchPointers.values.take(2).toList();
    _lastPinchMid = (pts[0] + pts[1]) * 0.5;
    _lastPinchDist = math.max(1.0, (pts[0] - pts[1]).distance);
  }

  void _resetPinch() {
    _lastTextTap = null;
    _dragKind = _ActiveDragKind.none;
    _lastPinchMid = null;
    _lastPinchDist = null;
    _maxSimultaneousTouches = 0;
    _multiTouchMovedDist = 0;
  }

  void _handlePointerUp(PointerEvent event) {
    final cancel = event is PointerCancelEvent;
    if (event.pointer == _stylusPointer) _stylusPointer = null;
    if (event.kind == PointerDeviceKind.touch) {
      if (_activeTouchPointers.remove(event.pointer) == null) return;
      if (_dragKind == _ActiveDragKind.pinchZoom) {
        if (cancel) _multiTouchMovedDist = double.infinity;
        if (_activeTouchPointers.length >= 2) _rebasePinch();
        if (_activeTouchPointers.isEmpty) {
          final elapsed =
              DateTime.now().millisecondsSinceEpoch - _multiTouchStartMs;
          if (elapsed < 270 && _multiTouchMovedDist < 24) {
            if (_maxSimultaneousTouches == 2) vm.undo();
            if (_maxSimultaneousTouches == 3) vm.redo();
          }
          _resetPinch();
        }
        return;
      }
    }
    if (event.pointer != _dragPointer) return;
    if (!cancel &&
        vm.tool == CanvasTool.shape &&
        _dragKind == _ActiveDragKind.drawInk) {
      vm.appendStrokePoint(event.localPosition, pressure: 0.5);
    }
    final prevTap = _lastTextTap;
    _lastTextTap = null;
    if (!cancel &&
        (event.kind == PointerDeviceKind.mouse ||
            event.kind == PointerDeviceKind.touch) &&
        _dragKind == _ActiveDragKind.tapText &&
        _pressedLink == null &&
        _dragEntityId == null) {
      vm.closeLink(_viewportSize);
    }
    if (_pressedLink case final link?) {
      final touch = event.kind == PointerDeviceKind.touch;
      if (!cancel && _pdfLinkAt(event.localPosition, touch: touch) == link) {
        unawaited(_followLink(link));
      } else {
        _clearPreview();
      }
    } else if (!cancel &&
        vm.tool == CanvasTool.textSelect &&
        _dragKind == _ActiveDragKind.tapText) {
      final slop = event.kind == PointerDeviceKind.mouse ? 6.0 : kTouchSlop;
      if (prevTap != null &&
          event.kind == prevTap.kind &&
          event.timeStamp - prevTap.time <= kDoubleTapTimeout &&
          (prevTap.pos - event.localPosition).distance < slop) {
        if (vm.selectWordAtScreen(event.localPosition)) _dragEntityId = null;
      } else {
        _lastTextTap = (
          time: event.timeStamp,
          pos: event.localPosition,
          kind: event.kind,
        );
      }
    }
    _finishDrag(cancel: cancel);
    if (event.kind != PointerDeviceKind.mouse) vm.updateEraserCursor(null);
  }

  void _finishDrag({required bool cancel}) {
    _pressedLink = null;
    if (cancel) _clearPreview();
    final lastPos = _lastPointerPos;
    _dragPointer = null;
    final kind = _dragKind;
    final entityId = _dragEntityId;
    _dragKind = _ActiveDragKind.none;
    _dragEntityId = null;
    _dragSheetEdge = null;
    _lastPointerPos = null;

    switch (kind) {
      case _ActiveDragKind.moveImage:
      case _ActiveDragKind.resizeImage:
        if (entityId != null) vm.commitImage(entityId);
      case _ActiveDragKind.moveNote:
        if (entityId != null) vm.commitNoteAnchor(entityId);
      case _ActiveDragKind.resizeSheetEdge:
        vm.commitSheetConfig();
      case _ActiveDragKind.placeNote:
        if (!cancel && lastPos != null && _multiTouchMovedDist < kTouchSlop) {
          if (entityId != null && vm.tool == CanvasTool.panSelect) {
            vm.selectNote(entityId);
          } else {
            _editOrInsertNote(lastPos);
          }
        }
      case _ActiveDragKind.drawInk:
        if (cancel) {
          vm.cancelActiveStroke();
        } else {
          vm.endStroke();
        }
      case _ActiveDragKind.eraseInk:
        if (cancel) {
          vm.cancelEraseGesture();
        } else {
          vm.finishEraseGesture();
        }
      case _ActiveDragKind.drawLasso:
        if (cancel) {
          vm.clearLassoSelection();
        } else {
          vm.endLasso();
        }
      case _ActiveDragKind.tapText:
        if (!cancel && entityId != null) vm.selectHighlight(entityId);
      case _ActiveDragKind.selectText:
        if (cancel) vm.clearTextSelection();
      case _ActiveDragKind.moveLassoStrokes:
        vm.commitSelectedStrokes();
      default:
        break;
    }
    setState(() {});
  }

  Future<void> _exportPdf({Set<String>? selectedIds}) =>
      _withOverlayPaused(() async {
        final navigator = Navigator.of(context);
        final progress = DialogRoute<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => const PopScope(
            canPop: false,
            child: AlertDialog(
              content: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: PasteColors.ink,
                    ),
                  ),
                  SizedBox(width: 16),
                  Text('正在导出 PDF…'),
                ],
              ),
            ),
          ),
        );
        unawaited(navigator.push(progress));
        try {
          await vm.exportPdf((file, name) async {
            if (!mounted) return null;
            if (FilePicker.supportsSaveFileFromStream) {
              return FilePicker.saveFileFromStream(
                dialogTitle: '导出 PDF',
                fileName: name,
                mimeType: 'application/pdf',
                data: file.openRead().map(Uint8List.fromList),
              );
            }
            return FilePicker.saveFile(
              dialogTitle: '导出 PDF',
              fileName: name,
              mimeType: 'application/pdf',
              bytes: await file.readAsBytes(),
            );
          }, selectedIds: selectedIds);
        } finally {
          if (progress.isActive) navigator.removeRoute(progress);
        }
      });

  Future<void> _pickAndInsertImage() async {
    _setMenuOpen(true);
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      final path = file?.path;
      if (path != null) {
        await vm.addImageFile(path, _viewportSize);
      }
    } finally {
      _setMenuOpen(false);
    }
  }

  Future<void> _captureCameraPhoto() async {
    _setMenuOpen(true);
    try {
      final path = await AndroidPlatformService.instance.captureCameraPhoto();
      if (path != null && mounted) {
        await vm.addImageFile(path, _viewportSize);
      }
    } finally {
      _setMenuOpen(false);
    }
  }

  // ===========================================================================
  // Touch reader page navigation and margin notes.
  // ===========================================================================

  Future<void> _deleteSelectedPages(Set<String> ids) =>
      _withOverlayPaused(() async {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('删除所选的 ${ids.length} 页？'),
            content: const Text('所选页上的笔迹、批注和图片也会删除。原 PDF 文件会保留。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: PasteColors.crimson,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (mounted && ok == true) {
          final deleted = await vm.editPages(
            ids,
            PageBatchAction.delete,
            _viewportSize,
          );
          if (mounted && deleted) _offerRestore(ids);
        }
      });

  void _offerRestore(Set<String> ids) {
    final compact =
        MediaQuery.sizeOf(context).width < PasteBreakpoints.compactMax;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已删除 ${ids.length} 页'),
          persist: false,
          behavior: SnackBarBehavior.floating,
          margin: compact ? const EdgeInsets.fromLTRB(15, 5, 15, 58) : null,
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              if (mounted) {
                vm.editPages(ids, PageBatchAction.restore, _viewportSize);
              }
            },
          ),
        ),
      );
  }

  Future<void> _confirmDeletePage(PageLayout page) =>
      _withOverlayPaused(() async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('删除第 ${page.pageIndex + 1} 页？'),
            content: Text(
              '这页和上面的笔迹、批注及图片将一起删除。'
              '${page.hasPdf ? '原 PDF 文件不会被修改。' : ''}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: PasteColors.crimson,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (mounted && confirmed == true) {
          await vm.editPage(page, PageAction.delete, _viewportSize);
          if (mounted && !vm.layout.pages.any((p) => p.id == page.id)) {
            _offerRestore({page.id});
          }
        }
      });

  Future<void> _openMobileMarginSheet(int curPage) async {
    _setMenuOpen(true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => MobileMarginNotesSheet(
          vm: vm,
          currentPageIndex: curPage,
          viewportSize: _viewportSize,
          onAddNote: () {
            vm.createNoteAtScreen(
              Offset(_viewportSize.width * 0.5, _viewportSize.height * 0.35),
            );
          },
          onAddImage: _pickAndInsertImage,
          onCapturePhoto: Platform.isAndroid ? _captureCameraPhoto : null,
        ),
      );
    } finally {
      _setMenuOpen(false);
    }
  }

  Future<void> _showSettings() => _withOverlayPaused(() async {
    final fit = await showDialog<bool>(
      context: context,
      builder: (_) => CanvasSettingsDialog(vm: vm),
    );
    if (mounted && fit == true) vm.fitCanvas(_viewportSize);
  });

  Future<void> _showPreambleDialog() async {
    final ctrl = TextEditingController(text: vm.canvas.preamble);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          '文档级 Typst 公共宏 (Preamble)',
          style: TextStyle(fontSize: 16),
        ),
        content: SizedBox(
          width: 500,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
            decoration: const InputDecoration(
              hintText: '#let E = math.bb("E")\n#let KL = math.op("KL")',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存并重渲染'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await vm.updatePreamble(ctrl.text);
    }
  }
}
