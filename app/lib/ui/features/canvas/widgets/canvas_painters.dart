import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';

/// Unified pure-GPU world-space painter rendering ALL spatial layers cleanly
/// without any `MaskFilter.blur` or huge scaled `Positioned` widget layers:
/// 1. Custom / Preset / Infinite canvas sheet + viewport-clipped adaptive grid
/// 2. Embedded PDF pages (permanent base texture + crisp high-zoom sub-tile)
/// 3. PDF text highlights & live selection
/// 4. Spatial anchor Bezier callout connectors
/// 5. Visual Image blocks (`ui.Image` + selection / resize / delete handles)
/// 6. Typst & Markdown note blocks (`ui.Image` when not editing)
/// 7. Committed pressure-sensitive vector ink strokes (on top of everything!)
class SpatialPaperAndInkPainter extends CustomPainter {
  SpatialPaperAndInkPainter({required this.vm})
    : super(repaint: vm.viewportRepaint);

  final CanvasViewModel vm;

  @override
  void paint(Canvas canvas, Size size) {
    // Hard screen-space clip prevents GPU overdraw / huge FBO allocations at 600% zoom
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final isInfinite =
        vm.canvas.sheetConfig.sizeMode == CanvasSizeMode.infinite;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = isInfinite ? const Color(0xFFFAF9F6) : PasteColors.desk,
    );

    canvas.translate(vm.pan.dx, vm.pan.dy);
    canvas.scale(vm.zoom, vm.zoom);

    final viewWorld = Rect.fromLTRB(
      -vm.pan.dx / vm.zoom - 80 / vm.zoom,
      -vm.pan.dy / vm.zoom - 80 / vm.zoom,
      (size.width - vm.pan.dx) / vm.zoom + 80 / vm.zoom,
      (size.height - vm.pan.dy) / vm.zoom + 80 / vm.zoom,
    );

    final invZoom = 1.0 / vm.zoom;
    final sheetShadowPaint = Paint()..color = const Color(0x160F172A);
    final sheetBgPaint = Paint()..color = const Color(0xFFFCFBF9);
    final sheetBorderPaint = Paint()
      ..color = const Color(0xFFCBD5E1)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * invZoom;

