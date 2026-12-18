import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart';

import '../../../../domain/models/pdf_text.dart';
import 'pdf_outline_source.dart';

/// A PDF destination uses a one-based page number local to its own file.
Future<List<PdfOutlineNode>> readBookmarks(
  PdfDocument document,
  int start,
) async {
  List<PdfOutlineNode> translate(List<PdfOutlineNode> nodes) {
    final result = <PdfOutlineNode>[];
    for (final node in nodes) {
      final children = translate(node.children);
      final d = node.dest;
      final dest =
          d != null && d.pageNumber > 0 && d.pageNumber <= document.pages.length
          ? PdfDest(start + d.pageNumber, d.command, d.params)
          : null;
      if (node.title.trim().isEmpty) {
        result.addAll(children);
      } else if (children.isNotEmpty || dest != null) {
        result.add(
          PdfOutlineNode(title: node.title, dest: dest, children: children),
        );
      }
    }
    return result;
  }

  try {
    return translate(await document.loadOutline());
  } catch (_) {
    // A broken bookmark tree should not disable the text fallback.
    return const [];
  }
}

typedef _Candidate = ({
  OutlineLine line,
  int page,
  int? depth,
  bool known,
  bool edge,
  bool separated,
  bool followedByText,
  bool centered,
  bool caps,
});
typedef _Heading = ({String title, int page, double? top, int depth});
typedef _Contents = ({String title, int printed, int depth});

/// Gather statistics over the whole document so a figure-heavy page cannot
/// redefine the body font. Retain only plausible headings, not all glyphs.
class PdfHeadingIndex {
  final _candidates = <_Candidate>[];
  final _tagged = <_Heading>[];
  final _contents = <_Contents>[];
  final _offsetVotes = <int, int>{};
  final _edgeCounts = <String, int>{};
  final _bodyVotes = <LineStyle, int>{};
  final _margins = <int, int>{};
  int _pageCount = 0;
  int _lastContents = -1;
  bool hasText = false;

  static final _chapter = RegExp(
    r'^(?:第\s*[〇零一二三四五六七八九十百千万0-9]+\s*([篇章节部])|(?:chapter|part|appendix)\s+(?:[A-Z]|\d+|[IVXL]+)\b|附录\s*[A-Z\d]?)',
    caseSensitive: false,
  );
  static final _decimal = RegExp(
    r'^([1-9]\d?(?:[.．]\d{1,2}){0,4})(?:[.．、:：]\s*|\s+|(?=[\u3400-\u9fff]))(?=[\p{L}])',
    unicode: true,
  );
  static final _roman = RegExp(r'^[IVXL]{1,6}[.．]\s*(?=[A-Z])');
  static final _appendixSection = RegExp(
    r'^[A-Z]((?:[.．]\d{1,2}){1,4})\s+\p{L}',
    unicode: true,
  );
  static final _cn = RegExp(r'^[一二三四五六七八九十百]+[、．.]');
  static final _sub = RegExp(r'^(?:[A-Z]\.\s+(?=[A-Z])|[（(][一二三四五六七八九十]+[）)])');
  static final _tocTitle = RegExp(
    r'^(tableofcontents|contents|目录|目次)$',
    caseSensitive: false,
  );
  static final _leader = RegExp(r'^(.+?)(?:[.·…．\s]{3,}|…+)\s*(\d{1,4})$');
  static final _trailingPage = RegExp(r'^(.+?)\s+(\d{1,4})$');
  static final _known = RegExp(
    r'^(?:summary|abstract|introduction|background|preliminaries|motivation|overview|relatedworks?|literaturereview|methods?|methodology|materialsandmethods|experimentalsetup|experiments?(?:andresults)?|evaluation|implementation(?:details)?|results?(?:anddiscussion)?|discussion|limitations|conclusions?(?:andfuturework)?|futurework|acknowledg[e]?ments?|references|bibliography|appendix|supplementarymaterials?|supplementaryinformation|摘要|引言|绪论|背景|研究背景|相关工作|研究方法|实验设计|实验结果(?:与分析)?|实验与分析|讨论|结论(?:与展望)?|总结(?:与展望)?|参考文献|致谢|附录|补充材料)$',
    caseSensitive: false,
  );
  static final _noise = RegExp(
    r'^(?:fig(?:ure)?\.?\s*\d|table\s+[IVX\d]|图\s*\d|表\s*\d|arxiv|doi\s*:|https?://|\[\d+\]|©|[•●])|[∈∉≈≠≤≥∑∏∫±∂×−=→@%]|\[\s*\d|[。；;，,!?！？.]$',
    caseSensitive: false,
  );

