import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import '../widgets/canvas_painters.dart';
import '../widgets/note_editor_panel.dart';

enum _ActiveDragKind {
  none,
  panCanvas,
  moveImage,
  resizeImage,
  moveNote,
  resizeNoteWidth,
  resizeSheetEdge,
  selectText,
  drawInk,
  eraseInk,
  drawLasso,
  moveLassoStrokes,
}

/// Unified Spatial Canvas reader tab styled cleanly like Zotero 7 PDF Reader:
/// - Single 38px top tool strip (tools, page nav, zoom, custom canvas size configurator, macros)
/// - Pure deterministic single-pointer state machine (zero image/canvas double-drag!)
/// - Pure GPU world-space rendering (rock-solid from 15% to 600% zoom, zero disappearing UI!)
class SpatialCanvasScreen extends StatefulWidget {
  const SpatialCanvasScreen({
    super.key,
    required this.viewModel,
    required this.onBackToLibrary,
  });

  final CanvasViewModel viewModel;
  final VoidCallback onBackToLibrary;

  @override
  State<SpatialCanvasScreen> createState() => _SpatialCanvasScreenState();
}

class _SpatialCanvasScreenState extends State<SpatialCanvasScreen> {
  final FocusNode _focusNode = FocusNode();

  bool _spacePressed = false;
  bool _initialized = false;
  Size _viewportSize = const Size(1280, 800);

  // Deterministic single-pointer interaction state machine
  _ActiveDragKind _dragKind = _ActiveDragKind.none;
  String? _dragEntityId;
  SheetEdge? _dragSheetEdge;
  Offset? _lastPointerPos;

  // Double-click detection on note cards (to open Typst/Markdown editor)
  String? _lastClickedNoteId;
  int _lastClickNoteMs = 0;

  // Dynamic hover cursor feedback
  MouseCursor _hoverCursor = SystemMouseCursors.basic;

  // Left-docked floating auto-hide tool palette state
  bool _dockPinned = false;
  bool _dockExpanded = true;
  bool _showInkFlyout = false;
  bool _showEraserFlyout = false;
  bool _bottomPillHovered = false;
  Timer? _dockHideTimer;

  CanvasViewModel get vm => widget.viewModel;

  static const _inkPalette = [
    (0xFF18181B, '墨黑'),
    (0xFFDC2626, '批注红'),
    (0xFF2563EB, '钴蓝'),
    (0xFF059669, '森绿'),
    (0xFF7C3AED, '靛紫'),
    (0xFFEAB308, '高亮黄'),
  ];

  @override
  void initState() {
    super.initState();
    vm.addListener(_onVmChanged);
    // Show floating left dock briefly on open, then auto-hide smoothly unless hovered/pinned
    _scheduleDockHide(delayMs: 1800);
  }

  void _openDock() {
    _dockHideTimer?.cancel();
    if (!_dockExpanded) {
      setState(() => _dockExpanded = true);
    }
  }

