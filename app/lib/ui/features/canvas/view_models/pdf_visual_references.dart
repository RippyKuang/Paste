import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

import 'canvas_search.dart';

enum VisualKind {
  figure('图'),
  table('表'),
  equation('公式');

  const VisualKind(this.label);
  final String label;
}

typedef VisualKey = ({VisualKind kind, String number});
typedef VisualMark = ({VisualKey key, ui.Rect bounds, bool caption});

final _visual = RegExp(
  r'(?:(\bfig(?:ure)?s?\.?|\btab(?:le)?s?\.?|\b(?:eq(?:uation)?s?\.?)|图|表|公式|式)\s*'
  r'(?:[（(]\s*)?([a-z]?\d{1,3}(?:\.\d{1,2})?[a-z]?|[ivxlcdm]{1,6})(?![a-z0-9])'
  r'(?:\s*[)）])?|[（(]\s*(\d{1,3}(?:\.\d{1,2})?[a-z]?)\s*[)）])',
  caseSensitive: false,
);
final _captionPunctuation = RegExp(r'^\s*[.:：、．—–](?:\s|[^\da-z]|$)');
final _formulaContext = RegExp(
  r'(?:\b(?:as|in|from|by|using|see|of|to|and|with|into|is|via|substituting|combining|applying)|[由见如将代入到和与])\s*$',
  caseSensitive: false,
);

/// Keep the original string offsets. PDFium can split a label across lines,
/// and link annotations often cover just the digit, not the "Fig." prefix.
Iterable<VisualMark> visualMarks(
  PdfPageRawText raw,
  double width,
  double height,
) sync* {
  final text = raw.fullText;
  for (final m in _visual.allMatches(text)) {
    final prefix = m[1]?.toLowerCase() ?? '';
    final kind = prefix.startsWith('fig') || prefix == '图'
        ? VisualKind.figure
        : prefix.startsWith('tab') || prefix == '表'
        ? VisualKind.table
        : VisualKind.equation;
    final number = (m[2] ?? m[3]!).toUpperCase();
    final key = (
      kind: kind,
      number: kind == VisualKind.figure
          ? number.replaceFirst(RegExp(r'(?<=\d)[A-Z]$'), '')
          : number,
    );
    final spans = pdfTextRects(raw, height, m.start, m.end);
    if (spans.isEmpty) continue;
    final box = spans.last.toUiRect();
    final before = text
        .substring(math.max(0, m.start - 28), m.start)
        .split('\n')
        .last;
    final after = text
        .substring(m.end, math.min(m.end + 32, text.length))
        .split('\n')
        .first;
    bool caption = false;
    if (prefix.isEmpty) {
      // Display math is normally numbered against a column's right margin.
      final i = m.start - (before.length - before.trimRight().length) - 1;
      final previous = i >= 0 && i < raw.charRects.length
          ? raw.charRects[i]
          : null;
      caption =
          after.trim().isEmpty &&
          box.right > .36 * width &&
          (before.trim().isEmpty ||
              previous != null && box.left - previous.right > 6);
      if (!caption && !_formulaContext.hasMatch(before)) continue;
    } else if (kind != VisualKind.equation && before.trim().isEmpty) {
      caption =
          _captionPunctuation.hasMatch(after) ||
          (prefix == '图' || prefix == '表') && after.startsWith(' ') ||
          (prefix == 'table' || prefix == '表') && after.trim().isEmpty;
    }
    for (final span in caption ? [spans.last] : spans) {
      yield (key: key, bounds: span.toUiRect(), caption: caption);
    }
  }
}

/// The label and its column are enough to revisit a target without retaining
/// the page's glyphs. Coordinates are in PDF points from the upper left.
class PdfVisual {
  PdfVisual(this.key, this.label, this.area);
  final VisualKey key;
  final ui.Rect label;
  final ui.Rect area;
  ui.Rect? _content;
  ui.Rect? get content => _content;

  String get title => '${key.kind.label} ${key.number}';

