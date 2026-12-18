import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'canvas_painters.dart';

String _toolHint(BuildContext context, String label, CanvasTool tool) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.windows ||
      TargetPlatform.linux ||
      TargetPlatform.macOS => '$label (${tool.shortcut.keyLabel})',
      _ => label,
    };

/// An icon tab shows the active tool group even when a variant is selected.
class InkTab extends StatelessWidget {
  const InkTab({
    super.key,
    required this.tooltip,
    required this.selected,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final bool selected;
  final Widget icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Semantics(
      selected: selected,
      button: true,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 50,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: selected
                      ? PasteColors.searchFocus
                      : PasteColors.border,
                  width: selected ? 2.5 : 1,
                ),
              ),
            ),
            child: IconTheme(
              data: IconThemeData(
                color: selected ? PasteColors.ink : const Color(0xFF616166),
                size: 23,
              ),
              child: icon,
            ),
          ),
        ),
      ),
    ),
  );
}

class InkToolPanel extends StatelessWidget {
  const InkToolPanel({super.key, required this.vm});
  final CanvasViewModel vm;

  @override
  Widget build(BuildContext context) {
    final tool = vm.tool;
    final highlighter = tool == CanvasTool.highlighter;
    final pen = tool == CanvasTool.pen || highlighter;
    final text = tool == CanvasTool.placeNote || tool == CanvasTool.textSelect;
    InkTab tab(CanvasTool primary, String name, {bool? selected}) => InkTab(
      tooltip: _toolHint(context, name, primary),
      selected: selected ?? tool == primary,
      icon: InkToolIcon(tool: primary, shape: vm.shape),
      onTap: () => vm.setTool(primary),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            tab(CanvasTool.pen, '画笔', selected: pen),
            tab(CanvasTool.lasso, '套索'),
            tab(CanvasTool.eraser, '橡皮擦'),
            tab(CanvasTool.shape, '形状'),
            tab(CanvasTool.placeNote, '文字', selected: text),
            tab(CanvasTool.panSelect, '移动与选择'),
          ],
        ),
        if (tool != CanvasTool.panSelect)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pen) ...[_StrokePreview(vm: vm), const SizedBox(height: 6)],
                if (pen || tool == CanvasTool.shape)
                  _WidthSlider(
                    label: '笔宽',
                    value: vm.penWidthPt,
                    min: highlighter ? 12 : 1,
                    max: highlighter ? 40 : 8,
                    onChanged: vm.setPenWidth,
                  ),
                if (pen)
                  Row(
                    children: [
                      _Option(
                        '钢笔',
                        const Icon(Icons.edit_rounded),
                        !highlighter,
                        () => vm.setTool(CanvasTool.pen),
                        tool: CanvasTool.pen,
                      ),
                      _Option(
                        '荧光笔',
                        const Icon(Icons.border_color_rounded),
                        highlighter,
                        () => vm.setTool(CanvasTool.highlighter),
                        tool: CanvasTool.highlighter,
                      ),
                      if (!highlighter)
                        _Option(
                          '压感',
                          const Icon(Icons.line_weight_rounded),
                          vm.pressureEnabled,
                          () => vm.setPressureEnabled(!vm.pressureEnabled),
                        ),
                    ],
                  ),
                if (tool == CanvasTool.eraser) EraserControls(vm: vm),
                if (tool == CanvasTool.lasso)
                  Row(
                    children: [
                      _Option(
                        '自由套索',
                        const InkToolIcon(tool: CanvasTool.lasso),
                        !vm.rectangularLasso,
                        () => vm.setRectangularLasso(false),
                      ),
                      _Option(
                        '矩形框选',
                        const Icon(Icons.crop_free_rounded),
                        vm.rectangularLasso,
                        () => vm.setRectangularLasso(true),
                      ),
                    ],
                  ),
                if (tool == CanvasTool.shape)
                  Row(
                    children: [
                      for (final shape in InkShape.values)
                        _Option(
                          switch (shape) {
                            InkShape.line => '直线',
                            InkShape.rectangle => '矩形',
                            InkShape.ellipse => '椭圆',
                          },
                          InkToolIcon(tool: CanvasTool.shape, shape: shape),
                          vm.shape == shape,
                          () => vm.setShape(shape),
                        ),
                    ],
                  ),
                if (text)
                  Row(
                    children: [
                      _Option(
                        '添加笔记',
                        const Icon(Icons.edit_note_rounded),
                        tool == CanvasTool.placeNote,
                        () => vm.setTool(CanvasTool.placeNote),
                        tool: CanvasTool.placeNote,
                      ),
                      if (vm.currentPageHasPdf)
                        _Option(
                          '选取文字',
                          const Icon(Icons.text_fields_rounded),
                          tool == CanvasTool.textSelect,
                          () => vm.setTool(CanvasTool.textSelect),
                          tool: CanvasTool.textSelect,
                        ),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Option extends StatelessWidget {
  const _Option(this.label, this.icon, this.selected, this.onTap, {this.tool});

  final CanvasTool? tool;
  final String label;
  final Widget icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? PasteColors.ink : const Color(0xFF616166);
    final option = Semantics(
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: selected ? PasteColors.sidebar : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(9),
            child: SizedBox(
              height: 42,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconTheme(
                        data: IconThemeData(size: 18, color: color),
                        child: icon,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: color,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final shortcut = tool;
    if (shortcut == null) return Expanded(child: option);
    final hint = _toolHint(context, label, shortcut);
    return Expanded(
      child: hint == label ? option : Tooltip(message: hint, child: option),
    );
  }
}

class EraserControls extends StatelessWidget {
  const EraserControls({super.key, required this.vm});
  final CanvasViewModel vm;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _WidthSlider(
        label: '橡皮半径',
        value: vm.eraserRadiusPt,
        min: 4,
        max: 32,
        onChanged: vm.setEraserRadiusPt,
      ),
      Row(
        children: [
          _Option(
            '局部擦除',
            const InkToolIcon(tool: CanvasTool.eraser),
            vm.eraserMode == EraserMode.partial,
            () => vm.setEraserMode(EraserMode.partial),
          ),
          _Option(
            '整笔擦除',
            const Icon(Icons.gesture_rounded),
            vm.eraserMode == EraserMode.wholeStroke,
            () => vm.setEraserMode(EraserMode.wholeStroke),
          ),
        ],
      ),
    ],
  );
}

class _WidthSlider extends StatelessWidget {
  const _WidthSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final double value, min, max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(label, style: const TextStyle(fontSize: 13, color: PasteColors.ink)),
      Expanded(
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          activeColor: PasteColors.ink,
          inactiveColor: PasteColors.border,
          onChanged: onChanged,
        ),
      ),
      SizedBox(
        width: 50,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            '${value.toStringAsFixed(1)} pt',
            style: const TextStyle(
              fontSize: 13,
              color: PasteColors.ink,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    ],
  );
}

class _StrokePreview extends StatelessWidget {
  const _StrokePreview({required this.vm});
  final CanvasViewModel vm;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(9),
    child: CustomPaint(
      size: const Size(double.infinity, 58),
      painter: _PreviewPainter(
        vm.strokeTool,
        Color(vm.penColorArgb),
        vm.penWidthPt,
      ),
    ),
  );
}