    final pdfPaperPaint = Paint()..color = Colors.white;
    final pdfShadowPaint = Paint()..color = const Color(0x180F172A);
    final pdfBorderPaint = Paint()
      ..color = const Color(0xFFD5D9E0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9 * invZoom;

    if (isInfinite) {
      _drawPaperPattern(
        canvas,
        Rect.zero,
        viewWorld,
        vm.canvas.sheetConfig.bgPattern,
        vm.zoom,
      );
    }

    // 1 & 2. Canvas sheets & PDF pages
    for (final page in vm.layout.pagesBetween(
      viewWorld.top,
      viewWorld.bottom,
    )) {
      final sheetRect = page.sheetWorldRect.toUiRect();
      final pdfRect = page.pdfWorldRect.toUiRect();

      if (!isInfinite && sheetRect.overlaps(viewWorld)) {
        // Zero-allocation geometric drop shadow (never fails at high zoom!)
        canvas.drawRect(
          sheetRect.shift(Offset(2.5 * invZoom, 3.5 * invZoom)),
          sheetShadowPaint,
        );
        canvas.drawRect(sheetRect, sheetBgPaint);

        final visibleSheet = sheetRect.intersect(viewWorld);
        if (!visibleSheet.isEmpty) {
          _drawPaperPattern(
            canvas,
            sheetRect,
            visibleSheet,
            vm.canvas.sheetConfig.bgPattern,
            vm.zoom,
            paper: page.hasPdf ? pdfRect : null,
          );
        }
        canvas.drawRect(sheetRect, sheetBorderPaint);

        // Subtle interactive edge resize pill handles when in Select mode
        if (vm.tool == CanvasTool.panSelect) {
          _drawSheetEdgeHandles(canvas, sheetRect, invZoom);
        }
      }

      final source = page.pdfIndex;
      if (source == null || !pdfRect.overlaps(viewWorld)) continue;

      // Embedded PDF page backdrop & crisp border
      canvas.drawRect(
        pdfRect.shift(Offset(1.5 * invZoom, 2.0 * invZoom)),
        pdfShadowPaint,
      );
      canvas.drawRect(pdfRect, pdfPaperPaint);

      final pdfImg = vm.pdfImageForPage(source);
      if (pdfImg != null) {
        canvas.drawImageRect(
          pdfImg,
          Rect.fromLTWH(
            0,
            0,
            pdfImg.width.toDouble(),
            pdfImg.height.toDouble(),
          ),
          pdfRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        final loadTp = TextPainter(
          text: TextSpan(
            text: vm.pdfPath == null
                ? '未关联 PDF 附件\n可在画布任意处编写 Typst / Markdown 或贴图'
                : '正在渲染第 ${page.pageIndex + 1} 页…',
            style: const TextStyle(fontSize: 13, color: PasteColors.inkMuted),
          ),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(80.0, pdfRect.width - 48));
        loadTp.paint(
          canvas,
          Offset(
            pdfRect.center.dx - loadTp.width * 0.5,
            pdfRect.center.dy - loadTp.height * 0.5,
          ),
        );
      }

      // Overlay high-zoom crisp viewport sub-tile when zoomed in
      final tile = vm.highResTile;
      if (tile != null && tile.pageIndex == source) {
        final dst = Rect.fromLTWH(
          pdfRect.left + tile.pageSubRect.x,
          pdfRect.top + tile.pageSubRect.y,
          tile.pageSubRect.w,
          tile.pageSubRect.h,
        );
        if (dst.overlaps(viewWorld)) {
          canvas.drawImageRect(
            tile.image,
            Rect.fromLTWH(
              0,
              0,
              tile.image.width.toDouble(),
              tile.image.height.toDouble(),
            ),
            dst,
            Paint()..filterQuality = FilterQuality.medium,
          );
        }
      }

      canvas.drawRect(pdfRect, pdfBorderPaint);
    }

    // Clip each annotation to its own sheet, including old content and ink
    // caps. A single union of visible pages would leak onto adjacent sheets.
    bool pageVisible(int index) =>
        vm.layout.displays(index) &&
        (isInfinite ||
            vm.layout.pages[index].sheetWorldRect.toUiRect().overlaps(
              viewWorld,
            ));

    int? clippedPage;
    void clipToPage(int page) {
      if (isInfinite || clippedPage == page) return;
      if (clippedPage != null) canvas.restore();
      canvas.save();
      canvas.clipRect(
        vm.layout.pages[page].sheetWorldRect.toUiRect(),
        doAntiAlias: false,
      );
      clippedPage = page;
    }

    // 3. Tint the paper under the glyphs. Use one path so overlapping text
    // rectangles never darken the same letters twice.
    Path textPath(int pageIndex, List<RectPt> lines, {double padding = 0}) {
      final origin = vm.layout.pages[pageIndex].pdfWorldRect;
      final path = Path();
      for (final line in lines) {
        final r = line.toUiRect().shift(Offset(origin.x, origin.y));
        if (r.overlaps(viewWorld)) path.addRect(r.inflate(padding));
      }
      return path;
    }

    for (final hl in vm.canvas.highlights) {
      if (!pageVisible(hl.pageIndex)) continue;
      clipToPage(hl.pageIndex);
      canvas.drawPath(
        textPath(hl.pageIndex, hl.rects),
        Paint()
          ..color = Color(hl.colorArgb).withValues(alpha: .4)
          ..blendMode = BlendMode.multiply,
      );
    }

    if (vm.referencePage case final index?) {
      if (vm.layout.displays(index)) {
        clipToPage(index);
        canvas.drawPath(
          textPath(index, vm.reference!.blocks, padding: .65 * invZoom),
          Paint()
            ..color = const Color(0x5A609FFF)
            ..blendMode = BlendMode.multiply,
        );
      }
    }

    final search = vm.search;
    if (search != null) {
      final tint = Paint()..blendMode = BlendMode.multiply;
      for (final index in search.matchingPages) {
        final page = vm.layout.pages[index];
        if (!page.pdfWorldRect.toUiRect().overlaps(viewWorld)) continue;
        clipToPage(index);
        for (final hit in search.onPage(index)) {
          final active = hit == search.current;
          final path = textPath(index, hit.lines);
          tint.color = active
              ? const Color(0xFFFFB056)
              : const Color(0xA6FFEB62);
          canvas.drawPath(path, tint);
          if (active) {
            canvas.drawPath(
              path,
              Paint()
                ..color = PasteColors.searchFocus
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.3 * invZoom,
            );
          }
        }
      }
    }

    if (vm.selectedHighlight case final hl?) {
      clipToPage(hl.pageIndex);
      final outline = textPath(hl.pageIndex, hl.rects, padding: 1.8 * invZoom);
      // Union removes seams between adjacent lines in a stepped selection.
      canvas.drawPath(
        Path.combine(PathOperation.union, outline, Path()),
        Paint()
          ..color = const Color(0xFF5144B5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8 * invZoom,
      );
    }

    if (vm.selectionDraft case final draft?) {
      clipToPage(draft.pageIndex);
      final path = textPath(draft.pageIndex, draft.rects);
      // White text on an orange selection, preserving the PDF raster's
      // anti-aliased glyph edges without redrawing text with a fallback font.
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..blendMode = BlendMode.difference,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFFF25620)
          ..blendMode = BlendMode.screen,
      );
    }

    // 4. Spatial Anchor Callout Connectors
    final connectorPaint = Paint()
      ..color = PasteColors.accent.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.3 * invZoom).clamp(0.8, 2.2);
    final dotPaint = Paint()
      ..color = PasteColors.accent.withValues(alpha: 0.78);

