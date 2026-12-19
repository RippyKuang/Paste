import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../view_models/canvas_view_model.dart';
import 'note_text_controller.dart';

const _purple = Color(0xff725dad);
const _outline = Color(0xffc9c7d0);
const _red = Color(0xffb43c49);

/// A paper-anchored text box. Only the outline and its controls have a surface.
/// All gesture targets are in logical pixels, independent of canvas zoom.
class InlineNoteEditor extends StatefulWidget {
  const InlineNoteEditor({
    super.key,
    required this.note,
    required this.vm,
    required this.focusNode,
    required this.viewportSize,
    required this.onDone,
  });

  final NoteBlockModel note;
  final CanvasViewModel vm;
  final FocusNode focusNode;
  final Size viewportSize;
  final VoidCallback onDone;

  @override
  State<InlineNoteEditor> createState() => _InlineNoteEditorState();
}

class _InlineNoteEditorState extends State<InlineNoteEditor> {
  static const _grip = 24.0;
  static const _barHeight = 38.0;
  CanvasViewModel get vm => widget.vm;
  NoteBlockModel get note => widget.note;
  NoteTextController? _text;
  bool _typed = false;
  final _box = GlobalKey();

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(InlineNoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind(resized: oldWidget.viewportSize != widget.viewportSize);
  }

