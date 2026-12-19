import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/pdf_text.dart';
import 'canvas_search.dart';
import 'pdf_visual_references.dart';

/// Coordinates are local to the original PDF page, independent of sheet order.
class PdfReaderLink {
  PdfReaderLink(
    this.source,
    this.bounds, {
    this.number,
    this.authorYear,
    this.visual,
    this.destination,
    this.url,
  });

  final int source;
  ui.Rect bounds;
  final int? number;
  final VisualKey? visual;
  final ({String author, String year})? authorYear;
  PdfDest? destination;
  final Uri? url;
}

typedef PdfLinkHit = ({int pageIndex, PdfReaderLink mark});

class PdfLinkTarget {
  PdfLinkTarget(this.source, this.number, this.text, this.lines)
    : point = null,
      visual = null;
  PdfLinkTarget.at(this.source, this.point, {this.visual})
    : number = null,
      text = '',
      lines = const [];
  final int source;
  final int? number;
  final String text;
  final List<RectPt> lines;
  final ui.Offset? point;
  final PdfVisual? visual;

  // Fill the whole reference (including its hanging label), never the
  // space between the bottom of one column and the top of the next.
  late final List<RectPt> blocks = _blocks().toList();

  Iterable<RectPt> _blocks() sync* {
    ui.Rect? block;
    for (final line in lines) {
      if (block != null &&
          (line.maxY < block.top || line.y > block.bottom + 20)) {
        yield RectPt.fromMinMax(
          block.left,
          block.top,
          block.right,
          block.bottom,
        );
        block = null;
      }
      final rect = line.toUiRect();
      block = block?.expandToInclude(rect) ?? rect;
    }
    if (block != null) {
      yield RectPt.fromMinMax(block.left, block.top, block.right, block.bottom);
    }
  }
}

bool isPdfWebLink(Uri? uri) =>
    uri != null &&
    (uri.scheme == 'https' || uri.scheme == 'http') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty;

ui.Offset _destinationPoint(PdfDest dest, PdfPage page) {
  final p = dest.params;
  final left = switch (dest.command) {
    PdfDestCommand.xyz ||
    PdfDestCommand.fitR ||
    PdfDestCommand.fitV ||
    PdfDestCommand.fitBV => p?.elementAtOrNull(0),
    _ => null,
  };
  final top = switch (dest.command) {
    PdfDestCommand.xyz => p?.elementAtOrNull(1),
    PdfDestCommand.fitH || PdfDestCommand.fitBH => p?.elementAtOrNull(0),
    PdfDestCommand.fitR => p?.elementAtOrNull(3),
    _ => null,
  };
  return ui.Offset(
    left != null && left.isFinite ? left.clamp(0, page.width) : page.width / 2,
    top != null && top.isFinite ? (page.height - top).clamp(0, page.height) : 0,
  );
}

final _group = RegExp(r'[\[［]\s*\d{1,4}(?:\s*[,，;；–—−-]\s*\d{1,4})*\s*[\]］]');
final _digits = RegExp(r'\d+');
final _authorYear = RegExp(
  r"\b([A-Z][\p{L}'’-]{1,40})(?:\s+et\s+al\.?|\s+(?:and|&)\s+[A-Z][\p{L}'’-]{1,40})?"
  r'(?:,\s*|\s+\()((?:19|20)\d{2}[a-z]?)\b',
  unicode: true,
);
final _firstAuthorEnd = RegExp(
  r',|\s+(?:and|&|et al\.)\s+|\.\s+[A-Z][a-z]{2,}\s',
);
final _authorInitials = RegExp(
  r'^[A-Z][\p{L}’-]+ [A-Z]{1,3}(?:\s|$)',
  unicode: true,
);
final _authorLead = RegExp(
  r"^(?:\[[A-Z]|[A-Z][\p{L}'’-]*(?:\. |, | [A-Z][\p{L}'’-]*(?:, | |\.)))",
  unicode: true,
);
final _labelLine = RegExp(r'^\s*[\[［]\s*\d{1,4}\s*[\]］]', multiLine: true);
final _heading = RegExp(
  r'^(?:[\d.IVX]+\.?\s*)?(?:references(?: cited)?|bibliography|literature cited|参考文献)\s*[:：]?$',
  caseSensitive: false,
);
final _label = RegExp(
  r'^(?:[\[［]\s*(\d{1,4})\s*[\]］]|(\d{1,3})[.、)](?!\d))\s*',
);
final _year = RegExp(r'\b(?:18|19|20)\d{2}[a-z]?\b');
final _end = RegExp(
  r'^(?:appendix\b|supplementary (?:material|information)|acknowledg[e]?ments?\b|附录|致谢|\d{1,4}$)',
  caseSensitive: false,
);