    for (final note in vm.canvas.notes) {
      final target = note.anchor.targetRect;
      if (!note.anchor.showConnector || target == null) continue;
      if (!pageVisible(note.pageIndex)) continue;
      clipToPage(note.anchor.pageIndex);
      final origin = vm.layout.pages[note.anchor.pageIndex].pdfWorldRect;

      final noteLeftX = origin.x + note.anchor.xPt;
      final noteRightX = noteLeftX + note.anchor.widthPt;
      final noteAnchorY =
          origin.y +
          note.anchor.yPt +
          math.min(16.0, vm.noteHeightPt(note) * 0.5);
      final targetCenterY = origin.y + target.y + target.h * 0.5;
      final isRightWing = noteLeftX >= origin.x + target.maxX;

      final start = Offset(
        isRightWing ? origin.x + target.maxX + 2 : origin.x + target.x - 2,
        targetCenterY,
      );
      final end = Offset(
        isRightWing ? noteLeftX - 2 : noteRightX + 2,
        noteAnchorY,
      );

      final ctrlOffset = (end.dx - start.dx) * 0.45;
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(
          start.dx + ctrlOffset,
          start.dy,
          end.dx - ctrlOffset,
          end.dy,
          end.dx,
          end.dy,
        );
      canvas.drawPath(path, connectorPaint);
      canvas.drawCircle(start, 2.8 * invZoom.clamp(0.6, 1.8), dotPaint);
      canvas.drawCircle(end, 2.6 * invZoom.clamp(0.6, 1.8), dotPaint);
    }