  static String _key(String text) => text.toLowerCase().replaceAll(
    RegExp(r'[^\p{L}\p{N}]', unicode: true),
    '',
  );
  static int? _depth(String title) {
    final match =
        _decimal.firstMatch(title) ?? _appendixSection.firstMatch(title);
    if (match != null) return RegExp(r'[.．]').allMatches(match[1]!).length;
    final chapter = _chapter.firstMatch(title);
    if (chapter != null) return chapter[1] == '节' ? 1 : 0;
    if (_roman.hasMatch(title) || _cn.hasMatch(title)) return 0;
    if (_sub.hasMatch(title)) return 1;
    return null;
  }

  void _vote(int offset) =>
      _offsetVotes.update(offset, (n) => n + 1, ifAbsent: () => 1);

  Future<void> scanPage(PdfDocument document, int index) async {
    final page = document.pages[index];
    final source = await readOutlinePage(document, index);
    if (source == null || source.tagged) {
      try {
        final tree = await page.loadStructTree();
        if (tree != null) addStructure(index, tree);
      } catch (_) {
        // Some tagged PDFs contain incomplete or damaged structure trees.
      }
    }
    if (source != null) {
      addLines(index, page.height, source.lines);
    } else {
      final raw = await page.loadText();
      if (raw != null) addPage(index, page.height, raw);
    }
  }

  void addStructure(int index, PdfPageStructTree tree) {
    for (final h in tree.headings) {
      final title = normalizePdfText(h.actualText ?? h.displayText ?? '');
      if (title.isEmpty || title.length > 240) continue;
      hasText = true;
      _tagged.add((
        title: title,
        page: index,
        top: h.firstContentRect?.top,
        depth: h.headingLevel! - 1,
      ));
    }
  }

  void addPage(int index, double pageHeight, PdfPageRawText raw) =>
      addLines(index, pageHeight, OutlineLine.fromText(raw).toList());

  static final _cjk = RegExp(r'[\u3400-\u9fff]');
  static final _letters = RegExp(r'\p{L}', unicode: true);
  static final _sentence = RegExp(
    r'\b(?:we|they|it|our|this|that|there|these|those|which|is|are|was|were|has|have|can|will|would|should|must|also|their|its)\b|[;；。]|[,，]\s*[a-z]',
  );
  static final _dangling = RegExp(
    r'\b(?:the|a|an|of|and|or|with|from|for|on|in|at|to|by|as|via|using|into)$',
    caseSensitive: false,
  );
  static final _mathFont = RegExp(
    r'math|symbol|^CM(?:MI|EX|SY)',
    caseSensitive: false,
  );
  static final _italicFont = RegExp('italic|oblique', caseSensitive: false);
  static bool _uppercase(String s) =>
      s.contains(RegExp('[A-Z]')) && !s.contains(RegExp('[a-z]'));
  static bool _prose(String s) => s.length >= (_cjk.hasMatch(s) ? 16 : 31);

  // Algorithm listings and enumerated lists often share the body margin
  // with headings. Check the adjacent line numbers and their spacing.
  static final _listNumber = RegExp(r'^(\d{1,3})[.:：]?\s+');
  static final _stepNumber = RegExp(r'^\d+[:：]');
  static bool _inList(List<OutlineLine> lines, int i) {
    final line = lines[i];
    final digits = _listNumber.firstMatch(line.text)?[1];
    if (digits == null) return false;
    final number = int.parse(digits);
    for (final step in [-1, 1]) {
      for (
        var j = i + step;
        j >= 0 && j < lines.length && (j - i).abs() <= 6;
        j += step
      ) {
        final other = lines[j];
        if ((other.left - line.left).abs() > line.style.size) continue;
        final dy = (line.top - other.top) * step;
        if (dy > line.style.size * 1.6 || dy <= 0) break;
        if (_listNumber.firstMatch(other.text)?[1] == '${number + step}') {
          return true;
        }
      }
    }
    return false;
  }

