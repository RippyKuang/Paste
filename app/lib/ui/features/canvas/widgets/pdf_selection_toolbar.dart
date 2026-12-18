import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/translation.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'translation_card.dart';

/// Place actions by the last visible line, or next to the whole selection
/// when the translation card is open.
class PdfSelectionToolbar extends StatefulWidget {
  const PdfSelectionToolbar({
    super.key,
    required this.vm,
    required this.viewportSize,
  });

  final CanvasViewModel vm;
  final Size viewportSize;

  @override
  State<PdfSelectionToolbar> createState() => _PdfSelectionToolbarState();
}

class _PdfSelectionToolbarState extends State<PdfSelectionToolbar> {
  final _menu = MenuController();
  bool _collapsed = false;
  CanvasViewModel get vm => widget.vm;
  Size get viewportSize => widget.viewportSize;
  static const _purple = Color(0xFF725DAD);
  static const _colors = {
    '黄色': HighlightModel.defaultColor,
    '绿色': 0x6600E676,
    '蓝色': 0x6600B7FF,
    '粉色': 0x66FF5599,
    '紫色': 0x66A469FF,
  };

  @override
  Widget build(BuildContext context) {
    final highlight = vm.selectedHighlight;
    final selection = vm.selectionDraft;
    final page = highlight?.pageIndex ?? selection?.pageIndex;
    final lines = highlight?.rects ?? selection?.rects;
    if (page == null || lines == null || lines.isEmpty) {
      return const SizedBox.shrink();
    }
    final origin = vm.layout.pages[page].pdfWorldRect;
    final viewport = Offset.zero & viewportSize;
    final visible = lines
        .map(
          (r) => Rect.fromPoints(
            vm.worldToScreen(origin.x + r.x, origin.y + r.y),
            vm.worldToScreen(origin.x + r.maxX, origin.y + r.maxY),
          ),
        )
        .where((r) => r.overlaps(viewport))
        .toList();
    if (visible.isEmpty) return const SizedBox.shrink();

    final translate =
        viewportSize.height >= 112 &&
        selection != null &&
        selection.text.isNotEmpty &&
        vm.translator.value != TranslationMode.disabled;
    const gap = 7.0;
    const height = 46.0;
    final width = math.min(
      highlight != null
          ? 146.0
          : translate && _collapsed
          ? 168.0
          : 128.0,
      math.max(0.0, viewportSize.width - 2 * gap),
    );
    final last = visible.last;
    final left = (last.right - width * .75).clamp(
      gap,
      math.max(gap, viewportSize.width - gap - width),
    );
    final above = visible.first.top - height - gap;
    final below = last.bottom + gap;
    final maxTop = math.max(gap, viewportSize.height - height - gap);
    final top = (below > maxTop && above >= gap ? above : below).clamp(
      gap,
      maxTop,
    );
    final hasNote =
        highlight?.linkedNoteId != null &&
        vm.canvas.notes.any((n) => n.id == highlight?.linkedNoteId);

    Widget action(String tooltip, IconData icon, VoidCallback onTap) =>
        Expanded(
          child: Tooltip(
            message: tooltip,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(12),
              child: Center(child: Icon(icon, size: 21, color: _purple)),
            ),
          ),
        );
    const divider = VerticalDivider(
      width: 1,
      thickness: 1,
      indent: 4,
      endIndent: 4,
      color: PasteColors.border,
    );
    final actions = SizedBox(
      width: width,
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (highlight != null) ...[
              _colorPicker(highlight.colorArgb),
              divider,
            ],
            action(
              hasNote ? '打开旁注' : '添加旁注',
              Icons.sms_outlined,
              vm.deriveFromSelectionInMargin,
            ),
            if (highlight == null) ...[
              action(
                '高亮',
                Icons.border_color_outlined,
                vm.commitSelectionHighlight,
              ),
              divider,
              action('复制选中文本', Icons.copy_rounded, () {
                Clipboard.setData(ClipboardData(text: selection!.text));
                vm.clearTextSelection();
              }),
              if (translate && _collapsed)
                action(
                  '显示翻译',
                  Icons.translate_rounded,
                  () => setState(() => _collapsed = false),
                ),
            ] else ...[
              divider,
              action(
                '删除高亮',
                Icons.delete_outline_rounded,
                () => vm.deleteHighlight(highlight.id),
              ),
            ],
          ],
        ),
      ),
    );
    if (translate && !_collapsed) {
      return TranslationCard(
        key: ValueKey((selection, vm.translator.value)),
        translator: vm.translator,
        text: selection.text,
        page: Rect.fromPoints(
          vm.worldToScreen(origin.x, origin.y),
          vm.worldToScreen(origin.maxX, origin.maxY),
        ),
        bounds: visible.reduce((a, b) => a.expandToInclude(b)),
        lastLine: last,
        actions: actions,
        onCollapse: () => setState(() => _collapsed = true),
      );
    }
    return Positioned(
      top: top,
      left: left.toDouble(),
      child: Material(
        color: PasteColors.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: const Color(0x55201939),
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFFC9C7D0)),
        ),
        child: actions,
      ),
    );
  }

  Widget _colorPicker(int color) {
    Widget dot(int argb, {bool selected = false}) => Container(
      width: 21,
      height: 21,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Color.alphaBlend(
          Color(argb).withValues(alpha: .4),
          Colors.white,
        ),
        border: Border.all(color: const Color(0x40000000)),
      ),
      child: selected
          ? const Icon(Icons.check_rounded, color: _purple, size: 16)
          : null,
    );

    return Expanded(
      child: MenuAnchor(
        controller: _menu,
        consumeOutsideTap: true,
        style: const MenuStyle(
          backgroundColor: WidgetStatePropertyAll(PasteColors.surface),
          padding: WidgetStatePropertyAll(EdgeInsets.all(4)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(16)),
              side: BorderSide(color: PasteColors.border),
            ),
          ),
        ),
        menuChildren: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in _colors.entries)
                Tooltip(
                  message: entry.key,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      _menu.close();
                      vm.recolorHighlight(entry.value);
                    },
                    child: SizedBox.square(
                      dimension: 40,
                      child: Center(
                        child: dot(entry.value, selected: color == entry.value),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
        builder: (context, controller, _) => Tooltip(
          message: '高亮颜色',
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  dot(color),
                  const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 17,
                    color: _purple,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
