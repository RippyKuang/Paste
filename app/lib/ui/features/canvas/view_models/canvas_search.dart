import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart' show PdfPageRawText;

import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/pdf_text.dart';

/// A match is either a PDF occurrence or one matching typeset note block.
class CanvasSearchHit {
  const CanvasSearchHit(this.pageIndex, {this.lines = const [], this.noteId});

  final int pageIndex;
  final List<RectPt> lines;
  final String? noteId;
}

/// Temporary search state. Matches never enter the annotation or undo history.
class CanvasSearch {
  CanvasSearch(this.query)
    : _pattern = RegExp(
        RegExp.escape(query),
        caseSensitive: false,
        unicode: true,
      );

  final String query;
  final RegExp _pattern;
  final _hits = <CanvasSearchHit>[];
  final _pages = <int, List<CanvasSearchHit>>{};
  final _notes = <String>{};
  int _index = 0;
  bool searching = true;

  int get count => _hits.length;
  int get index => _index;
  CanvasSearchHit? get current => _hits.elementAtOrNull(_index);
  bool containsNote(String id) => _notes.contains(id);
  Iterable<int> get matchingPages => _pages.keys;
  List<CanvasSearchHit> onPage(int page) => _pages[page] ?? const [];

  void move(int delta) {
    if (_hits.isNotEmpty) _index = (_index + delta) % count;
  }

  void addPdfPage(PageLayout page, PdfPageRawText raw) {
    for (final range in pdfSearchRanges(raw.fullText, _pattern)) {
      final lines = pdfTextRects(
        raw,
        page.pdfWorldRect.h,
        range.start,
        range.end,
      );
      if (lines.isEmpty) continue;
      final hit = CanvasSearchHit(page.pageIndex, lines: lines);
      _hits.add(hit);
      (_pages[page.pageIndex] ??= []).add(hit);
    }
  }

  void addNotes(List<NoteBlockModel> notes) {
    final matches =
        notes
            .where((n) => _pattern.hasMatch(normalizePdfText(n.content)))
            .toList()
          ..sort((a, b) {
            final page = a.pageIndex.compareTo(b.pageIndex);
            if (page != 0) return page;
            final y = a.anchor.yPt.compareTo(b.anchor.yPt);
            return y != 0 ? y : a.anchor.xPt.compareTo(b.anchor.xPt);
          });
    for (final note in matches) {
      _notes.add(note.id);
      _hits.add(CanvasSearchHit(note.pageIndex, noteId: note.id));
    }
  }
}

/// Shared by manual text selection and find. The end offset is exclusive.
List<RectPt> pdfTextRects(
  PdfPageRawText raw,
  double pageH,
  int start,
  int end,
) {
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

  for (var i = start; i < end && i < raw.charRects.length; i++) {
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

  return lineRects;
}