    // 5. Spatial Visual Image Blocks (Rendered directly in world-space Canvas!)
    for (final img in vm.canvas.images) {
      if (!pageVisible(img.pageIndex)) continue;
      final r = vm.imageWorldRect(img);
      if (r == null) continue;
      final uiRect = r.toUiRect();
      if (!uiRect.overlaps(viewWorld)) continue;

      clipToPage(img.pageIndex);
      final isSelected = vm.selectedImageId == img.id;
      canvas.drawRect(
        uiRect.shift(Offset(1.5 * invZoom, 2.0 * invZoom)),
        const Color(0x160F172A).toPaint(),
      );
      canvas.drawRect(uiRect, Paint()..color = Colors.white);

      final decoded = vm.decodedImageFor(img);
      if (decoded != null) {
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(
            0,
            0,
            decoded.width.toDouble(),
            decoded.height.toDouble(),
          ),
          uiRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        final tp = TextPainter(
          text: const TextSpan(
            text: '图片加载中…',
            style: TextStyle(fontSize: 11, color: PasteColors.inkMuted),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(
            uiRect.center.dx - tp.width * 0.5,
            uiRect.center.dy - tp.height * 0.5,
          ),
        );
      }

      canvas.drawRect(
        uiRect,
        Paint()
          ..color = isSelected ? PasteColors.accent : PasteColors.border
          ..style = PaintingStyle.stroke
          ..strokeWidth = (isSelected ? 1.8 : 1.0) * invZoom,
      );

      if (isSelected && vm.tool == CanvasTool.panSelect) {
        // Bottom-right resize handle (constant screen size)
        final hs = 10.0 * invZoom;
        final handleRect = Rect.fromCenter(
          center: uiRect.bottomRight,
          width: hs,
          height: hs,
        );
        canvas.drawRect(handleRect, Paint()..color = PasteColors.accent);
        canvas.drawRect(
          handleRect,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4 * invZoom,
        );
        // Top-right delete badge
        _drawDeleteBadge(canvas, uiRect.topRight, invZoom);
      }
    }

    // 6. Spatial Typst & Markdown Note Blocks (Transparent Background directly on paper!)
    for (final note in vm.canvas.notes) {
      // The live TextField replaces this bitmap in the very same rectangle.
      if (vm.editingNoteId == note.id || !pageVisible(note.pageIndex)) continue;
      final r = vm.noteWorldRect(note);
      if (r == null) continue;
      final uiRect = r.toUiRect();
      if (!uiRect.overlaps(viewWorld)) continue;

      clipToPage(note.anchor.pageIndex);
      final isSelected = vm.selectedNoteId == note.id;
      final isHovered =
          !isSelected &&
          vm.tool == CanvasTool.panSelect &&
          vm.hoveredNoteId == note.id;
      final radius = Radius.circular(15 * invZoom);

      // Rendered offline Typst / Markdown-MiTeX GPU image (transparent background)
      final bmp = vm.displayImageForNote(note.id);
      if (bmp != null && bmp.width > 1 && bmp.height > 0) {
        final aspect = bmp.width / bmp.height;
        final drawH = math.min(uiRect.height, uiRect.width / aspect);
        final drawRect = Rect.fromLTWH(
          uiRect.left,
          uiRect.top,
          uiRect.width,
          drawH,
        );
        canvas.drawImageRect(
          bmp,
          Rect.fromLTWH(0, 0, bmp.width.toDouble(), bmp.height.toDouble()),
          drawRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        final fallbackTp = TextPainter(
          text: TextSpan(
            text: note.content,
            style: const TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              color: PasteColors.ink,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 6,
          ellipsis: '…',
        )..layout(maxWidth: math.max(10.0, uiRect.width - 12));
        fallbackTp.paint(canvas, Offset(uiRect.left + 6, uiRect.top + 6));
        fallbackTp.dispose();
      }

      if (search != null && search.containsNote(note.id)) {
        final active = search.current?.noteId == note.id;
        canvas.drawRRect(
          RRect.fromRectAndRadius(uiRect.inflate(2 * invZoom), radius),
          Paint()
            ..color = active ? PasteColors.searchFocus : PasteColors.warmAmber
            ..style = PaintingStyle.stroke
            ..strokeWidth = (active ? 2.5 : 1.3) * invZoom,
        );
      }

      // Subtle hover hint frame (only in panSelect mode while hovered)
      if (isHovered) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(uiRect, radius),
          Paint()
            ..color = const Color(0x70725dad)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0 * invZoom,
        );
      }
    }

    // 7. Committed Vector Ink Strokes (can annotate freely over PDF, margins, images & notes!)
    for (final stroke in vm.canvas.strokes) {
      if (!pageVisible(stroke.pageIndex)) continue;
      final origin = vm.layout.pages[stroke.pageIndex].pdfWorldRect;
      final worldBbox = Rect.fromLTWH(
        origin.x + stroke.bbox.x,
        origin.y + stroke.bbox.y,
        stroke.bbox.w,
        stroke.bbox.h,
      );
      if (!worldBbox.overlaps(viewWorld)) continue;

      clipToPage(stroke.pageIndex);
      drawVectorStroke(
        canvas: canvas,
        origin: Offset(origin.x, origin.y),
        points: stroke.points,
        tool: stroke.tool,
        color: Color(stroke.colorArgb).withValues(alpha: stroke.opacity),
        baseWidthPt: stroke.baseWidthPt,
      );
    }

    if (clippedPage != null) canvas.restore();

    // 8. Lasso Selected Ink Bounding Box + Delete Badge
    if (vm.selectedStrokesWorldBounds case final bounds?) {
      if (bounds.overlaps(viewWorld)) {
        canvas.drawRect(bounds, Paint()..color = const Color(0x0D2563EB));
        final dashPaint = Paint()
          ..color = PasteColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 * invZoom;
        _drawDashedRect(
          canvas,
          bounds,
          dashPaint,
          6.0 * invZoom,
          4.0 * invZoom,
        );

        // 4 subtle corner handles
        final cs = 5.5 * invZoom;
        final fillP = Paint()..color = Colors.white;
        final strokeP = Paint()
          ..color = PasteColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 * invZoom;
        for (final corner in [
          bounds.topLeft,
          bounds.bottomLeft,
          bounds.bottomRight,
        ]) {
          final r = Rect.fromCenter(center: corner, width: cs, height: cs);
          canvas.drawRect(r, fillP);
          canvas.drawRect(r, strokeP);
        }

        _drawDeleteBadge(canvas, bounds.topRight, invZoom);
      }
    }

    canvas.restore();
  }

