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

  Future<void> setSheetConfig(String itemId, SheetConfig config) async {
    _ffi.invoke('set_sheet_config', {
      'itemId': itemId,
      'config': config.toJson(),
    });
  }

  Future<void> setPreamble(String itemId, String preamble) async {
    _ffi.invoke('set_preamble', {'itemId': itemId, 'preamble': preamble});
  }

  Future<void> upsertStroke(String itemId, StrokeModel stroke) async {
    _ffi.invoke('upsert_stroke', {
      'itemId': itemId,
      'stroke': stroke.toJson(),
    });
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
    final raw =
        _ffi.invoke('upsert_note', {'itemId': itemId, 'note': note.toJson()})
            as Map<String, dynamic>;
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
    final raw =
        _ffi.invoke('upsert_image', {
              'itemId': itemId,
              'image': image.toJson(),
            })
            as Map<String, dynamic>;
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
    final raw =
        _ffi.invoke('get_blob_path', {
              'kind': 'img',
              'sha256': sha256,
              'ext': ext,
            })
            as Map<String, dynamic>;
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
