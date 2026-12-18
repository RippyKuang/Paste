import 'dart:io';
import 'dart:typed_data';

import '../../domain/models/canvas_models.dart';
import '../services/paste_ffi_service.dart';

class CanvasRepository {
  CanvasRepository({required this._ffi});

  final PasteFfiService _ffi;

  Future<CanvasStateModel> loadCanvas(String itemId) async {
    final raw =
        _ffi.invoke('get_canvas', {'itemId': itemId}) as Map<String, dynamic>;
    return CanvasStateModel.fromJson(raw);
  }

  Future<CanvasStateModel> editPage(
    String itemId, {
    required int sourceCount,
    required String pageId,
    required PageAction action,
  }) async {
    final raw = _ffi.invoke('edit_page', {
      'itemId': itemId,
      'sourceCount': sourceCount,
      'pageId': pageId,
      'action': action.name,
    }) as Map<String, dynamic>;
    return CanvasStateModel.fromJson(raw);
  }

  Future<CanvasStateModel> insertPdfs(
    String itemId, {
    required int sourceCount,
    required String after,
    required List<(String, int)> files,
  }) async {
    final raw = await _ffi.invokeInBackground('insert_pdfs', {
      'itemId': itemId,
      'sourceCount': sourceCount,
      'after': after,
      'files': [
        for (final (path, count) in files) [path, count],
      ],
    }) as Map<String, dynamic>;
    return CanvasStateModel.fromJson(raw);
  }

  String? localPdfPath(String sha) {
    final info = _ffi.invoke('get_blob_path', {'kind': 'pdf', 'sha256': sha});
    return info['exists'] == true ? info['path'] as String : null;
  }

  Future<CanvasStateModel> editPages(
    String itemId, {
    required int sourceCount,
    required Set<String> pageIds,
    required PageBatchAction action,
    String? before,
  }) async {
    final raw = _ffi.invoke('edit_pages', {
      'itemId': itemId,
      'sourceCount': sourceCount,
      'batch': {
        'action': action.name,
        'pageIds': pageIds.toList(),
        'before': before,
      },
    }) as Map<String, dynamic>;
    return CanvasStateModel.fromJson(raw);
  }

  Future<void> setSheetConfig(String itemId, SheetConfig config) async {
    _ffi.invoke('set_sheet_config', {
      'itemId': itemId,
      'config': config.toJson(),
    });
  }

