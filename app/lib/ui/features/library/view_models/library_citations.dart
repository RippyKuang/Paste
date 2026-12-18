import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart' show PdfDocument;

import '../../../../data/repositories/library_repository.dart';
import '../../../../domain/models/library_models.dart';

/// Shared by all selections in the inspector. PDFium reads one local document
/// at a time, while the native worker matches batches against the whole vault.
class LibraryCitations extends ChangeNotifier {
  LibraryCitations(this._repo);

  final LibraryRepository _repo;
  final _outgoing = <String, Map<String, String>>{};
  final _incoming = <String, Map<String, String>>{};
  final _noReferences = <String>{};
  final _unreadable = <String>{};
  List<LiteratureItem>? _library;
  String? _priority;
  int _generation = 0;
  Future<void>? _scan;
  bool busy = false;
  bool failed = false;
  int total = 0;
  int completed = 0;

  Map<String, String> references(String id) => _outgoing[id] ?? const {};
  Map<String, String> citedBy(String id) => _incoming[id] ?? const {};
  bool noReferences(String id) => _noReferences.contains(id);
  bool unreadable(String? sha) => _unreadable.contains(sha);

  Future<void> load(
    List<LiteratureItem> library,
    LiteratureItem selected, {
    bool refresh = false,
  }) {
    _priority = selected.pdfSha256;
    if (!refresh && identical(_library, library)) return _scan!;
    _library = library;
    _outgoing.clear();
    _incoming.clear();
    _noReferences.clear();
    _unreadable.clear();
    busy = true;
    failed = false;
    total = completed = 0;
    return _scan = _analyze(++_generation);
  }

  void _merge(CitationBatch batch) {
    _noReferences.addAll(batch.noReferences);
    for (final edge in batch.edges) {
      (_outgoing[edge.source] ??= {})[edge.target] = edge.via;
      (_incoming[edge.target] ??= {})[edge.source] = edge.via;
    }
  }

  Future<void> _analyze(int generation) async {
    try {
      final cached = await _repo.libraryCitations();
      if (generation != _generation) return;
      _merge(cached);
      final pending = cached.pending;
      total = pending.length;
      if (total > 0) notifyListeners();

      // Prioritize the selected paper, then publish small batches to limit
      // worker calls and avoid rebuilding the sidebar after every PDF.
      final texts = <String, String>{};
      final timer = Stopwatch()..start();
      while (pending.isNotEmpty) {
        final sha = pending.contains(_priority) ? _priority! : pending.first;
        pending.remove(sha);
        try {
          final path = _repo.resolvePdfPath(sha);
          if (path == null) {
            _unreadable.add(sha);
          } else {
            final doc = await PdfDocument.openFile(path);
            try {
              final text = StringBuffer();
              for (final page in doc.pages) {
                if (generation != _generation) return;
                final raw = await page.loadText();
                if (raw != null) text.writeln(raw.fullText);
              }
              texts[sha] = text.toString();
            } finally {
              await doc.dispose();
            }
          }
        } catch (e) {
          // A damaged or encrypted attachment must not abort the library scan.
          if (generation != _generation) return;
          _unreadable.add(sha);
          debugPrint('Could not extract PDF references: $e');
        }
        if (generation != _generation) return;
        completed++;
        if (sha == _priority ||
            pending.isEmpty ||
            texts.length >= 8 ||
            timer.elapsedMilliseconds >= 600) {
          if (texts.isNotEmpty) {
            final batch = await _repo.libraryCitations(texts: texts);
            if (generation != _generation) return;
            _merge(batch);
            texts.clear();
          }
          timer.reset();
          if (pending.isNotEmpty) notifyListeners();
        }
      }
    } catch (e) {
      if (generation != _generation) return;
      failed = true;
      debugPrint('Could not analyze library citations: $e');
    } finally {
      if (generation == _generation) {
        busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