class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.tool, this.color, this.width);
  final StrokeTool tool;
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final light = color.computeLuminance() > 0.75;
    final background = Paint()
      ..color = light ? PasteColors.inkMuted : PasteColors.toolbarBg;
    canvas.drawRect(Offset.zero & size, background);
    final grid = Paint()..color = light ? Colors.white24 : PasteColors.border;
    for (double x = 7; x < size.width; x += 12) {
      for (double y = 5; y < size.height; y += 12) {
        canvas.drawCircle(Offset(x, y), 0.85, grid);
      }
    }
    final highlight = tool == StrokeTool.highlighter;
    final inset = highlight ? 25.0 : 15.0;
    drawVectorStroke(
      canvas: canvas,
      origin: Offset.zero,
      points: List.generate(81, (i) {
        final t = i / 80;
        return StrokePoint(
          x: inset + (size.width - 2 * inset) * t,
          y: size.height / 2 - (highlight ? 5 : 12) * math.sin(2 * math.pi * t),
          pressure: 0.52 + 0.47 * math.sin(3 * math.pi * t),
        );
      }),
      tool: tool,
      color: highlight ? color.withValues(alpha: 0.34) : color,
      baseWidthPt: width,
    );
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.tool != tool || old.color != color || old.width != width;
}

/// Keep the same silhouette in the top toolbar and in each tool tab.
class InkToolIcon extends StatelessWidget {
  const InkToolIcon({
    super.key,
    required this.tool,
    this.shape = InkShape.line,
    this.color,
  });
  final CanvasTool tool;
  final InkShape shape;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final size = theme.size ?? 22;
    final icon = switch (tool) {
      CanvasTool.pen => Icons.edit_rounded,
      CanvasTool.highlighter => Icons.border_color_rounded,
      CanvasTool.placeNote => Icons.title_rounded,
      CanvasTool.textSelect => Icons.text_fields_rounded,
      CanvasTool.panSelect => Icons.pan_tool_outlined,
      _ => null,
    };
    if (icon != null) return Icon(icon, color: color);
    return CustomPaint(
      size: Size.square(size),
      painter: _GlyphPainter(
        tool,
        shape,
        color ?? theme.color ?? PasteColors.ink,
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.tool, this.shape, this.color);
  final CanvasTool tool;
  final InkShape shape;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (tool == CanvasTool.eraser) {
      final edge = Path()
        ..moveTo(3, 14)
        ..lineTo(13.5, 3.5)
        ..lineTo(21, 11)
        ..lineTo(12, 20)
        ..lineTo(9, 20)
        ..close();
      canvas.drawPath(edge, pen);
      canvas.drawLine(const Offset(8, 9), const Offset(15.5, 16.5), pen);
      canvas.drawLine(const Offset(10, 20), const Offset(21, 20), pen);
    } else if (tool == CanvasTool.lasso) {
      final loop = Path()
        ..moveTo(3, 14)
        ..cubicTo(3, 9, 12, 4, 16, 4)
        ..cubicTo(21, 4, 23, 16, 16, 18)
        ..cubicTo(10, 20, 3, 19, 3, 14)
        ..close();
      for (final metric in loop.computeMetrics()) {
        final step = metric.length / 10;
        for (var i = 0; i < 10; i++) {
          canvas.drawPath(metric.extractPath(i * step, (i + 0.42) * step), pen);
        }
      }
    } else {
      const rect = Rect.fromLTWH(3, 5, 18, 14);
      switch (shape) {
        case InkShape.line:
          canvas.drawLine(const Offset(4, 20), const Offset(20, 4), pen);
        case InkShape.rectangle:
          canvas.drawRect(rect, pen);
        case InkShape.ellipse:
          canvas.drawOval(rect, pen);
      }
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.tool != tool || old.shape != shape || old.color != color;
}