  static List<PdfVisual> find(
    PdfPageRawText raw,
    PdfPage page,
    List<VisualMark> captions,
  ) {
    if (captions.isEmpty) return const [];
    final w = page.width, h = page.height;
    final center = w / 2;
    final rows = <ui.Rect>[];
    final prose = <ui.Rect>[];
    final words = RegExp(r'[a-zA-Z]{3,}|[\u3400-\u9fff]{3}');
    for (final line in RegExp(r'\S[^\r\n]*').allMatches(raw.fullText)) {
      if (line.end - line.start < 12) continue;
      final isProse =
          words.allMatches(line[0]!).length >= 3 ||
          line[0]!.trimRight().endsWith(':');
      for (final r in pdfTextRects(raw, h, line.start, line.end)) {
        if (r.w > .18 * w) rows.add(r.toUiRect());
        if (isProse && r.w > .12 * w) prose.add(r.toUiRect());
      }
    }
    final left = rows.where((r) => r.right < center + 1).length;
    final right = rows.where((r) => r.left > center - 1).length;
    final twoColumns =
        math.min(left, right) >= 3 && left + right > rows.length * .55;

    PdfVisual locate(VisualMark mark) {
      final b = mark.bounds;
      final equation = mark.key.kind == VisualKind.equation;
      final across = rows.any(
        (r) =>
            (r.center.dy - b.center.dy).abs() < 5 &&
            r.left < center - 8 &&
            r.right > center + 8,
      );
      final column = equation
          ? twoColumns
          : b.left > center + 4 ||
                !across && twoColumns && (b.center.dx - center).abs() > 22;
      final x0 = column && b.center.dx > center
          ? (!equation && b.left < w * .55 ? b.left - 3 : center + 1)
          : w * .035;
      final x1 = column && b.center.dx < center ? center - 1 : w * .965;
      double top = math.max(0, b.top - (equation ? 85 : h * .65));
      double bottom = math.min(
        h,
        b.bottom +
            (equation
                ? 85
                : mark.key.kind == VisualKind.figure
                ? 48
                : h * .56),
      );
      // Neighboring captions bound stacked figures, even on graphic-only pages.
      for (final other in captions) {
        if (other == mark) continue;
        if ((other.bounds.center.dx < x0 || other.bounds.center.dx > x1) &&
            !rows.any(
              (r) => r.overlaps(other.bounds) && r.left < x1 && r.right > x0,
            )) {
          continue;
        }
        final middle = (b.center.dy + other.bounds.center.dy) / 2;
        final adjacent = equation && other.key.kind == VisualKind.equation;
        if (other.bounds.bottom < b.top) {
          top = math.max(
            top,
            adjacent && b.top - other.bounds.bottom < 26
                ? middle
                : other.bounds.bottom,
          );
        }
        if (other.bounds.top > b.bottom) {
          bottom = math.min(
            bottom,
            adjacent && other.bounds.top - b.bottom < 26
                ? middle
                : other.bounds.top,
          );
        }
      }
      // Display math can have tall fractions or several aligned lines.
      // Stop before the next line of ordinary paragraph text.
      for (final r in prose) {
        if (r.center.dx < x0 || r.center.dx > x1) continue;
        if (equation && r.bottom < b.top - 2) top = math.max(top, r.bottom + 1);
        if (equation && r.top > b.bottom + 2) bottom = math.min(bottom, r.top);
        if (mark.key.kind == VisualKind.figure &&
            r.bottom < b.top - 32 &&
            r.width > (x1 - x0) * .42 &&
            r.height >= b.height * .96) {
          top = math.max(top, r.bottom);
        }
      }
      return PdfVisual(mark.key, b, ui.Rect.fromLTRB(x0, top, x1, bottom));
    }

    return captions.map(locate).toList();
  }

