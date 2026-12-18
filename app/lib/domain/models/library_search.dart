import 'library_models.dart';

/// Only whole terms are status filters. Text like “精读笔记” and “Learning to
/// Read” must still reach the full-text index unchanged.
class LibrarySearch {
  const LibrarySearch._(this.raw, this.keywords, this.statuses);

  static const empty = LibrarySearch._('', '', []);

  final String raw;
  final String keywords;
  final List<ReadingStatus> statuses;

  static final _names = {
    for (final status in ReadingStatus.values) status.label: status,
    '精读': ReadingStatus.reading,
    '复现': ReadingStatus.reproducing,
    '以复现': ReadingStatus.reproduced,
  };
  static final _prefixedNames = {
    ..._names,
    for (final status in ReadingStatus.values) status.wireValue: status,
  };
  static final _prefix = RegExp(r'^(状态|status)[:：]', caseSensitive: false);
  static final _separator = RegExp(r'[/、,，|]');

  factory LibrarySearch.parse(String raw) {
    if (raw.isEmpty) return empty;
    final text = raw.trim();
    final statuses = <ReadingStatus>{};
    final keywords = <String>[];
    for (final term in text.split(RegExp(r'\s+'))) {
      final value = term.replaceFirst(_prefix, '');
      final names = value == term ? _names : _prefixedNames;
      final parts = value.toLowerCase().split(_separator);
      if (parts.every(names.containsKey)) {
        statuses.addAll(parts.map((part) => names[part]!));
      } else {
        keywords.add(term);
      }
    }
    return LibrarySearch._(
      raw,
      statuses.isEmpty ? text : keywords.join(' '),
      List.unmodifiable(statuses),
    );
  }
}