  // Merge wrapped headings only when aligned in the same column, with
  // matching type and a short baseline step. Never join two section numbers.
  static bool _wraps(OutlineLine a, OutlineLine b) {
    if (a.style != b.style ||
        a.mixed ||
        b.mixed ||
        a.text.length < 18 ||
        a.text.length + b.text.length > 128 ||
        _depth(b.text) != null ||
        _known.hasMatch(_key(b.text)) ||
        _noise.hasMatch(a.text) ||
        _noise.hasMatch(b.text)) {
      return false;
    }
    if (!(_uppercase(a.text) && _uppercase(b.text)) &&
        !(a.style.bold &&
            (_dangling.hasMatch(a.text) || a.text.endsWith('-')))) {
      return false;
    }
    final dy = a.top - b.top;
    final size = a.style.size;
    return dy >= size * .75 &&
        dy <= size * 1.55 &&
        ((a.left - b.left).abs() < size ||
            (a.left + a.right - b.left - b.right).abs() < size * 2);
  }

  void addLines(int index, double pageHeight, List<OutlineLine> lines) {
    _pageCount = math.max(_pageCount, index + 1);
    if (lines.isEmpty) return;
    hasText = true;
    final contentsTitle = lines
        .take(6)
        .any((l) => _tocTitle.hasMatch(_key(l.text)));
    final contentsPage =
        contentsTitle ||
        lines.where((l) => _leader.hasMatch(l.text)).length >= 3;
    if (contentsPage) {
      _lastContents = index;
      for (final line in lines) {
        final entry =
            _leader.firstMatch(line.text) ??
            _trailingPage.firstMatch(line.text);
        if (entry == null) continue;
        final title = entry[1]!.replaceFirst(RegExp(r'[.·…．\s]+$'), '').trim();
        if (title.length < 2 || title.length > 130) continue;
        _contents.add((
          title: title,
          printed: int.parse(entry[2]!),
          depth: _depth(title) ?? 0,
        ));
      }
      return;
    }

    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      final style = line.style;
      final size = style.size;
      if (_prose(line.text) && !line.mixed && size > 0) {
        _bodyVotes.update(style, (n) => n + 1, ifAbsent: () => 1);
        final bucket = (line.left / 5).round();
        _margins.update(bucket, (n) => n + 1, ifAbsent: () => 1);
      }
      final edge =
          line.top > 0 &&
          (line.top < pageHeight * .09 || line.top > pageHeight * .93);
      if (edge && RegExp(r'^\d{1,4}$').hasMatch(line.text)) {
        _vote(index + 1 - int.parse(line.text));
        continue;
      }
      final prev = i > 0 ? lines[i - 1] : null;
      if (i + 1 < lines.length && _wraps(line, lines[i + 1])) {
        final part = lines[++i];
        line = OutlineLine(
          line.text + (line.text.endsWith('-') ? '' : ' ') + part.text,
          style,
          line.left,
          line.right,
          line.top,
        );
      }
      final text = line.text;
      if (text.length < 2 ||
          text.length > 130 ||
          _noise.hasMatch(text) ||
          _mathFont.hasMatch(style.font)) {
        continue;
      }
      final key = _key(text);
      final known = _known.hasMatch(key);
      final depth = _depth(text);
      final caps = _uppercase(text);
      final numbered = depth != null;
      if (!known) {
        if (line.mixed && !numbered ||
            (_dangling.hasMatch(text) && !_chapter.hasMatch(text)) ||
            _sentence.hasMatch(text)) {
          continue;
        }
        if (!numbered &&
            (!RegExp(r'^[A-Z\u3400-\u9fff]').hasMatch(text) ||
                text.endsWith(':'))) {
          continue;
        }
        final words = text.split(' ');
        if (words.length > 15 ||
            _letters.allMatches(text).length < (_cjk.hasMatch(text) ? 2 : 3)) {
          continue;
        }
        if (_decimal.firstMatch(text) case final match?) {
          final rest = text.substring(match.end);
          if (_inList(lines, i) ||
              (line.mixed && !style.bold) ||
              (RegExp(r'^[a-z]').hasMatch(rest) && !style.bold)) {
            continue;
          }
        }
      }
      final next = lines.elementAtOrNull(i + 1);
      final distance = prev == null ? 0.0 : prev.top - line.top;
      final separated =
          prev == null ||
          distance < 0 ||
          distance >= size * 1.55 ||
          prev.style != style;
      final below =
          next != null &&
          lines[i].top > next.top &&
          lines[i].top - next.top < size * 3.5 &&
          _prose(next.text) &&
          next.style != style &&
          next.left <= line.right + size &&
          next.right >= line.left;
      final center =
          next != null &&
          ((line.left + line.right) - (next.left + next.right)).abs() <=
              size * 3;
      if (!known && !numbered && !separated && !below) continue;
      if (edge) _edgeCounts.update(key, (n) => n + 1, ifAbsent: () => 1);
      _candidates.add((
        line: line,
        page: index,
        depth: depth,
        known: known,
        edge: edge,
        separated: separated,
        followedByText: below,
        centered: center,
        caps: caps,
      ));
    }
  }

  Iterable<_Heading> _headings() sync* {
    // A tagged document has a logical hierarchy independent of appearance.
    if (_tagged.isNotEmpty) {
      yield* _tagged;
      return;
    }
    final body = _bodyVotes.isEmpty
        ? null
        : _bodyVotes.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    final bodySize = body?.size ?? 0.0;
    final reliable = body != null && _bodyVotes[body]! >= 4;
    final recurring = <LineStyle, int>{};
    final roots = <LineStyle, int>{};
    final accepted = <_Candidate>[];
    var references = false;
    for (final c in _candidates) {
      final l = c.line;
      final style = l.style;
      final key = _key(l.text);
      if (c.edge && (_edgeCounts[key] ?? 0) > 1) continue;
      if (style == body && _stepNumber.hasMatch(l.text)) continue;
      // Column starts cluster at the left edge of paragraph lines. Labels
      // inside diagrams and tables rarely share these starts across the paper.
      final x = (l.left / 5).round();
      final left =
          !reliable || [x - 1, x, x + 1].any((i) => (_margins[i] ?? 0) >= 2);
      final aligned = left || c.centered;
      final ratio = reliable ? style.size / bodySize : 1.0;
      final chapter = _chapter.hasMatch(l.text);
      final explicit = c.depth != null;
      if (references && !chapter && !c.known && !_roman.hasMatch(l.text)) {
        continue;
      }
      if (reliable && !chapter && (ratio < .78 || ratio > 2.3)) continue;
      if (c.known || explicit) {
        if (!chapter && reliable && !aligned && !c.caps) continue;
        if (!c.known &&
            !chapter &&
            !c.caps &&
            !c.separated &&
            !c.followedByText) {
          continue;
        }
        if (c.known &&
            reliable &&
            !c.caps &&
            !style.bold &&
            style == body &&
            !c.separated &&
            !c.centered) {
          continue;
        }
        if (c.known || c.depth == 0) {
          references =
              key.endsWith('references') ||
              key.endsWith('参考文献') ||
              key == 'bibliography';
          roots.update(style, (n) => n + 1, ifAbsent: () => 1);
        }
      } else {
        if (!aligned ||
            !c.followedByText ||
            !c.separated ||
            l.mixed ||
            style == body) {
          continue;
        }
        if (!style.bold && !c.caps && ratio < 1.12) continue;
        // Some journals use small bold italics for third-level headings.
        // Require repeated, paragraph-aligned examples to distinguish them
        // from labels inside diagrams.
        if (ratio < .92 &&
            (ratio < .85 ||
                !style.bold ||
                !_italicFont.hasMatch(style.font) ||
                !left)) {
          continue;
        }
        if (c.page == 0 && (ratio > 1.5 || c.edge)) continue;
        recurring.update(style, (n) => n + 1, ifAbsent: () => 1);
      }
      accepted.add(c);
    }
    final styles = {
      ...roots.keys,
      for (final MapEntry(key: style, value: count) in recurring.entries)
        if (count >= (reliable && style.size < bodySize * .92 ? 3 : 2)) style,
    };
    accepted.removeWhere(
      (c) => !c.known && c.depth == null && !styles.contains(c.line.style),
    );
    // Rank only corroborated heading sizes. Tiny font variations within the
    // same heading level must not change the nesting.
    final sizes = styles.map((s) => s.size).toList()
      ..sort((a, b) => b.compareTo(a));
    final levels = <double>[];
    if (roots.isNotEmpty) {
      levels.add(
        roots.entries.reduce((a, b) => a.value >= b.value ? a : b).key.size,
      );
    }
    for (final size in sizes) {
      if (levels.isEmpty || size < levels.last * .96) levels.add(size);
    }
    // A running header can occur only once in a short section. Prefer the
    // real heading, but don't let a matching caption or table label hide it.
    final interiorTitles = {
      for (final c in accepted)
        if (!c.edge) _key(c.line.text),
    };
    for (final c in accepted) {
      final line = c.line;
      final style = line.style;
      final text = line.text;
      if (c.edge && interiorTitles.contains(_key(text))) continue;
      final inferred = c.known
          ? 0
          : levels.takeWhile((s) => style.size < s * .96).length;
      yield (
        title: text,
        page: c.page,
        top: line.top > 0 ? line.top : null,
        depth: c.depth ?? inferred,
      );
    }
  }

  List<PdfOutlineNode> build({int start = 0}) {
    final headings = <_Heading>[];
    final byTitle = <String, _Heading>{};
    for (final h in _headings()) {
      final key = _key(h.title);
      if (key.isEmpty) continue;
      if (byTitle[key]?.page == h.page) continue;
      byTitle[key] = h;
      headings.add(h);
    }
    // Printed page numbers can start after a cover and roman-numbered front
    // matter. Prefer an actual heading, then calibrate from headings/footers.
    if (_contents.isNotEmpty) {
      for (final entry in _contents) {
        final match = byTitle[_key(entry.title)];
        if (match != null) _vote(match.page + 1 - entry.printed);
      }
      final offset = _offsetVotes.isEmpty
          ? _lastContents + 1
          : _offsetVotes.entries
                .reduce((a, b) => a.value >= b.value ? a : b)
                .key;
      for (final entry in _contents) {
        final key = _key(entry.title);
        if (byTitle.containsKey(key)) continue;
        final printed = entry.printed - 1;
        final adjusted = printed + offset;
        final page = adjusted >= _pageCount ? printed : adjusted;
        if (page <= _lastContents || page >= _pageCount) continue;
        final _Heading h = (
          title: entry.title,
          page: page,
          top: null,
          depth: entry.depth,
        );
        headings.add(h);
        byTitle[key] = h;
      }
    }
    final ordered = headings.indexed.toList()
      ..sort((a, b) {
        final page = a.$2.page.compareTo(b.$2.page);
        return page != 0 ? page : a.$1.compareTo(b.$1);
      });
    final roots = <PdfOutlineNode>[];
    final parents = <({int depth, PdfOutlineNode node})>[];
    for (final (_, h) in ordered) {
      while (parents.isNotEmpty && parents.last.depth >= h.depth) {
        parents.removeLast();
      }
      final node = PdfOutlineNode(
        title: h.title,
        dest: h.top == null
            ? PdfDest(start + h.page + 1, PdfDestCommand.fit, null)
            : PdfDest(start + h.page + 1, PdfDestCommand.xyz, [
                null,
                h.top,
                null,
              ]),
        children: <PdfOutlineNode>[],
      );
      (parents.isEmpty ? roots : parents.last.node.children).add(node);
      parents.add((depth: h.depth, node: node));
    }
    return roots;
  }
}