  /// Render only the target column. Look for horizontal rules and whitespace
  /// in the bitmap as vector artwork and raster figures have no text boxes.
  Future<ui.Image?> render(
    PdfPage page,
    PdfPageRenderCancellationToken token,
  ) async {
    if (area.isEmpty || !area.isFinite) return null;
    final scale = math.min(3.0, 1320 / area.longestSide);
    // Keep only the measured rectangle across hovers. Subsequent requests
    // can skip both the whitespace scan and the larger intermediate bitmap.
    if (_content case final crop?) {
      return page.renderForDisplay(
        x: (crop.left * scale).round(),
        y: (crop.top * scale).round(),
        width: (crop.width * scale).round(),
        height: (crop.height * scale).round(),
        fullWidth: page.width * scale,
        fullHeight: page.height * scale,
        backgroundColor: 0xffffffff,
        cancellationToken: token,
      );
    }
    final raw = await page.render(
      x: (area.left * scale).round(),
      y: (area.top * scale).round(),
      width: math.max(1, (area.width * scale).round()),
      height: math.max(1, (area.height * scale).round()),
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
      backgroundColor: 0xffffffff,
      cancellationToken: token,
    );
    if (raw == null) return null;
    try {
      if (token.isCanceled) return null;
      final pix = raw.pixels, w = raw.width, h = raw.height;
      final minX = List.filled(h, w), maxX = List.filled(h, -1);
      final rules = <int>[];
      final stride = math.max(1, scale.floor());
      for (var y = 0; y < h; y++) {
        var run = 0, longest = 0;
        for (var x = 0; x < w; x += stride) {
          final i = (y * w + x) * 4;
          if (pix[i] < 225 || pix[i + 1] < 225 || pix[i + 2] < 225) {
            if (minX[y] == w) minX[y] = x;
            maxX[y] = x;
            run += stride;
            if (run > longest) longest = run;
          } else {
            run = 0;
          }
        }
        if (longest > w * .36) rules.add(y);
      }
      final anchor = ((label.center.dy - area.top) * scale).round().clamp(
        0,
        h - 1,
      );
      // A table's caption may be above or below its grid. The closest
      // horizontal rule indicates which side contains the data.
      final above = rules.where((y) => y < anchor).lastOrNull;
      final below = rules.where((y) => y > anchor).firstOrNull;
      final tableBelow =
          key.kind == VisualKind.table &&
          (above == null || below != null && below - anchor < anchor - above);
      int edge(int step, {required double gap, required int minimum}) {
        int last = anchor;
        for (var y = anchor; y >= 0 && y < h; y += step) {
          if (maxX[y] >= 0) {
            last = y;
          } else if ((last - anchor).abs() >= minimum &&
              (y - last).abs() >= gap * scale) {
            break;
          }
        }
        return last;
      }

      final equation = key.kind == VisualKind.equation;
      final body = (scale * 26).round();
      final caption = (scale * 2).round();
      int tableEdge(int step) {
        final firstRule = step == 1 ? below : above;
        if (firstRule == null) return edge(step, gap: 7, minimum: body);
        final limit = edge(
          step,
          gap: 6,
          minimum: (firstRule - anchor).abs() + caption,
        );
        final group = rules.where(
          (r) => (r - firstRule) * step > 12 * scale && (limit - r) * step >= 0,
        );
        return group.isEmpty
            ? limit
            : step == 1
            ? group.last
            : group.first;
      }

      final start = equation || tableBelow
          ? edge(-1, gap: 4.5, minimum: caption)
          : key.kind == VisualKind.table
          ? tableEdge(-1)
          : edge(-1, gap: 9, minimum: body);
      var end = tableBelow
          ? tableEdge(1)
          : edge(1, gap: equation ? 4.5 : 3.8, minimum: caption);
      if (key.kind == VisualKind.table && !tableBelow && below != null) {
        end = math.min(end, below - (scale * 3).ceil());
      }
      var left = w, right = -1;
      for (var y = start; y <= end; y++) {
        left = math.min(left, minX[y]);
        right = math.max(right, maxX[y]);
      }
      if (right <= left || end <= start) return null;
      final pad = (scale * 3).ceil();
      final x0 = math.max(0, left - pad), y0 = math.max(0, start - pad);
      final width = math.min(w, right + pad + 1) - x0;
      final height = math.min(h, end + pad + 1) - y0;
      _content = ui.Rect.fromLTWH(
        ((area.left * scale).round() + x0) / scale,
        ((area.top * scale).round() + y0) / scale,
        width / scale,
        height / scale,
      );
      final pixels = Uint8List(width * height * 4);
      for (var y = 0; y < height; y++) {
        pixels.setRange(
          y * width * 4,
          (y + 1) * width * 4,
          pix,
          ((y + y0) * w + x0) * 4,
        );
      }
      final crop = PdfImage.createFromBgraData(
        pixels,
        width: width,
        height: height,
      );
      try {
        return await crop.createImage();
      } finally {
        crop.dispose();
      }
    } finally {
      raw.dispose();
    }
  }
}