  void _drawSheetEdgeHandles(Canvas canvas, Rect sheetRect, double invZoom) {
    final paint = Paint()..color = const Color(0x9964748B);
    final longLen = 28.0 * invZoom;
    final thick = 3.2 * invZoom;
    final r = Radius.circular(2.0 * invZoom);

    // Right edge
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: sheetRect.centerRight,
          width: thick,
          height: longLen,
        ),
        r,
      ),
      paint,
    );
    // Left edge
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: sheetRect.centerLeft,
          width: thick,
          height: longLen,
        ),
        r,
      ),
      paint,
    );
    // Bottom edge
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: sheetRect.bottomCenter,
          width: longLen,
          height: thick,
        ),
        r,
      ),
      paint,
    );
    // Top edge
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: sheetRect.topCenter,
          width: longLen,
          height: thick,
        ),
        r,
      ),
      paint,
    );
  }

  void _drawDeleteBadge(Canvas canvas, Offset center, double invZoom) {
    final rad = 8.5 * invZoom;
    canvas.drawCircle(center, rad, Paint()..color = PasteColors.crimson);
    canvas.drawCircle(
      center,
      rad,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * invZoom,
    );
    final d = 3.2 * invZoom;
    final xPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.5 * invZoom
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(center.dx - d, center.dy - d),
      Offset(center.dx + d, center.dy + d),
      xPaint,
    );
    canvas.drawLine(
      Offset(center.dx + d, center.dy - d),
      Offset(center.dx - d, center.dy + d),
      xPaint,
    );
  }

  /// Viewport-clipped adaptive paper pattern (O(visible screen area), never stalls
  /// even on huge 10000×10000 custom canvases or infinite canvas mode!).
  void _drawPaperPattern(
    Canvas canvas,
    Rect anchorRect,
    Rect visibleRect,
    PaperBackground pattern,
    double zoom, {
    Rect? paper,
  }) {
    if (pattern == PaperBackground.plain) return;
    var step = 20.0;
    while (step * zoom < 10.0) {
      step *= 2.0;
    }

    final startX =
        anchorRect.left +
        ((visibleRect.left - anchorRect.left) / step).ceil() * step;
    final startY =
        anchorRect.top +
        ((visibleRect.top - anchorRect.top) / step).ceil() * step;
    final endX = visibleRect.right;
    final endY = visibleRect.bottom;

    if (pattern == PaperBackground.dotGrid) {
      final dotPaint = Paint()
        ..color = const Color(0xFFCBCFD6)
        ..strokeWidth = (1.4 / zoom).clamp(0.7, 2.4)
        ..strokeCap = StrokeCap.round;
      // Pack the points directly, without allocating an Offset per dot on
      // every scroll frame. The opaque PDF covers the middle of each row.
      final columns = ((endX - startX) / step).floor() + 1;
      final rows = ((endY - startY) / step).floor() + 1;
      if (columns <= 0 || rows <= 0) return;
      final hidden = paper?.deflate(dotPaint.strokeWidth);
      if (hidden != null &&
          hidden.contains(visibleRect.topLeft) &&
          hidden.contains(visibleRect.bottomRight)) {
        return;
      }
      final points = Float32List(math.min(columns * rows, 12000) * 2);
      var count = 0;
      for (var row = 0; row < rows && count < points.length; row++) {
        final y = startY + row * step;
        final covered = hidden != null && y >= hidden.top && y < hidden.bottom;
        for (var col = 0; col < columns && count < points.length; col++) {
          final x = startX + col * step;
          if (covered && x >= hidden.left && x < hidden.right) continue;
          points[count++] = x;
          points[count++] = y;
        }
      }
      if (count > 0) {
        canvas.drawRawPoints(
          ui.PointMode.points,
          Float32List.sublistView(points, 0, count),
          dotPaint,
        );
      }
    } else if (pattern == PaperBackground.engineeringGrid) {
      final gridPaint = Paint()
        ..color = const Color(0xFFE5E7EB)
        ..strokeWidth = (0.7 / zoom).clamp(0.3, 1.2);
      for (var x = startX; x <= endX; x += step) {
        canvas.drawLine(
          Offset(x, visibleRect.top),
          Offset(x, visibleRect.bottom),
          gridPaint,
        );
      }
      for (var y = startY; y <= endY; y += step) {
        canvas.drawLine(
          Offset(visibleRect.left, y),
          Offset(visibleRect.right, y),
          gridPaint,
        );
      }
    } else if (pattern == PaperBackground.ruled) {
      final linePaint = Paint()
        ..color = const Color(0xFFE2E6EC)
        ..strokeWidth = (0.8 / zoom).clamp(0.35, 1.3);
      for (var y = startY; y <= endY; y += step) {
        canvas.drawLine(
          Offset(visibleRect.left, y),
          Offset(visibleRect.right, y),
          linePaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant SpatialPaperAndInkPainter oldDelegate) => true;
}

extension on Color {
  Paint toPaint() => Paint()..color = this;
}

/// Dedicated lightweight overlay painter for:
/// 1. Live in-progress pressure-sensitive ink stroke
/// 2. Live freehand lasso polygon loop
/// 3. Live eraser radius circle indicator
class ActiveInkOverlayPainter extends CustomPainter {
  ActiveInkOverlayPainter({required this.vm})
    : super(repaint: Listenable.merge([vm.inkRepaint, vm.viewportRepaint]));

  final CanvasViewModel vm;

  @override
  void paint(Canvas canvas, Size size) {
    final pageIdx = vm.activeStrokePage;
    final segments = vm.activeInkSegments;
    final hasStroke =
        pageIdx != null && segments.isNotEmpty && vm.layout.displays(pageIdx);
    final lassoPts = vm.activeLassoWorld;
    final hasLasso = lassoPts.length >= 2;
    final eraserPos = vm.eraserCursorWorld;
    final hasEraserCursor = eraserPos != null;

    if (!hasStroke && !hasLasso && !hasEraserCursor) return;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(vm.pan.dx, vm.pan.dy);
    canvas.scale(vm.zoom, vm.zoom);

    final invZoom = 1.0 / vm.zoom;

    if (hasStroke) {
      final origin = vm.layout.pages[pageIdx].pdfWorldRect;
      final tool = vm.strokeTool;
      final width = vm.penWidthPt;
      final opacity = tool == StrokeTool.highlighter ? 0.34 : 1.0;

      canvas.save();
      if (!vm.layout.isInfinite) {
        canvas.clipRect(
          vm.layout.pages[pageIdx].sheetWorldRect.toUiRect(),
          doAntiAlias: false,
        );
      }
      for (final points in segments) {
        drawVectorStroke(
          canvas: canvas,
          origin: Offset(origin.x, origin.y),
          points: points,
          tool: tool,
          color: Color(vm.penColorArgb).withValues(alpha: opacity),
          baseWidthPt: width,
        );
      }
      canvas.restore();
    }

    if (hasLasso) {
      final fillPath = Path()..moveTo(lassoPts.first.dx, lassoPts.first.dy);
      for (var i = 1; i < lassoPts.length; i++) {
        fillPath.lineTo(lassoPts[i].dx, lassoPts[i].dy);
      }
      fillPath.close();
      canvas.drawPath(fillPath, Paint()..color = const Color(0x182563EB));
      _drawDashedPath(
        canvas,
        fillPath,
        Paint()
          ..color = PasteColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 * invZoom
          ..strokeCap = StrokeCap.round,
        5.5 * invZoom,
        3.5 * invZoom,
      );
    }

    if (hasEraserCursor) {
      final isWhole = vm.eraserMode == EraserMode.wholeStroke;
      final ringColor = isWhole ? PasteColors.crimson : PasteColors.accent;
      canvas.drawCircle(
        eraserPos,
        vm.eraserRadiusPt,
        Paint()..color = ringColor.withValues(alpha: 0.14),
      );
      canvas.drawCircle(
        eraserPos,
        vm.eraserRadiusPt,
        Paint()
          ..color = ringColor.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3 * invZoom,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ActiveInkOverlayPainter oldDelegate) => true;
}

void _drawDashedRect(
  Canvas canvas,
  Rect rect,
  Paint paint,
  double dash,
  double gap,
) {
  final path = Path()..addRect(rect);
  _drawDashedPath(canvas, path, paint, dash, gap);
}

void _drawDashedPath(
  Canvas canvas,
  Path path,
  Paint paint,
  double dash,
  double gap,
) {
  final step = math.max(0.5, dash + gap);
  for (final metric in path.computeMetrics()) {
    var dist = 0.0;
    while (dist < metric.length) {
      final next = math.min(dist + dash, metric.length);
      canvas.drawPath(metric.extractPath(dist, next), paint);
      dist += step;
    }
  }
}

double _penRadius(double width, double pressure, {bool tip = false}) =>
    math.max(
      0.35,
      width *
          0.5 *
          (0.42 + pressure.clamp(0.05, 1.0) * 0.88) *
          (tip ? 0.72 : 1.0),
    );

/// Renders a pressure-sensitive calligraphic ribbon (fountain/pen) or translucent highlighter.
void drawVectorStroke({
  required Canvas canvas,
  required Offset origin,
  required List<StrokePoint> points,
  required StrokeTool tool,
  required Color color,
  required double baseWidthPt,
}) {
  if (points.isEmpty) return;

  if (points.length == 1) {
    final p = points[0];
    canvas.drawCircle(
      Offset(origin.dx + p.x, origin.dy + p.y),
      tool == StrokeTool.pen || tool == StrokeTool.fountain
          ? _penRadius(baseWidthPt, p.pressure, tip: true)
          : baseWidthPt * 0.5,
      Paint()..color = color,
    );
    return;
  }

  if (tool == StrokeTool.marker) {
    final path = Path()
      ..moveTo(points.first.x + origin.dx, points.first.y + origin.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.x + origin.dx, point.y + origin.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = baseWidthPt
        ..color = color,
    );
    return;
  }

  if (tool == StrokeTool.highlighter) {
    final path = Path()
      ..moveTo(origin.dx + points[0].x, origin.dy + points[0].y);
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final curr = points[i];
      final midX = origin.dx + (prev.x + curr.x) * 0.5;
      final midY = origin.dy + (prev.y + curr.y) * 0.5;
      path.quadraticBezierTo(
        origin.dx + prev.x,
        origin.dy + prev.y,
        midX,
        midY,
      );
    }
    path.lineTo(origin.dx + points.last.x, origin.dy + points.last.y);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = baseWidthPt
        ..strokeCap = StrokeCap.square
        ..strokeJoin = StrokeJoin.round,
    );
    return;
  }

  // Unified smooth pressure-sensitive ballpoint pen ribbon outline
  final leftPts = <Offset>[];
  final rightPts = <Offset>[];

  for (var i = 0; i < points.length; i++) {
    final curr = points[i];
    final prev = i > 0 ? points[i - 1] : curr;
    final next = i + 1 < points.length ? points[i + 1] : curr;

    var tx = next.x - prev.x;
    var ty = next.y - prev.y;
    final len = math.sqrt(tx * tx + ty * ty);
    if (len < 1e-4) {
      tx = 1.0;
      ty = 0.0;
    } else {
      tx /= len;
      ty /= len;
    }

    final halfW = _penRadius(
      baseWidthPt,
      curr.pressure,
      tip: i == 0 || i == points.length - 1,
    );

    final nx = -ty * halfW;
    final ny = tx * halfW;
    final cx = origin.dx + curr.x;
    final cy = origin.dy + curr.y;

    leftPts.add(Offset(cx + nx, cy + ny));
    rightPts.add(Offset(cx - nx, cy - ny));
  }

  final outline = Path()..moveTo(leftPts[0].dx, leftPts[0].dy);
  for (var i = 1; i < leftPts.length; i++) {
    final prev = leftPts[i - 1];
    final curr = leftPts[i];
    outline.quadraticBezierTo(
      prev.dx,
      prev.dy,
      (prev.dx + curr.dx) * 0.5,
      (prev.dy + curr.dy) * 0.5,
    );
  }
  outline.lineTo(leftPts.last.dx, leftPts.last.dy);
  outline.lineTo(rightPts.last.dx, rightPts.last.dy);
  for (var i = rightPts.length - 2; i >= 0; i--) {
    final prev = rightPts[i + 1];
    final curr = rightPts[i];
    outline.quadraticBezierTo(
      prev.dx,
      prev.dy,
      (prev.dx + curr.dx) * 0.5,
      (prev.dy + curr.dy) * 0.5,
    );
  }
  outline.close();

  canvas.drawPath(
    outline,
    Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true,
  );
}