bool _matchesAuthor(PdfLinkTarget ref, ({String author, String year}) key) {
  if (ref.number != null ||
      !_year.allMatches(ref.text).any((m) => m[0] == key.year)) {
    return false;
  }
  if (ref.text.startsWith('[')) {
    final label = _authorYear.firstMatch(ref.text.split(']').first);
    return label?[1] == key.author && label?[2] == key.year;
  }
  final first = ref.text.split(_firstAuthorEnd).first;
  // Handle both "J. Smith, ..." and "Smith J (2021) ...".
  final parts = first.split(' ');
  return parts.length <= 4 &&
          parts.last == key.author &&
          parts.every(
            (name) => name.isNotEmpty && name.startsWith(RegExp('[A-Z]')),
          ) ||
      _authorInitials.hasMatch(first) && first.startsWith('${key.author} ');
}

/// Keep raw offsets until the last step. PDFium may return several physical
/// lines as one string, with a discretionary hyphen inside the joined word.
List<PdfLinkTarget> pdfReferences(
  int source,
  PdfPageRawText raw,
  double height,
) {
  final rows = <({int start, int end, double x, double y, int? number})>[];
  var heading = -1;
  final labels = <int>[];
  for (final m in RegExp(r'\S[^\r\n]*').allMatches(raw.fullText)) {
    if (m.start >= raw.charRects.length) break;
    final r = raw.charRects[m.start];
    final text = m[0]!.trimRight();
    if (_heading.hasMatch(text) ||
        text.replaceAll(' ', '').toLowerCase() == 'references') {
      heading = rows.length;
    }
    final label = _label.firstMatch(text);
    final number = label == null ? null : int.tryParse(label[1] ?? label[2]!);
    if (number != null) labels.add(rows.length);
    rows.add((
      start: m.start,
      end: m.end,
      x: r.left,
      y: height - r.top,
      number: number,
    ));
  }
  final entries = <PdfLinkTarget>[];
  final numbered = <int>{};
  // A leading "[3]" can also be ordinary prose. Require a references
  // heading or consecutive labels and publication years on continuation pages.
  for (final (k, i) in labels.indexed) {
    final n = rows[i].number!;
    if (heading >= 0
        ? i > heading
        : (k > 0 && rows[labels[k - 1]].number == n - 1 ||
              k + 1 < labels.length && rows[labels[k + 1]].number == n + 1)) {
      numbered.add(i);
    }
  }
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (i <= heading) continue;
    final numberedEntry = numbered.contains(i);
    final firstLine = raw.fullText.substring(row.start, row.end);
    if (!numberedEntry) {
      if (row.number != null) continue;
      // Author-year bibliographies normally use a hanging indent. Also
      // allow short, single-line entries such as an organization report.
      final indent = i + 1 < rows.length ? rows[i + 1].x - row.x : 0;
      if ((indent < 4 || indent > 36) && !_year.hasMatch(firstLine)) continue;
    }
    var last = i;
    var column = row.x;
    while (last + 1 < rows.length && last - i < 16) {
      final next = rows[last + 1];
      final content = raw.fullText.substring(next.start, next.end).trim();
      // PDFium emits a column break in the middle of some entries.
      if (numberedEntry &&
          next.number == null &&
          rows[last].y > height * .65 &&
          next.y < height * .35 &&
          next.x > column + 100) {
        column = next.x;
        last++;
        continue;
      }
      if (next.number != null ||
          next.y < rows[last].y - 5 ||
          next.y > rows[last].y + 52 ||
          (next.x - column).abs() > 48 ||
          !numberedEntry && next.x < row.x + 3 ||
          _end.hasMatch(content)) {
        break;
      }
      last++;
    }
    final text = raw.fullText.substring(row.start, rows[last].end);
    if (text.length < 10 || text.length > 2000) continue;
    if (numberedEntry) {
      if (heading < 0 &&
          numbered.length < 3 &&
          !_year.hasMatch(text) &&
          !text.contains('https://')) {
        continue;
      }
    } else {
      if (!_year.hasMatch(text) ||
          !text.contains('.') ||
          !text.contains(',') && !_authorInitials.hasMatch(text)) {
        continue;
      }
      // A single line of normal prose mentioning a date isn't a reference.
      if (heading < 0 && last == i && !_authorLead.hasMatch(text)) continue;
      if (text.startsWith('[') && text.contains('].')) continue;
    }
    final lines = pdfTextRects(raw, height, row.start, rows[last].end);
    if (lines.isEmpty) continue;
    entries.add(
      PdfLinkTarget(
        source,
        row.number,
        normalizePdfText(text.replaceAll('\u0002', '')),
        lines,
      ),
    );
    i = last;
  }
  return entries;
}

