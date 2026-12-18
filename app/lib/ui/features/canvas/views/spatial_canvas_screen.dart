import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../data/services/android_platform_service.dart';
import '../../../../domain/models/canvas_models.dart';
import '../../../core/responsive.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import '../widgets/canvas_painters.dart';
import '../widgets/canvas_settings_dialog.dart';
import '../widgets/canvas_toolbar.dart';
import '../widgets/mobile_margin_notes_sheet.dart';
import '../widgets/note_editor_panel.dart';
import '../widgets/pdf_selection_toolbar.dart';

enum _ActiveDragKind {
  none,
  panCanvas,
  pinchZoom,
  moveImage,
  resizeImage,
  moveNote,
  resizeNoteWidth,
  resizeSheetEdge,
  selectText,
  tapText,
  placeNote,
  drawInk,
  eraseInk,
  drawLasso,
  moveLassoStrokes,
}

/// Unified Spatial Canvas reader tab supporting Desktop, Android Tablet (Jetpack Ink
/// front-buffered stylus + palm rejection), and Android Phone (Focus Mode + margin cards).
class SpatialCanvasScreen extends StatefulWidget {
  const SpatialCanvasScreen({
    super.key,
    required this.viewModel,
    required this.onBackToLibrary,
    this.isActiveTab = true,
  });

  final CanvasViewModel viewModel;
  final VoidCallback onBackToLibrary;
  final bool isActiveTab;

  @override
  State<SpatialCanvasScreen> createState() => _SpatialCanvasScreenState();
}

class _SpatialCanvasScreenState extends State<SpatialCanvasScreen> {
  final FocusNode _focusNode = FocusNode();
  final FocusNode _editorFocus = FocusNode();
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

  // Double-click detection on note cards (to open Typst/Markdown editor)
  String? _lastClickedNoteId;
  int _lastClickNoteMs = 0;

  // Dynamic hover cursor feedback
  MouseCursor _hoverCursor = SystemMouseCursors.basic;

  CanvasViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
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
    if (Platform.isAndroid && oldWidget.isActiveTab != widget.isActiveTab) {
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
  void dispose() {
    vm.removeListener(_onVmChanged);
    if (Platform.isAndroid) {
      AndroidPlatformService.instance.setNativeStrokeListener(vm.item.id, null);
    }
    if (Platform.isAndroid && widget.isActiveTab) {
      unawaited(
        AndroidPlatformService.instance.configureStylusOverlay(enabled: false),
      );
    }
    _editorFocus.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (_editorFocus.hasFocus) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        vm.closeNoteEditor();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.space) {
      setState(() => _spacePressed = event is! KeyUpEvent);
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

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
            builder: (context, _) {
              _scheduleSyncStylusOverlay();
              final note = vm.editingNote;
              final showPages =
                  !vm.item.isStandaloneNote ||
                  (!vm.isLoading &&
                      (!vm.layout.isInfinite || vm.layout.pages.length > 1));
              final separatePages = compact && note == null && showPages;
              final page = vm.currentVisiblePage(_viewportSize);
              final navigation = PageNavigation(
                vm: vm,
                page: page,
                viewportSize: _viewportSize,
                onNotes: () => _openMobileMarginSheet(page),
                onMenuVisibility: _setMenuOpen,
                onDelete: _confirmDeletePage,
              );
              return Column(
                children: [
                  CanvasToolbar(
                    vm: vm,
                    viewportSize: _viewportSize,
                    navigation: compact || !showPages ? null : navigation,
                    onBack: widget.onBackToLibrary,
                    onMenuVisibility: _setMenuOpen,
                    onInsertImage: _pickAndInsertImage,
                    onCamera: Platform.isAndroid ? _captureCameraPhoto : null,
                    onSettings: _showSettings,
                    onExportPdf: _exportPdf,
                    onPreamble: () => _withOverlayPaused(_showPreambleDialog),
                  ),
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(child: LayoutBuilder(builder: _buildViewport)),
                        if (!compact && note != null)
                          NoteEditorPanel(
                            vm: vm,
                            note: note,
                            focusNode: _editorFocus,
                          ),
                      ],
                    ),
                  ),
                  if (separatePages)
                    DecoratedBox(
                      decoration: const BoxDecoration(
                        border: Border(
                          top: BorderSide(color: PasteColors.border),
                        ),
                      ),
                      child: SizedBox(
                        height: 48,
                        width: double.infinity,
                        child: Center(child: navigation),
                      ),
                    ),
                  if (compact && note != null)
                    SizedBox(
                      height: math.min(
                        320.0,
                        MediaQuery.sizeOf(context).height * 0.36,
                      ),
                      child: NoteEditorPanel(
                        vm: vm,
                        note: note,
                        focusNode: _editorFocus,
                        isBottomSheet: true,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // Only this box is drawable. Both Flutter and Jetpack Ink use its physical
  // bounds, so the fixed toolbar and navigation never receive ink.
  Widget _buildViewport(BuildContext context, BoxConstraints constraints) {
    final resized = _viewportSize != constraints.biggest;
    _viewportSize = constraints.biggest;
    if (!_viewportSize.isEmpty && (!_initialized || resized)) {
      final firstLayout = !_initialized;
      _initialized = true;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (firstLayout) {
          vm.initialize(_viewportSize, dpr);
        } else {
          vm.ensureVisiblePagesRendered(_viewportSize);
          // Refresh page and zoom controls after rotation or opening the editor.
          setState(() {});
        }
      });
    }
    return ColoredBox(
      key: _viewportKey,
      color: PasteColors.desk,
      child: IgnorePointer(
        ignoring: _modalOpenCount > 0,
        child: _buildUnifiedCanvasViewport(),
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

    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(
            child: MouseRegion(
              cursor: _computeEffectiveCursor(),
              onHover: _handlePointerHover,
              onExit: (_) {
                vm.updateEraserCursor(null);
                vm.setHoveredNoteId(null);
              },
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _handlePointerSignal,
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

          if (_dragKind != _ActiveDragKind.selectText &&
              (vm.selectionDraft != null || vm.selectedHighlightId != null))
            PdfSelectionToolbar(vm: vm, viewportSize: _viewportSize),
        ],
      ),
    );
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
    if (_dragKind == _ActiveDragKind.resizeNoteWidth) {
      return SystemMouseCursors.resizeLeftRight;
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
        vm.setHoveredNoteId(noteHit.note.id);
        next = switch (noteHit.part) {
          NoteHitPart.resizeRight => SystemMouseCursors.resizeLeftRight,
          NoteHitPart.editButton ||
          NoteHitPart.deleteButton => SystemMouseCursors.click,
          NoteHitPart.body => SystemMouseCursors.move,
        };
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

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final ctrl =
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed;
      if (ctrl) {
        final factor = event.scrollDelta.dy < 0 ? 1.12 : 0.89;
        vm.zoomAt(event.localPosition, factor, _viewportSize);
      } else {
        vm.panBy(
          Offset(-event.scrollDelta.dx, -event.scrollDelta.dy),
          _viewportSize,
        );
      }
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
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
    }

    if (event.kind == PointerDeviceKind.touch) {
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

      // 4a. Check Notes first (topmost visual elements)
      final noteHit = vm.hitTestNotes(world.dx, world.dy);
      if (noteHit != null) {
        vm.clearLassoSelection();
        final note = noteHit.note;
        if (noteHit.part == NoteHitPart.deleteButton) {
          vm.deleteNote(note.id);
          return;
        }
        if (noteHit.part == NoteHitPart.editButton) {
          vm.selectNote(note.id, openEditor: true);
          return;
        }
        if (noteHit.part == NoteHitPart.resizeRight) {
          vm.selectNote(note.id);
          _dragKind = _ActiveDragKind.resizeNoteWidth;
          _dragEntityId = note.id;
          setState(() {});
          return;
        }
        // Body hit -> detect double-click to edit, otherwise drag ONLY the note
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final isDoubleClick =
            _lastClickedNoteId == note.id && (nowMs - _lastClickNoteMs) < 340;
        _lastClickedNoteId = note.id;
        _lastClickNoteMs = nowMs;
        if (isDoubleClick) {
          vm.selectNote(note.id, openEditor: true);
          return;
        }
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
      vm.selectNote(null);
      vm.selectImage(null);
      vm.clearTextSelection();
      _dragKind = _ActiveDragKind.panCanvas;
      setState(() {});
      return;
    }

    // 5. Text selection tool
    if (vm.tool == CanvasTool.textSelect) {
      // A single click outside an annotation only dismisses its actions.
      _dragKind = _ActiveDragKind.tapText;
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
      if (event.kind == PointerDeviceKind.touch) {
        _dragKind = _ActiveDragKind.placeNote;
      } else {
        vm.createNoteAtScreen(event.localPosition);
      }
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
    if (_dragKind == _ActiveDragKind.tapText && prev != null) {
      final touch = event.kind == PointerDeviceKind.touch;
      final slop = touch ? kTouchSlop : 3.0;
      if ((event.localPosition - prev).distance < slop) return;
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
      case _ActiveDragKind.resizeNoteWidth:
        if (_dragEntityId != null) {
          vm.resizeNoteWidthLocally(_dragEntityId!, worldDelta.dx);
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
    _finishDrag(cancel: cancel);
    if (event.kind != PointerDeviceKind.mouse) vm.updateEraserCursor(null);
  }

  void _finishDrag({required bool cancel}) {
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
      case _ActiveDragKind.resizeNoteWidth:
        if (entityId != null) vm.commitNoteAnchor(entityId, rerender: true);
      case _ActiveDragKind.resizeSheetEdge:
        vm.commitSheetConfig();
      case _ActiveDragKind.placeNote:
        if (!cancel && lastPos != null && _multiTouchMovedDist < kTouchSlop) {
          vm.createNoteAtScreen(lastPos);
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

  Future<void> _exportPdf() => _withOverlayPaused(() async {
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
      });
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