  Future<T> withExportedPdf<T>({
    required String itemId,
    required String title,
    required String? pdfPath,
    required DocumentLayout layout,
    Set<String>? selectedIds,
    required Future<T> Function(File file) save,
  }) async {
    Map<String, dynamic> describePage(PageLayout page) {
      final paper = page.localSheetRect;
      return {
        'id': page.id,
        'paper': {
          'x': paper.left,
          'y': paper.top,
          'w': paper.width,
          'h': paper.height,
        },
        'pdfIndex': page.pdfIndex,
        'pdfWidth': page.pdfWorldRect.w,
        'pdfHeight': page.pdfWorldRect.h,
      };
    }

    final temp = await Directory.systemTemp.createTemp('paste_pdf_');
    final file = File.fromUri(temp.uri.resolve('canvas.pdf'));
    try {
      _ffi.invoke('start_pdf_export', {
        'itemId': itemId,
        'pdfPath': pdfPath,
        'output': file.path,
        'layout': {
          'title': title,
          'infinite': layout.isInfinite,
          'selectedIds': ?selectedIds?.toList(),
          'pages': layout.pages.map(describePage).toList(),
        },
      });
      while (_ffi.invoke('poll_pdf_export') != true) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      return await save(file);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> setPreamble(String itemId, String preamble) async {
    _ffi.invoke('set_preamble', {'itemId': itemId, 'preamble': preamble});
  }

  Future<void> saveElement(String itemId, CanvasElement element) =>
      switch (element) {
        StrokeModel s => upsertStroke(itemId, s),
        NoteBlockModel n => upsertNote(itemId, n),
        HighlightModel h => upsertHighlight(itemId, h),
        ImageBlockModel i => upsertImage(itemId, i),
      };

  Future<void> deleteElement(String itemId, CanvasElement element) =>
      switch (element) {
        StrokeModel s => deleteStroke(itemId, s.id),
        NoteBlockModel n => deleteNote(itemId, n.id),
        HighlightModel h => deleteHighlight(itemId, h.id),
        ImageBlockModel i => deleteImage(itemId, i.id),
      };

  Future<void> upsertStroke(String itemId, StrokeModel stroke) async {
    _ffi.invoke('upsert_stroke', {'itemId': itemId, 'stroke': stroke.toJson()});
  }

  Future<void> deleteStroke(String itemId, String strokeId) async {
    _ffi.invoke('delete_stroke', {'itemId': itemId, 'strokeId': strokeId});
  }

  Future<void> upsertHighlight(String itemId, HighlightModel highlight) async {
    _ffi.invoke('upsert_highlight', {
      'itemId': itemId,
      'highlight': highlight.toJson(),
    });
  }

  Future<void> deleteHighlight(String itemId, String highlightId) async {
    _ffi.invoke('delete_highlight', {
      'itemId': itemId,
      'highlightId': highlightId,
    });
  }

  Future<NoteBlockModel> upsertNote(String itemId, NoteBlockModel note) async {
    final raw = _ffi.invoke('upsert_note', {
      'itemId': itemId,
      'note': note.toJson(),
    }) as Map<String, dynamic>;
    return NoteBlockModel.fromJson(raw);
  }

  Future<void> updateNoteAnchor(
    String itemId,
    String noteId,
    SpatialAnchor anchor,
  ) async {
    _ffi.invoke('update_note_anchor', {
      'itemId': itemId,
      'noteId': noteId,
      'anchor': anchor.toJson(),
    });
  }

  Future<void> deleteNote(String itemId, String noteId) async {
    _ffi.invoke('delete_note', {'itemId': itemId, 'noteId': noteId});
  }

  Future<({String sha256, String ext, String path})> putImageBytes(
    Uint8List bytes, {
    String ext = 'png',
  }) async {
    final raw = _ffi.putImageBytes(bytes, ext: ext);
    return (
      sha256: raw['sha256'] as String,
      ext: raw['ext'] as String,
      path: raw['path'] as String,
    );
  }

  Future<({String sha256, String ext, String path})> putImageFile(
    String path,
  ) async {
    final raw =
        _ffi.invoke('put_image_file', {'path': path}) as Map<String, dynamic>;
    return (
      sha256: raw['sha256'] as String,
      ext: raw['ext'] as String,
      path: raw['path'] as String,
    );
  }

  Future<ImageBlockModel> upsertImage(
    String itemId,
    ImageBlockModel image,
  ) async {
    final raw = _ffi.invoke('upsert_image', {
      'itemId': itemId,
      'image': image.toJson(),
    }) as Map<String, dynamic>;
    return ImageBlockModel.fromJson(raw);
  }

  Future<void> deleteImage(String itemId, String imageId) async {
    _ffi.invoke('delete_image', {'itemId': itemId, 'imageId': imageId});
  }

  Future<void> indexPdfPageText(
    String itemId,
    int pageIndex,
    String text,
  ) async {
    _ffi.invoke('index_pdf_page_text', {
      'itemId': itemId,
      'pageIndex': pageIndex,
      'text': text,
    });
  }

  String? resolveImagePath(String sha256, String ext) {
    final raw = _ffi.invoke('get_blob_path', {
      'kind': 'img',
      'sha256': sha256,
      'ext': ext,
    }) as Map<String, dynamic>;
    return raw['exists'] == true ? raw['path'] as String : null;
  }

  Future<TypstRenderResult> renderNoteBlock({
    required NoteFormat format,
    required String source,
    required String preamble,
    required double widthPt,
    required double dpiScale,
    bool darkMode = false,
  }) {
    return _ffi.renderTypstBlock(
      format: format,
      source: source,
      preamble: preamble,
      widthPt: widthPt,
      dpiScale: dpiScale,
      darkMode: darkMode,
    );
  }
}