/// Per-reader index. Only visible pages need hit boxes. Bibliography pages
/// are read on demand and shared by concurrent previews and navigation.
class PdfLinkIndex {
  PdfLinkIndex(this._pages, this._read);

  final List<PdfPage?> _pages;
  final Future<PdfPageRawText?> Function(int) _read;
  final _marks = <int, List<PdfReaderLink>>{};
  final _entries = <int, Future<List<PdfLinkTarget>>>{};
  final _visuals = <int, Future<List<PdfVisual>>>{};
  bool _disposed = false;

  void dispose() => _disposed = true;

  List<PdfReaderLink> onPage(int source) => _marks[source] ?? const [];

  Future<void> prepare(int source, PdfPageRawText raw) async {
    final page = _pages[source];
    if (page == null || _disposed) return;
    final marks = _marks[source] = [];
    for (final group in _group.allMatches(raw.fullText)) {
      final numbers = _digits.allMatches(group[0]!).toList();
      for (final digit in numbers) {
        final n = int.parse(digit[0]!);
        if (n == 0 || n >= 1800 && n <= 2099) continue;
        final start = digit == numbers.first
            ? group.start
            : group.start + digit.start;
        final end = digit == numbers.last ? group.end : group.start + digit.end;
        for (final line in pdfTextRects(raw, page.height, start, end)) {
          marks.add(PdfReaderLink(source, line.toUiRect(), number: n));
        }
      }
    }
    for (final match in _authorYear.allMatches(raw.fullText)) {
      final authorYear = (author: match[1]!, year: match[2]!);
      for (final line in pdfTextRects(
        raw,
        page.height,
        match.start,
        match.end,
      )) {
        marks.add(
          PdfReaderLink(source, line.toUiRect(), authorYear: authorYear),
        );
      }
    }
    // Don't make the labels at the start of bibliography entries clickable.
    if (marks.isNotEmpty && _labelLine.hasMatch(raw.fullText)) {
      final refs = pdfReferences(source, raw, page.height);
      _entries[source] = Future.value(refs);
      marks.removeWhere(
        (m) => refs.any(
          (r) =>
              r.number == m.number &&
              r.lines.first.toUiRect().overlaps(m.bounds),
        ),
      );
    }
    final labels = <VisualMark>[];
    for (final v in visualMarks(raw, page.width, page.height)) {
      if (v.caption) {
        labels.add(v);
      } else {
        marks.add(PdfReaderLink(source, v.bounds, visual: v.key));
      }
    }
    _visuals.putIfAbsent(
      source,
      () => Future.value(PdfVisual.find(raw, page, labels)),
    );
    try {
      // PDFium also detects printed web addresses without a URI annotation.
      final links = await page.loadLinks();
      if (_disposed) return;
      for (final link in links) {
        final url = link.url;
        final dest = link.dest;
        if (url != null
            ? !isPdfWebLink(url)
            : dest == null ||
                  dest.pageNumber < 1 ||
                  dest.pageNumber > page.document.pages.length) {
          continue;
        }
        for (final box in link.rects) {
          final bounds = ui.Rect.fromLTRB(
            box.left,
            page.height - box.top,
            box.right,
            page.height - box.bottom,
          );
          if (!bounds.isFinite ||
              bounds.isEmpty ||
              !bounds.overlaps(
                ui.Rect.fromLTWH(0, 0, page.width, page.height),
              )) {
            continue;
          }
          var matched = false;
          if (url != null) {
            marks.removeWhere(
              (m) => m.visual != null && m.bounds.overlaps(bounds),
            );
          }
          // Merge overlapping URI annotations and adjacent name/year link
          // boxes, but retain distinct targets for [1, 3] on the same line.
          for (final m in marks) {
            if (m.url == url &&
                m.destination == dest &&
                (m.bounds.center.dy - bounds.center.dy).abs() <
                    bounds.height / 2 &&
                m.bounds.inflate(5).overlaps(bounds)) {
              m.bounds = m.bounds.expandToInclude(bounds);
              matched = true;
              break;
            }
            if (dest != null &&
                m.destination == null &&
                m.url == null &&
                (bounds.inflate(1).contains(m.bounds.center) ||
                    m.visual != null && m.bounds.overlaps(bounds) ||
                    m.authorYear != null && m.bounds.contains(bounds.center))) {
              m.destination = dest;
              matched = true;
            }
          }
          if (!matched) {
            marks.add(
              PdfReaderLink(source, bounds, destination: dest, url: url),
            );
          }
        }
      }
    } catch (_) {
      // Malformed or missing annotations still allow number-based navigation.
    }
  }

