import 'dart:ui' as ui;

/// Keep apostrophes, hyphens and the soft line wraps inserted by PDFium
/// inside a word, without extending the selection into punctuation.
final _word = RegExp(
  r"[\p{L}\p{M}\p{N}_]+(?:(?:['’‐‑]|[-\u00ad](?:[ \t]*\r?\n[ \t]*)?)[\p{L}\p{M}\p{N}_]+)*",
  unicode: true,
);
final _cjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff]');

ui.TextRange? pdfWordAt(String text, int offset) {
  if (offset < 0 || offset >= text.length) return null;
  for (final match in _word.allMatches(text)) {
    if (match.start > offset) break;
    if (match.end <= offset) continue;
    if (_cjk.hasMatch(match[0]!)) {
      // Let the engine segment scripts with no spaces between words.
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle())..addText(text);
      final paragraph = builder.build();
      try {
        paragraph.layout(const ui.ParagraphConstraints(width: double.infinity));
        return paragraph.getWordBoundary(ui.TextPosition(offset: offset));
      } finally {
        paragraph.dispose();
      }
    }
    return ui.TextRange(start: match.start, end: match.end);
  }
  return null;
}

// Join words split across lines by PDFium and collapse runs of whitespace.
// A CJK line break between characters does not imply a word separator.
final _spacing = RegExp(
  r'(?<=[a-zA-Z])[-\u00ad][ \t]*\r?\n[ \t]*(?=[a-z])'
  r'|(?<=[\u3040-\u30ff\u3400-\u9fff])\s*\n\s*(?=[\u3040-\u30ff\u3400-\u9fff])'
  r'|\u00ad|(\s+)',
);

String _replacement(Match m) => m[1] == null ? '' : ' ';

String normalizePdfText(String text) =>
    text.replaceAllMapped(_spacing, _replacement).trim();

/// Search normalized prose but return offsets into the original glyph array.
Iterable<ui.TextRange> pdfSearchRanges(String text, RegExp pattern) sync* {
  final offsets = <int>[];
  final normalized = StringBuffer();
  var start = 0;
  void copyUntil(int end) {
    normalized.write(text.substring(start, end));
    for (var i = start; i < end; i++) {
      offsets.add(i);
    }
  }

  for (final space in _spacing.allMatches(text)) {
    copyUntil(space.start);
    final replacement = _replacement(space);
    if (replacement.isNotEmpty) {
      normalized.write(replacement);
      offsets.add(space.start);
    }
    start = space.end;
  }
  copyUntil(text.length);
  for (final match in pattern.allMatches(normalized.toString())) {
    if (match.start == match.end) continue;
    yield ui.TextRange(
      start: offsets[match.start],
      end: offsets[match.end - 1] + 1,
    );
  }
}
