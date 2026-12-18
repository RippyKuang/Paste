import 'dart:convert';
import 'dart:ffi';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';

import '../../../../domain/models/pdf_text.dart';

/// Keep only a short summary per line, in PDF reading order. Size is in
/// rendered points, including the scaling applied by the text matrix.
typedef LineStyle = ({String font, double size, bool bold});

class OutlineLine {
  const OutlineLine(
    this.text,
    this.style,
    this.left,
    this.right,
    this.top, {
    this.mixed = false,
  });
  final String text;
  final LineStyle style;
  final double left, right, top;
  final bool mixed;

  static Iterable<OutlineLine> fromText(PdfPageRawText raw) sync* {
    for (final match in RegExp(r'[^\r\n]+').allMatches(raw.fullText)) {
      final text = normalizePdfText(match[0]!);
      if (text.isEmpty) continue;
      final heights = <double>[];
      var left = double.infinity, right = 0.0, top = 0.0;
      for (
        var i = match.start;
        i < match.end && i < raw.charRects.length;
        i++
      ) {
        final box = raw.charRects[i];
        if (box.isEmpty) continue;
        heights.add(box.height);
        left = math.min(left, box.left);
        right = math.max(right, box.right);
        top = math.max(top, box.top);
      }
      // One integral sign or superscript must not determine a line's size.
      heights.sort();
      final height = heights.isEmpty ? 0.0 : heights[heights.length * 3 ~/ 4];
      yield OutlineLine(
        text,
        (font: '', size: height, bold: false),
        left.isFinite ? left : 0,
        right,
        top,
      );
    }
  }
}

typedef OutlinePage = ({bool tagged, List<OutlineLine> lines});

/// Use the same serialized worker and document lifetime as page rendering.
/// One low-priority task per page lets scrolling interrupt long scans.
Future<OutlinePage?> readOutlinePage(PdfDocument document, int index) async {
  final runner = PdfrxEntryFunctions.instance;
  if (runner is! PdfrxCooperativeTaskRunner) return null;
  try {
    return await (runner as PdfrxCooperativeTaskRunner)
        .computeCooperativeTask<int, OutlinePage>(
          _ReadLines.new,
          index,
          document: document,
          priority: BackgroundWorkerPriority.low,
        );
  } catch (_) {
    // Older/backported PDFium builds may lack font information.
    return null;
  }
}

class _ReadLines extends BackgroundWorkerTask<OutlinePage> {
  _ReadLines(this.index, this.address);
  final int index;
  final int? address;
  @override
  late final OutlinePage result;
  static final _api = pdf.getPdfium(modulePath: Pdfrx.pdfiumModulePath);
  static final _bold = RegExp(
    r'bold|black|demi|heavy|[-,]medi|simhei|heiti',
    caseSensitive: false,
  );

  @override
  bool run() {
    final document = pdf.FPDF_DOCUMENT.fromAddress(address!);
    final page = _api.FPDF_LoadPage(document, index);
    if (page == nullptr) throw StateError('Unavailable PDF page');
    try {
      final text = _api.FPDFText_LoadPage(page);
      if (text == nullptr) throw StateError('Unavailable PDF text');
      try {
        result = (
          tagged: _api.FPDFCatalog_IsTagged(document) != 0,
          lines: using((arena) => _lines(page, text, arena)),
        );
      } finally {
        _api.FPDFText_ClosePage(text);
      }
    } finally {
      _api.FPDF_ClosePage(page);
    }
    return true;
  }

  @override
  void dispose() {}

  List<OutlineLine> _lines(
    pdf.FPDF_PAGE page,
    pdf.FPDF_TEXTPAGE text,
    Arena arena,
  ) {
    final rect = arena<pdf.FS_RECTF>();
    _api.FPDF_GetPageBoundingBox(page, rect);
    final box = arena<Double>(4);
    final matrix = arena<pdf.FS_MATRIX>();
    final name = arena<Uint8>(256);
    final flags = arena<Int>();
    LineStyle sample(int i) {
      final length = _api.FPDFText_GetFontInfo(
        text,
        i,
        name.cast(),
        256,
        flags,
      );
      final font = length > 1 && length <= 256
          ? utf8
                .decode(name.asTypedList(length - 1), allowMalformed: true)
                .split('+')
                .last
          : '';
      var size = _api.FPDFText_GetFontSize(text, i);
      if (_api.FPDFText_GetMatrix(text, i, matrix) != 0) {
        final m = matrix.ref;
        size *= math.sqrt(m.c * m.c + m.d * m.d);
      }
      return (
        font: font,
        size: size.isFinite ? (size * 2).round() / 2 : 0.0,
        bold:
            _bold.hasMatch(font) || _api.FPDFText_GetFontWeight(text, i) >= 600,
      );
    }

    final lines = <OutlineLine>[];
    final buffer = StringBuffer();
    final positions = <int>[];
    var left = double.infinity, right = 0.0, top = 0.0, gap = 0.0;
    void finish() {
      if (positions.isEmpty) return;
      final value = normalizePdfText(buffer.toString());
      if (value.isNotEmpty && left.isFinite) {
        // Sample actual PDFium glyph indices before Unicode conversion.
        // A bold prefix followed by prose is not a standalone bold heading.
        final samples = [
          for (var k = 0; k < 5; k++)
            sample(positions[(positions.length - 1) * k ~/ 4]),
        ];
        final middle = samples[2];
        final sizes = samples.map((s) => s.size).toList()..sort();
        final same = samples.where((s) => s.font == middle.font).length;
        final size = value.toUpperCase() == value ? sizes.last : sizes[2];
        lines.add(
          OutlineLine(
            value,
            (font: middle.font, size: size, bold: middle.bold),
            left - rect.ref.left,
            right - rect.ref.left,
            top - rect.ref.bottom,
            mixed: same < 4 || gap > size * 2.5,
          ),
        );
      }
      positions.clear();
      buffer.clear();
      left = double.infinity;
      right = top = gap = 0;
    }

    final count = _api.FPDFText_CountChars(text);
    for (var i = 0; i < count; i++) {
      final code = _api.FPDFText_GetUnicode(text, i);
      if (code == 13 || code == 10) {
        finish();
        continue;
      }
      if (code == 32 || code == 160 || code == 9) {
        if (positions.isNotEmpty) buffer.write(' ');
        continue;
      }
      if (code < 32 || code > 0x10ffff) continue;
      final validBox =
          _api.FPDFText_GetCharBox(text, i, box, box + 1, box + 2, box + 3) !=
              0 &&
          box[1] > box[0];
      // PDFium occasionally joins the end of a paragraph and a centered
      // title even though the latter starts on the next baseline.
      if (validBox &&
          left.isFinite &&
          box[0] - right > 20 &&
          top - box[3] > (box[3] - box[2]) * .8) {
        finish();
      }
      buffer.writeCharCode(code);
      positions.add(i);
      if (!validBox) continue;
      if (left.isFinite) gap = math.max(gap, box[0] - right);
      left = math.min(left, box[0]);
      right = math.max(right, box[1]);
      top = math.max(top, box[3]);
    }
    finish();
    return lines;
  }
}