  Future<List<PdfLinkTarget>> _references(int source) =>
      _entries.putIfAbsent(source, () async {
        final raw = await _read(source);
        if (_disposed || raw == null) return const <PdfLinkTarget>[];
        return pdfReferences(source, raw, _pages[source]!.height);
      });

  Future<List<PdfVisual>> _targets(int source) =>
      _visuals.putIfAbsent(source, () async {
        final page = _pages[source];
        if (page == null) return const <PdfVisual>[];
        final raw = await _read(source);
        if (raw == null || _disposed) return const <PdfVisual>[];
        final labels = visualMarks(
          raw,
          page.width,
          page.height,
        ).where((v) => v.caption).toList();
        return PdfVisual.find(raw, page, labels);
      });

  Future<PdfLinkTarget?> resolve(
    PdfReaderLink mark, {
    bool Function()? cancelled,
  }) async {
    final page = _pages[mark.source];
    if (_disposed || page == null || mark.url != null) return null;
    // Destinations are document-relative, even when multiple PDFs have
    // been inserted into the same canvas.
    final first = mark.source - page.pageNumber + 1;
    final end = (first + page.document.pages.length).clamp(
      first,
      _pages.length,
    );
    final dest = mark.destination;
    if (dest != null && dest.pageNumber > 0 && first + dest.pageNumber <= end) {
      final source = first + dest.pageNumber - 1;
      final targetPage = _pages[source];
      if (targetPage == null) return null;
      final point = _destinationPoint(dest, targetPage);
      if (mark.visual case final key?) {
        final targets = await _targets(source);
        if (_disposed || cancelled?.call() == true) return null;
        final visual = targets.where((v) => v.key == key).firstOrNull;
        return PdfLinkTarget.at(source, point, visual: visual);
      }
      final refs = await _references(source);
      if (_disposed || cancelled?.call() == true) return null;
      if (mark.number != null) {
        final exact = refs.where((r) => r.number == mark.number).firstOrNull;
        if (exact != null) return exact;
      } else if (mark.authorYear case final key?) {
        final exact = refs.where((r) => _matchesAuthor(r, key)).singleOrNull;
        if (exact != null) return exact;
      }
      if (dest.command == PdfDestCommand.xyz) {
        for (final entry in refs) {
          final line = entry.lines.first;
          if ((line.x - point.dx).abs() < 38 &&
              (line.y - point.dy).abs() < 12) {
            return entry;
          }
        }
      }
      // Sections, figures, equations and links on scanned pages still have
      // a usable destination even if there is no bibliography text.
      return PdfLinkTarget.at(source, point);
    }
    // For PDFs without annotations, look on the same page and then nearby
    // pages in this document only. Retain labels, not full pages of text.
    if (mark.visual case final key?) {
      for (int d = 0; d < end - first; d++) {
        for (final i in [mark.source + d, if (d > 0) mark.source - d]) {
          if (i < first || i >= end) continue;
          if (_disposed || cancelled?.call() == true) return null;
          final targets = await _targets(i);
          if (_disposed || cancelled?.call() == true) return null;
          final visual = targets.where((v) => v.key == key).firstOrNull;
          if (visual != null) {
            return PdfLinkTarget.at(i, visual.label.center, visual: visual);
          }
        }
      }
      return null;
    }
    final key = mark.authorYear;
    if (mark.number == null && key == null) return null;
    PdfLinkTarget? candidate;
    for (var i = end - 1; i >= mark.source && !_disposed; i--) {
      if (cancelled?.call() == true) return null;
      final refs = await _references(i);
      for (final entry in refs) {
        if (i == mark.source &&
            entry.lines.first.y <= mark.bounds.bottom &&
            entry.lines.first.x <= mark.bounds.right) {
          continue;
        }
        if (mark.number != null) {
          if (entry.number == mark.number) return entry;
        } else if (key != null && _matchesAuthor(entry, key)) {
          // Ambiguous author-year references need an explicit PDF link.
          if (candidate != null) return null;
          candidate = entry;
        }
      }
    }
    return candidate;
  }
}