  void _bind({bool resized = false}) {
    if (vm.editingNoteId != note.id) return;
    final opening = _text == null;
    if (opening) {
      _text = NoteTextController(vm, note);
    } else {
      _text!.update(note);
    }
    if (opening || resized) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || vm.editingNoteId != note.id) return;
        if (opening) widget.focusNode.requestFocus();
        _reveal();
      });
    }
  }

  // Bring a margin annotation into view and keep the keyboard clear of it.
  // No page or anchor coordinates change when the viewport shrinks.
  void _reveal() {
    final size = widget.viewportSize;
    final r = vm.noteWorldRect(note);
    if (r == null || size.isEmpty) return;
    final origin = vm.worldToScreen(r.x, r.y);
    final fit = (size.width - 32) / r.w;
    final zoom = math.min(fit, vm.zoom < .85 ? 1.1 : vm.zoom);
    if (zoom > 0) vm.zoomAt(origin, zoom / vm.zoom, size);
    final x = origin.dx.clamp(
      16.0,
      math.max(16.0, size.width - 16 - r.w * vm.zoom),
    );
    final top = size.height > 120 ? 56.0 : 8.0;
    final y = origin.dy.clamp(
      top,
      math.max(top, size.height - 16 - math.max(48, r.h * vm.zoom)),
    );
    vm.panBy(Offset(x.toDouble(), y.toDouble()) - origin, size);
  }

  void _followTyping() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.focusNode.hasFocus) return;
      final r = vm.noteWorldRect(note);
      final height = _box.currentContext?.size?.height;
      if (r == null || height == null) return;
      final top = vm.worldToScreen(r.x, r.y).dy;
      final size = widget.viewportSize;
      final dy =
          top.clamp(56.0, math.max(56.0, size.height - height - 12)) - top;
      if (dy.abs() > .5) vm.panBy(Offset(0, dy), size);
    });
  }

  @override
  void dispose() {
    _text?.dispose();
    super.dispose();
  }

  void _edit() => vm.selectNote(note.id, openEditor: true);

  Widget _dragTarget(Widget child, {Alignment? handle, VoidCallback? onTap}) {
    final cursor = switch (handle) {
      null => onTap == null ? SystemMouseCursors.move : SystemMouseCursors.text,
      Alignment.topCenter ||
      Alignment.bottomCenter => SystemMouseCursors.resizeUpDown,
      Alignment.centerLeft ||
      Alignment.centerRight => SystemMouseCursors.resizeLeftRight,
      Alignment.topLeft ||
      Alignment.bottomRight => SystemMouseCursors.resizeUpLeftDownRight,
      _ => SystemMouseCursors.resizeUpRightDownLeft,
    };
    void finish() => vm.commitNoteAnchor(note.id);
    return MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTap: onTap,
        onPanUpdate: (event) {
          final delta = event.delta / vm.zoom;
          if (handle == null) {
            vm.moveNoteLocally(note.id, delta);
          } else {
            vm.resizeNoteLocally(
              note.id,
              handle,
              delta,
              frameHeightPt: _box.currentContext!.size!.height / vm.zoom,
            );
          }
        },
        onPanEnd: (_) => finish(),
        onPanCancel: finish,
        child: child,
      ),
    );
  }

  Widget _handle(Alignment alignment) => Positioned.fill(
    child: Padding(
      padding: EdgeInsets.all(alignment.x * alignment.y == 0 ? 0 : 4),
      child: Align(
        alignment: alignment,
        child: _dragTarget(
          SizedBox.square(
            key: ValueKey('note-handle-$alignment'),
            dimension: _grip,
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: _purple, width: 1.5),
                ),
                child: const SizedBox.square(dimension: 9),
              ),
            ),
          ),
          handle: alignment,
        ),
      ),
    ),
  );

  Widget _field() {
    final size = math.max(12.0, 11.5 * vm.zoom);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        final keys = HardwareKeyboard.instance;
        if (event.logicalKey == LogicalKeyboardKey.tab &&
            (event is KeyDownEvent || event is KeyRepeatEvent) &&
            !keys.isControlPressed &&
            !keys.isMetaPressed &&
            !keys.isAltPressed) {
          final controller = _text!;
          if (!controller.value.composing.isCollapsed) {
            // Leave candidate selection to the IME without traversing focus.
            return KeyEventResult.skipRemainingHandlers;
          }
          final next = controller.indented(outdent: keys.isShiftPressed);
          if (next != controller.value) {
            // Use the same undo, onChanged and caret handling as normal typing.
            final editor = widget.focusNode.context
                ?.findAncestorStateOfType<EditableTextState>();
            if (editor == null) return KeyEventResult.ignored;
            editor.userUpdateTextEditingValue(
              next,
              SelectionChangedCause.keyboard,
            );
          }
          return KeyEventResult.handled;
        }
        // Immediately after insertion Ctrl+Z still means undo insertion.
        // Once typing starts the field's native undo manager takes precedence.
        if (!_typed &&
            event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyZ &&
            (keys.isControlPressed || keys.isMetaPressed) &&
            !keys.isShiftPressed) {
          vm.undo();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: TextField(
        key: ValueKey(note.id),
        controller: _text,
        focusNode: widget.focusNode,
        maxLines: null,
        // The default fixed strut clips tall expressions and headings.
        strutStyle: StrutStyle.disabled,
        textAlignVertical: TextAlignVertical.top,
        cursorColor: _purple,
        style: TextStyle(
          fontFamily: 'Liberation Serif',
          fontFamilyFallback: const ['Noto Serif CJK SC', 'serif'],
          fontSize: size,
          letterSpacing: 0,
          height: 1.35,
          color: const Color(0xff1e293b),
        ),
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          contentPadding: EdgeInsets.all(math.max(9, 8 * vm.zoom)),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          hintText: '输入文字或公式…',
          hintStyle: TextStyle(fontSize: size, color: const Color(0xff908c9b)),
        ),
        onChanged: (value) {
          _typed = true;
          vm.updateEditingNoteContent(note.id, value);
          _followTyping();
        },
      ),
    );
  }

  Widget _frame(double height, double limit) {
    final editing = _text != null;
    final minH = math.min(limit, math.max(40.0, height));
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.all(_grip / 2),
          child: ConstrainedBox(
            key: _box,
            constraints: BoxConstraints(minHeight: minH, maxHeight: limit),
            child: DecoratedBox(
              key: const ValueKey('note-outline'),
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border.all(color: _purple, width: 1.3),
                borderRadius: BorderRadius.circular(15),
              ),
              child: editing
                  ? _field()
                  : _dragTarget(
                      SizedBox(width: double.infinity, height: height),
                      onTap: _edit,
                    ),
            ),
          ),
        ),
        for (final top in [true, false]) ...[
          Positioned(
            top: top ? 6 : null,
            bottom: top ? null : 6,
            left: 12,
            right: 12,
            height: 12,
            child: _dragTarget(const SizedBox.expand()),
          ),
          Positioned(
            left: top ? 6 : null,
            right: top ? null : 6,
            top: 12,
            bottom: 12,
            width: 12,
            child: _dragTarget(const SizedBox.expand()),
          ),
        ],
        for (final alignment in [
          Alignment.topLeft,
          Alignment.topCenter,
          Alignment.topRight,
          Alignment.centerLeft,
          Alignment.centerRight,
          Alignment.bottomLeft,
          Alignment.bottomCenter,
          Alignment.bottomRight,
        ])
          _handle(alignment),
      ],
    );
  }

  Widget _tools() {
    final editing = _text != null;
    final diagnostics = vm.renderResultForNote(note.id)?.diagnostics;
    return Material(
      color: Colors.white,
      elevation: 3,
      shadowColor: const Color(0x501f172e),
      shape: const StadiumBorder(side: BorderSide(color: _outline)),
      child: SizedBox(
        height: _barHeight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _dragTarget(
              const Tooltip(
                message: '移动笔记块',
                child: SizedBox.square(
                  dimension: 36,
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    size: 18,
                    color: _purple,
                  ),
                ),
              ),
            ),
            for (final format in [NoteFormat.markdown, NoteFormat.typst])
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () {
                  vm.updateNoteFormat(note.id, format);
                  if (editing) widget.focusNode.requestFocus();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: note.format == format
                        ? const Color(0xfff0ecfa)
                        : null,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    format.label,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: note.format == format
                          ? _purple
                          : const Color(0xff625e69),
                    ),
                  ),
                ),
              ),
            if (diagnostics != null && diagnostics.isNotEmpty)
              Tooltip(
                triggerMode: TooltipTriggerMode.tap,
                message: diagnostics
                    .map(
                      (d) => d.line == null
                          ? d.message
                          : '第 ${d.line} 行 · ${d.message}',
                    )
                    .join('\n'),
                child: const Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: _red,
                ),
              ),
            const VerticalDivider(
              width: 12,
              indent: 9,
              endIndent: 9,
              color: _outline,
            ),
            IconButton(
              tooltip: '删除笔记块',
              icon: const Icon(
                Icons.delete_outline_rounded,
                color: _red,
                size: 18,
              ),
              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
              onPressed: () => vm.deleteNote(note.id),
            ),
            IconButton(
              tooltip: editing ? '完成编辑' : '编辑笔记块',
              icon: Icon(
                editing ? Icons.check_rounded : Icons.edit_outlined,
                color: _purple,
                size: 19,
              ),
              constraints: const BoxConstraints.tightFor(width: 36, height: 34),
              onPressed: editing ? widget.onDone : _edit,
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vm.viewportRepaint,
    builder: (context, _) {
      final world = vm.noteWorldRect(note);
      if (world == null) return const SizedBox.shrink();
      final rect =
          vm.worldToScreen(world.x, world.y) &
          Size(world.w * vm.zoom, world.h * vm.zoom);
      final bounds = vm.layout.localBounds(note.pageIndex);
      final available = bounds == null
          ? double.infinity
          : math.max(0.0, (bounds.bottom - note.anchor.yPt) * vm.zoom);
      final size = widget.viewportSize;
      final limit = _text == null
          ? available
          : math.min(available, math.max(40.0, size.height - 72));
      final toolsWidth = math.min(284.0, math.max(0.0, size.width - 12));
      final left = rect.left.clamp(
        6.0,
        math.max(6.0, size.width - toolsWidth - 6),
      );
      final y = rect.top > _barHeight + 14
          ? rect.top - _barHeight - 10
          : rect.bottom + 10;
      return TextFieldTapRegion(
        child: Stack(
          children: [
            Positioned(
              top: rect.top - _grip / 2,
              left: rect.left - _grip / 2,
              width: rect.width + _grip,
              child: _frame(rect.height, limit),
            ),
            if (rect.overlaps(Offset.zero & size))
              Positioned(
                left: left.toDouble(),
                top: y.clamp(4.0, math.max(4.0, size.height - _barHeight - 4)),
                width: toolsWidth,
                height: _barHeight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: _tools(),
                ),
              ),
          ],
        ),
      );
    },
  );
}