  void _scheduleDockHide({int delayMs = 900}) {
    _dockHideTimer?.cancel();
    if (_dockPinned || _showInkFlyout || _showEraserFlyout) return;
    _dockHideTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted && !_dockPinned && !_showInkFlyout && !_showEraserFlyout) {
        setState(() => _dockExpanded = false);
      }
    });
  }

  void _toggleDockPin() {
    _dockHideTimer?.cancel();
    setState(() {
      _dockPinned = !_dockPinned;
      if (_dockPinned) {
        _dockExpanded = true;
      }
    });
  }

  void _toggleInkFlyout() {
    _dockHideTimer?.cancel();
    setState(() {
      _showInkFlyout = !_showInkFlyout;
      if (_showInkFlyout) {
        _showEraserFlyout = false;
        _dockExpanded = true;
      }
    });
  }

  void _onEraserToolTapped() {
    _dockHideTimer?.cancel();
    if (vm.tool != CanvasTool.eraser) {
      vm.setTool(CanvasTool.eraser);
      setState(() {
        _showEraserFlyout = true;
        _showInkFlyout = false;
        _dockExpanded = true;
      });
    } else {
      setState(() {
        _showEraserFlyout = !_showEraserFlyout;
        if (_showEraserFlyout) {
          _showInkFlyout = false;
          _dockExpanded = true;
        }
      });
    }
  }

  void _onVmChanged() {
    final msg = vm.toastMessage;
    if (msg != null && mounted) {
      vm.clearToast();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 13.5)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  void dispose() {
    _dockHideTimer?.cancel();
    vm.removeListener(_onVmChanged);
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (vm.editingNote != null) {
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
    final ctrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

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

    if (!ctrl) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.keyV:
          vm.setTool(CanvasTool.panSelect);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyS:
          vm.setTool(CanvasTool.textSelect);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyP:
          vm.setTool(CanvasTool.pen);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyH:
          vm.setTool(CanvasTool.highlighter);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyE:
          vm.setTool(CanvasTool.eraser);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyL:
          vm.setTool(CanvasTool.lasso);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyN:
        case LogicalKeyboardKey.keyT:
        case LogicalKeyboardKey.keyM:
          vm.setTool(CanvasTool.placeNote);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.delete:
        case LogicalKeyboardKey.backspace:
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
          if (_showInkFlyout || _showEraserFlyout) {
            setState(() {
              _showInkFlyout = false;
              _showEraserFlyout = false;
            });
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
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: ColoredBox(
        color: PasteColors.desk,
        child: ListenableBuilder(
          listenable: vm,
          builder: (context, _) {
            return Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      _viewportSize = constraints.biggest;
                      if (!_initialized && _viewportSize.width > 0) {
                        _initialized = true;
                        final dpr = MediaQuery.devicePixelRatioOf(context);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) {
                            vm.initialize(_viewportSize, dpr);
                          }
                        });
                      }
                      return _buildUnifiedCanvasViewport();
                    },
                  ),
                ),
                if (vm.editingNote case final note?)
                  NoteEditorPanel(vm: vm, note: note),
              ],
            );
          },
        ),
      ),
    );
  }

  // ===========================================================================
  // Left-Docked Floating Auto-Hide Tool Palette + Ink Flyout + Bottom Zoom Pill
  // ===========================================================================

  IconData _activeToolIcon() => switch (vm.tool) {
    CanvasTool.panSelect => Icons.near_me_outlined,
    CanvasTool.textSelect => Icons.text_fields_rounded,
    CanvasTool.pen => Icons.edit_outlined,
    CanvasTool.highlighter => Icons.border_color_outlined,
    CanvasTool.eraser => Icons.auto_fix_normal_outlined,
    CanvasTool.lasso => Icons.gesture_rounded,
    CanvasTool.placeNote => Icons.edit_note_rounded,
  };

  List<Widget> _buildLeftFloatingDockLayers() {
    final visible = _dockExpanded || _dockPinned;

    return [
      // Collapsed sleek left-edge peek handle when auto-hidden
      if (!visible)
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: Align(
            alignment: Alignment.centerLeft,
            child: MouseRegion(
              onEnter: (_) => _openDock(),
              child: Tooltip(
                message: '工具栏',
                child: GestureDetector(
                  onTap: _openDock,
                  child: Container(
                    width: 30,
                    height: 82,
                    decoration: const BoxDecoration(
                      color: Color(0xF5FFFFFF),
                      borderRadius: BorderRadius.horizontal(
                        right: Radius.circular(14),
                      ),
                      border: Border(
                        top: BorderSide(color: PasteColors.border),
                        right: BorderSide(color: PasteColors.border),
                        bottom: BorderSide(color: PasteColors.border),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Color(0x1E0F172A),
                          blurRadius: 10,
                          offset: Offset(2, 2),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _activeToolIcon(),
                          size: 20,
                          color: PasteColors.accent,
                        ),
                        const SizedBox(height: 4),
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: PasteColors.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),

      // Expanded floating vertical tool palette docked on the left
      AnimatedPositioned(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        left: visible ? 12 : -84,
        top: 12,
        bottom: 12,
        child: Align(
          alignment: Alignment.centerLeft,
          child: MouseRegion(
            onEnter: (_) => _openDock(),
            onExit: (_) => _scheduleDockHide(),
            child: Container(
              width: 58,
              decoration: BoxDecoration(
                color: const Color(0xFAFFFFFF),
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: PasteColors.border),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x220F172A),
                    blurRadius: 18,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Pin / Auto-hide switch
                      _DockToolBtn(
                        icon: _dockPinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        iconSize: 19,
                        height: 34,
                        tooltip: _dockPinned ? '取消固定' : '固定',
                        active: _dockPinned,
                        onTap: _toggleDockPin,
                      ),
                      const _DockSep(),
                      _DockToolBtn(
                        icon: Icons.near_me_outlined,
                        tooltip: '选择 (V)',
                        active: vm.tool == CanvasTool.panSelect,
                        onTap: () => vm.setTool(CanvasTool.panSelect),
                      ),
                      _DockToolBtn(
                        icon: Icons.text_fields_rounded,
                        tooltip: '选文字 (S)',
                        active: vm.tool == CanvasTool.textSelect,
                        onTap: () => vm.setTool(CanvasTool.textSelect),
                      ),
                      const _DockSep(),
                      // Unified Pressure-Sensitive Ballpoint Pen
                      _DockToolBtn(
                        icon: Icons.edit_outlined,
                        tooltip: '画笔 (P)',
                        active: vm.tool == CanvasTool.pen,
                        onTap: () => vm.setTool(CanvasTool.pen),
                      ),
                      _DockToolBtn(
                        icon: Icons.border_color_outlined,
                        tooltip: '荧光笔 (H)',
                        active: vm.tool == CanvasTool.highlighter,
                        onTap: () => vm.setTool(CanvasTool.highlighter),
                      ),
                      // Dual-Mode Eraser (Partial Segment / Whole Stroke)
                      _DockToolBtn(
                        icon: Icons.auto_fix_normal_outlined,
                        tooltip: '橡皮擦 (E)',
                        active: vm.tool == CanvasTool.eraser,
                        onTap: _onEraserToolTapped,
                      ),
                      // Ink Lasso Selection & Drag
                      _DockToolBtn(
                        icon: Icons.gesture_rounded,
                        tooltip: '套索 (L)',
                        active: vm.tool == CanvasTool.lasso,
                        onTap: () => vm.setTool(CanvasTool.lasso),
                      ),
                      // Ink color & width flyout toggle button
                      Tooltip(
                        message: '颜色与粗细',
                        child: InkWell(
                          onTap: _toggleInkFlyout,
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            width: 46,
                            height: 42,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _showInkFlyout
                                  ? PasteColors.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Container(
                              width: 25,
                              height: 25,
                              decoration: BoxDecoration(
                                color: Color(vm.penColorArgb),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _showInkFlyout
                                      ? PasteColors.accent
                                      : Colors.white,
                                  width: 2.2,
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x300F172A),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const _DockSep(),
                      // Unified Transparent Note / Formula Block Tool
                      _DockToolBtn(
                        icon: Icons.edit_note_rounded,
                        tooltip: '笔记 (N)',
                        active: vm.tool == CanvasTool.placeNote,
                        onTap: () => vm.setTool(CanvasTool.placeNote),
                      ),
                      _DockToolBtn(
                        icon: Icons.image_outlined,
                        tooltip: '插入图片',
                        onTap: _pickAndInsertImage,
                      ),
                      _DockToolBtn(
                        icon: Icons.content_paste_rounded,
                        tooltip: '粘贴截图',
                        onTap: () => vm.pasteClipboardImage(_viewportSize),
                      ),
                      const _DockSep(),
                      _DockToolBtn(
                        icon: Icons.aspect_ratio_rounded,
                        tooltip: '画布尺寸',
                        onTap: _showCanvasSizeDialog,
                      ),
                      _DockToolBtn(
                        icon: Icons.code_rounded,
                        tooltip: 'Typst 宏',
                        onTap: _showPreambleDialog,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),

      // Adjacent Floating Ink Color / Width / Palm-Rejection Flyout
      if (_showInkFlyout && visible)
        Positioned(
          left: 78,
          top: 12,
          bottom: 12,
          child: Align(
            alignment: Alignment.centerLeft,
            child: MouseRegion(
              onEnter: (_) => _openDock(),
              onExit: (_) => _scheduleDockHide(),
              child: Container(
                width: 236,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: const Color(0xFCFFFFFF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: PasteColors.border),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x240F172A),
                      blurRadius: 20,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '墨迹颜色与笔触',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.ink,
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: () => setState(() => _showInkFlyout = false),
                          borderRadius: BorderRadius.circular(12),
                          child: const Padding(
                            padding: EdgeInsets.all(3),
                            child: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 9,
                      runSpacing: 9,
                      children: [
                        for (final (argb, name) in _inkPalette)
                          Tooltip(
                            message: name,
                            child: GestureDetector(
                              onTap: () => vm.setPenColor(argb),
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: Color(argb),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: vm.penColorArgb == argb
                                        ? PasteColors.accent
                                        : Colors.white,
                                    width: vm.penColorArgb == argb ? 2.8 : 1.5,
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x260F172A),
                                      blurRadius: 4,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text(
                          '笔触粗细',
                          style: TextStyle(
                            fontSize: 13,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${vm.penWidthPt.toStringAsFixed(1)} pt',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.ink,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: vm.penWidthPt.clamp(1.0, 8.0),
                      min: 1.0,
                      max: 8.0,
                      divisions: 14,
                      onChanged: vm.setPenWidth,
                    ),
                    const Divider(height: 10),
                    InkWell(
                      onTap: () => vm.setStylusOnlyInk(!vm.stylusOnlyInk),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(
                              vm.stylusOnlyInk
                                  ? Icons.draw_rounded
                                  : Icons.touch_app_outlined,
                              size: 19,
                              color: vm.stylusOnlyInk
                                  ? PasteColors.accent
                                  : PasteColors.inkMuted,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                '防手掌误触（仅笔书写）',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: PasteColors.ink,
                                ),
                              ),
                            ),
                            Switch(
                              value: vm.stylusOnlyInk,
                              onChanged: vm.setStylusOnlyInk,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

      // Adjacent Floating Dual-Mode Eraser Flyout (Partial vs Whole Stroke + Radius)
      if (_showEraserFlyout && visible)
        Positioned(
          left: 78,
          top: 12,
          bottom: 12,
          child: Align(
            alignment: Alignment.centerLeft,
            child: MouseRegion(
              onEnter: (_) => _openDock(),
              onExit: (_) => _scheduleDockHide(),
              child: Container(
                width: 256,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: const Color(0xFCFFFFFF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: PasteColors.border),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x240F172A),
                      blurRadius: 20,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '橡皮擦模式',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.ink,
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: () =>
                              setState(() => _showEraserFlyout = false),
                          borderRadius: BorderRadius.circular(12),
                          child: const Padding(
                            padding: EdgeInsets.all(3),
                            child: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<EraserMode>(
                      segments: const [
                        ButtonSegment(
                          value: EraserMode.partial,
                          label: Text(
                            '擦掉扫过部分',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                        ButtonSegment(
                          value: EraserMode.wholeStroke,
                          label: Text(
                            '擦掉整条轨迹',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                      selected: {vm.eraserMode},
                      onSelectionChanged: (s) => vm.setEraserMode(s.first),
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text(
                          '橡皮擦大小',
                          style: TextStyle(
                            fontSize: 13,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${vm.eraserRadiusPt.round()} pt',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.ink,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: vm.eraserRadiusPt.clamp(4.0, 32.0),
                      min: 4.0,
                      max: 32.0,
                      divisions: 14,
                      onChanged: vm.setEraserRadiusPt,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
  }

  Widget _buildFloatingBottomRightPill() {
    final totalPages = vm.layout.pages.length;
    final curPage =
        totalPages == 0 ? 0 : vm.currentVisiblePage(_viewportSize) + 1;

    return Positioned(
      right: 16,
      bottom: 14,
      child: MouseRegion(
        onEnter: (_) => setState(() => _bottomPillHovered = true),
        onExit: (_) => setState(() => _bottomPillHovered = false),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: _bottomPillHovered ? 1.0 : 0.84,
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: const Color(0xFAFFFFFF),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: PasteColors.border),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x1E0F172A),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (totalPages > 0) ...[
                  _PillIconBtn(
                    icon: Icons.chevron_left_rounded,
                    tooltip: '上一页',
                    onTap: curPage > 1
                        ? () => vm.jumpToPage(curPage - 2, _viewportSize)
                        : null,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '$curPage / $totalPages',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: PasteColors.ink,
                      ),
                    ),
                  ),
                  _PillIconBtn(
                    icon: Icons.chevron_right_rounded,
                    tooltip: '下一页',
                    onTap: curPage < totalPages
                        ? () => vm.jumpToPage(curPage, _viewportSize)
                        : null,
                  ),
                  const _ToolbarSep(),
                ],
                _PillIconBtn(
                  icon: Icons.remove_rounded,
                  tooltip: '缩小',
                  onTap: () => vm.zoomAt(
                    Offset(
                      _viewportSize.width * 0.5,
                      _viewportSize.height * 0.5,
                    ),
                    0.85,
                    _viewportSize,
                  ),
                ),
                SizedBox(
                  width: 50,
                  child: Text(
                    '${(vm.zoom * 100).round()}%',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: PasteColors.ink,
                    ),
                  ),
                ),
                _PillIconBtn(
                  icon: Icons.add_rounded,
                  tooltip: '放大',
                  onTap: () => vm.zoomAt(
                    Offset(
                      _viewportSize.width * 0.5,
                      _viewportSize.height * 0.5,
                    ),
                    1.18,
                    _viewportSize,
                  ),
                ),
                const _ToolbarSep(),
                _PillIconBtn(
                  icon: Icons.article_outlined,
                  label: '适配正文',
                  tooltip: '适配正文 (Ctrl+1)',
                  onTap: () => vm.fitPdfBody(_viewportSize),
                ),
                const SizedBox(width: 2),
                _PillIconBtn(
                  icon: Icons.fit_screen_outlined,
                  label: '适配画布',
                  tooltip: '适配画布 (Ctrl+0)',
                  onTap: () => vm.fitCanvas(_viewportSize),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // Unified Spatial Viewport + Deterministic Single-Pointer State Machine
  // ===========================================================================

  Widget _buildUnifiedCanvasViewport() {
    if (vm.isLoading) {
      return const Center(child: CircularProgressIndicator());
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
                      child: CustomPaint(
                        painter: SpatialPaperAndInkPainter(vm: vm),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: ActiveInkOverlayPainter(vm: vm),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Left-Docked Floating Auto-Hide Tool Palette + Ink Flyout
          ..._buildLeftFloatingDockLayers(),

          // Compact Floating Bottom-Right Page & Zoom Pill
          _buildFloatingBottomRightPill(),

          // Floating Selection Action Pill (Highlight / Derive Typst / Copy)
          if (vm.selectionDraft case final draft?)
            if (draft.rects.isNotEmpty) _buildSelectionActionPill(draft),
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
      CanvasTool.textSelect => SystemMouseCursors.text,
      CanvasTool.pen ||
      CanvasTool.highlighter ||
      CanvasTool.eraser => SystemMouseCursors.precise,
      CanvasTool.placeNote => SystemMouseCursors.click,
    };
  }

  void _handlePointerHover(PointerHoverEvent event) {
    // Left-edge hot-zone reveals the auto-hide floating dock when not actively dragging
    if (_dragKind == _ActiveDragKind.none &&
        event.localPosition.dx <= 22 &&
        !_dockExpanded) {
      _openDock();
    }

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
        } else {
          final edgeHit = vm.hitTestSheetEdge(world.dx, world.dy);
          if (edgeHit != null) {
            next = edgeHit.edge == SheetEdge.left || edgeHit.edge == SheetEdge.right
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
      final ctrl = HardwareKeyboard.instance.isControlPressed ||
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
    if (_showInkFlyout || _showEraserFlyout) {
      setState(() {
        _showInkFlyout = false;
        _showEraserFlyout = false;
      });
      if (!_dockPinned) _scheduleDockHide(delayMs: 600);
    }
    _lastPointerPos = event.localPosition;
    _dragKind = _ActiveDragKind.none;
    _dragEntityId = null;
    _dragSheetEdge = null;

    final isStylus = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    final isInkTool =
        vm.tool == CanvasTool.pen || vm.tool == CanvasTool.highlighter;
    final isMiddleOrSpace =
        _spacePressed ||
        (event.buttons & kMiddleMouseButton) != 0 ||
        (event.buttons & kSecondaryMouseButton) != 0;

    // 1. Stylus eraser tail or barrel button -> instant dual-mode erase
    if (event.kind == PointerDeviceKind.invertedStylus ||
        (isStylus && (event.buttons & kSecondaryStylusButton) != 0)) {
      _dragKind = _ActiveDragKind.eraseInk;
      vm.beginEraseGesture(event.localPosition);
      return;
    }

    // 2. Stylus-only palm rejection: finger pans, stylus inks
    if (vm.stylusOnlyInk && !isStylus && isInkTool) {
      _dragKind = _ActiveDragKind.panCanvas;
      setState(() {});
      return;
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
      _dragKind = _ActiveDragKind.selectText;
      vm.beginTextSelection(event.localPosition);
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
      vm.createNoteAtScreen(event.localPosition);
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
    final prev = _lastPointerPos;
    _lastPointerPos = event.localPosition;
    final screenDelta = prev != null ? event.localPosition - prev : Offset.zero;
    final worldDelta = Offset(screenDelta.dx / vm.zoom, screenDelta.dy / vm.zoom);

    switch (_dragKind) {
      case _ActiveDragKind.none:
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

  void _handlePointerUp(PointerEvent _) {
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
      case _ActiveDragKind.drawInk:
        vm.endStroke();
      case _ActiveDragKind.eraseInk:
        vm.finishEraseGesture();
      case _ActiveDragKind.drawLasso:
        vm.endLasso();
      case _ActiveDragKind.moveLassoStrokes:
        vm.commitSelectedStrokes();
      default:
        break;
    }
    setState(() {});
  }

  // ===========================================================================
  // Selection Action Pill & Custom Canvas Size Dialog
  // ===========================================================================

  Widget _buildSelectionActionPill(TextSelectionDraft draft) {
    final bbox = draft.boundingRect;
    final worldTop = vm.layout.pageLocalToWorld(
      draft.pageIndex,
      bbox.x + bbox.w * 0.5,
      bbox.y,
    );
    if (worldTop == null) return const SizedBox.shrink();
    final screen = vm.worldToScreen(worldTop.dx, worldTop.dy);
    final maxLeft = math.max(12.0, _viewportSize.width - 330.0);
    final maxTop = math.max(12.0, _viewportSize.height - 64.0);
    final left = (screen.dx - 155).clamp(12.0, maxLeft);
    final top = (screen.dy - 46).clamp(12.0, maxTop);

    return Positioned(
      left: left,
      top: top,
      child: Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        color: PasteColors.ink,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: () => vm.commitSelectionHighlight(),
                icon: const Icon(
                  Icons.highlight_rounded,
                  size: 15,
                  color: Color(0xFFFDE047),
                ),
                label: const Text(
                  '高亮',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              TextButton.icon(
                onPressed: () => vm.deriveFromSelectionInMargin(),
                icon: const Icon(
                  Icons.functions_rounded,
                  size: 15,
                  color: Color(0xFF93C5FD),
                ),
                label: const Text(
                  '旁侧 Typst 推导',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              IconButton(
                tooltip: '复制选中文本',
                icon: const Icon(
                  Icons.copy_rounded,
                  size: 15,
                  color: Colors.white70,
                ),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: draft.text));
                  vm.clearTextSelection();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickAndInsertImage() async {
    final file = await FilePicker.pickFile(type: FileType.image);
    final path = file?.path;
    if (path != null) {
      await vm.addImageFile(path, _viewportSize);
    }
  }

  Future<void> _showCanvasSizeDialog() async {
    var cfg = vm.canvas.sheetConfig;
    final wCtrl = TextEditingController(
      text: cfg.customWidthPt.round().toString(),
    );
    final hCtrl = TextEditingController(
      text: cfg.customHeightPt.round().toString(),
    );
    final lCtrl = TextEditingController(
      text: cfg.leftMarginPt.round().toString(),
    );
    final rCtrl = TextEditingController(
      text: cfg.rightMarginPt.round().toString(),
    );
    final tCtrl = TextEditingController(
      text: cfg.topMarginPt.round().toString(),
    );
    final bCtrl = TextEditingController(
      text: cfg.bottomMarginPt.round().toString(),
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          void apply(SheetConfig next) {
            setS(() => cfg = next);
            vm.updateSheetConfig(next);
          }

          return AlertDialog(
            title: const Text('自定义画布尺寸与纸面', style: TextStyle(fontSize: 15)),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 3 Sizing Modes
                    SegmentedButton<CanvasSizeMode>(
                      segments: [
                        for (final m in CanvasSizeMode.values)
                          ButtonSegment(
                            value: m,
                            label: Text(
                              m.label,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                      ],
                      selected: {cfg.sizeMode},
                      onSelectionChanged: (s) =>
                          apply(cfg.copyWith(sizeMode: s.first)),
                    ),
                    const SizedBox(height: 14),

                    if (cfg.sizeMode == CanvasSizeMode.customSize) ...[
                      const Text(
                        '常用尺寸预设（点击一键应用）',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: PasteColors.inkMuted,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final preset in CanvasPreset.builtins)
                            ChoiceChip(
                              label: Text(
                                preset.label,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              selected: cfg.presetName == preset.id,
                              onSelected: (_) {
                                wCtrl.text = preset.widthPt.round().toString();
                                hCtrl.text = preset.heightPt.round().toString();
                                apply(
                                  cfg.copyWith(
                                    sizeMode: CanvasSizeMode.customSize,
                                    presetName: preset.id,
                                    customWidthPt: preset.widthPt,
                                    customHeightPt: preset.heightPt,
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: wCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '画布总宽度 (pt)',
                                hintText: '300 – 12000',
                              ),
                              onChanged: (v) {
                                final parsed = double.tryParse(v);
                                if (parsed != null && parsed >= 300) {
                                  apply(
                                    cfg.copyWith(
                                      presetName: 'custom',
                                      customWidthPt: parsed.clamp(300, 12000),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: hCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '画布总高度 (pt)',
                                hintText: '300 – 12000',
                              ),
                              onChanged: (v) {
                                final parsed = double.tryParse(v);
                                if (parsed != null && parsed >= 300) {
                                  apply(
                                    cfg.copyWith(
                                      presetName: 'custom',
                                      customHeightPt: parsed.clamp(300, 12000),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Text(
                            'PDF 水平位置',
                            style: TextStyle(fontSize: 12),
                          ),
                          Expanded(
                            child: Slider(
                              value: cfg.pdfAnchorXRatio.clamp(0.0, 1.0),
                              min: 0.0,
                              max: 1.0,
                              onChanged: (v) =>
                                  apply(cfg.copyWith(pdfAnchorXRatio: v)),
                            ),
                          ),
                          Text(
                            cfg.pdfAnchorXRatio < 0.25
                                ? '偏左留右侧空间'
                                : cfg.pdfAnchorXRatio > 0.75
                                ? '偏右留左侧空间'
                                : '居中',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ] else if (cfg.sizeMode == CanvasSizeMode.margins) ...[
                      const Text(
                        '围绕每页 PDF 自由设定四周留白（也可在画布中直接拖拽纸张四边手柄实时缩放）：',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: PasteColors.inkMuted,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: lCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '左留白 (pt)',
                              ),
                              onChanged: (v) {
                                final n = double.tryParse(v);
                                if (n != null && n >= 0) {
                                  apply(
                                    cfg.copyWith(
                                      leftMarginPt: n.clamp(0, 5000),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: rCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '右留白 (pt)',
                              ),
                              onChanged: (v) {
                                final n = double.tryParse(v);
                                if (n != null && n >= 0) {
                                  apply(
                                    cfg.copyWith(
                                      rightMarginPt: n.clamp(0, 5000),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: tCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '上留白 (pt)',
                              ),
                              onChanged: (v) {
                                final n = double.tryParse(v);
                                if (n != null && n >= 0) {
                                  apply(
                                    cfg.copyWith(topMarginPt: n.clamp(0, 3000)),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: bCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '下留白 (pt)',
                              ),
                              onChanged: (v) {
                                final n = double.tryParse(v);
                                if (n != null && n >= 0) {
                                  apply(
                                    cfg.copyWith(
                                      bottomMarginPt: n.clamp(0, 3000),
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          '无边界自由画布模式：画布网格向四周无限延伸，可在论文周围任意远的距离摆放推导笔记、贴图与手写草稿，同时全部锚定至对应 PDF 页不漂移。',
                          style: TextStyle(
                            fontSize: 12,
                            color: PasteColors.inkMuted,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],

                    const Divider(height: 22),
                    const Text(
                      '背景底纹',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: PasteColors.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SegmentedButton<PaperBackground>(
                      segments: [
                        for (final p in PaperBackground.values)
                          ButtonSegment(
                            value: p,
                            label: Text(
                              p.label,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                      ],
                      selected: {cfg.bgPattern},
                      onSelectionChanged: (s) =>
                          apply(cfg.copyWith(bgPattern: s.first)),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  vm.fitCanvas(_viewportSize);
                  Navigator.pop(ctx);
                },
                child: const Text('适配并关闭'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('确定'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showPreambleDialog() async {
    final ctrl = TextEditingController(text: vm.canvas.preamble);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('文档级 Typst 公共宏 (Preamble)', style: TextStyle(fontSize: 16)),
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

class _DockToolBtn extends StatelessWidget {
  const _DockToolBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.iconSize = 22,
    this.height = 42,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final double iconSize;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      preferBelow: false,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 46,
          height: height,
          margin: const EdgeInsets.symmetric(vertical: 1.5),
          decoration: BoxDecoration(
            color: active ? PasteColors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            icon,
            size: iconSize,
            color: onTap == null
                ? const Color(0xFFCBD5E1)
                : active
                ? PasteColors.accent
                : PasteColors.ink,
          ),
        ),
      ),
    );
  }
}

class _DockSep extends StatelessWidget {
  const _DockSep();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 30,
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 5),
      color: PasteColors.border,
    );
  }
}

class _PillIconBtn extends StatelessWidget {
  const _PillIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.label,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: label != null ? 7 : 5,
            vertical: 5,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 19,
                color: onTap == null
                    ? const Color(0xFFCBD5E1)
                    : PasteColors.ink,
              ),
              if (label != null) ...[
                const SizedBox(width: 4),
                Text(
                  label!,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: PasteColors.ink,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolbarSep extends StatelessWidget {
  const _ToolbarSep();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 18,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: PasteColors.border,
    );
  }
}
