import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:pdfrx/pdfrx.dart';

import 'text_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Native reader imports, reopens, pans, zooms and renders a 120-page PDF offline', () async {
    final root = Directory.systemTemp.createTempSync('paste_native_');
    Pdfrx.cacheDirectoryPath = root.path;
    await pdfrxFlutterInitialize();
    final file = textPdf(root, '中文 测试文件', [
      for (var i = 0; i < 120; i++)
        ['Native document page ${i + 1}', 'Reader smoke check'],
    ]);
    final vault = Directory('${root.path}/vault')..createSync();
    final first = PasteFfiService.open(vault.path);
    final item = await LibraryRepository(ffi: first)
        .importPdf(file.path, fetchOnline: false);
    first.dispose();
    final ffi = PasteFfiService.open(vault.path);
    final repo = LibraryRepository(ffi: ffi);
    final saved = await repo.getItem(item.id);
    expect(saved?.pdfSha256, isNotNull);
    final path = repo.resolvePdfPath(saved!.pdfSha256);
    expect(File(path!).readAsBytesSync(), file.readAsBytesSync());
    final canvas = CanvasRepository(ffi: ffi);
    const note = NoteBlockModel(
      id: 'native-cache-test',
      format: NoteFormat.typst,
      anchor: SpatialAnchor(pageIndex: 0, xPt: 10, yPt: 30),
      content: r'Sample inline formula $x + y$',
    );
    await canvas.upsertNote(item.id, note);
    final vm = CanvasViewModel(
      item: saved,
      pdfPath: path,
      repository: canvas,
      clipboardService: ClipboardImageService(),
    );
    try {
      const size = Size(1200, 700);
      await vm.initialize(size, 1.25);
      expect(vm.toastMessage, isNull);
      expect(vm.sourcePages.length, 120);
      final initial = vm.displayImageForNote(note.id);
      expect(initial, isNotNull);
      await vm.renderAllNotes();
      expect(identical(vm.displayImageForNote(note.id), initial), isTrue);
      await vm.updatePreamble('#set text(size: 14pt)');
      expect(vm.displayImageForNote(note.id), isNotNull);
      expect(identical(vm.displayImageForNote(note.id), initial), isFalse);
      vm.jumpToPage(100, size);
      for (var i = 0; i < 30; i++) {
        vm.panBy(const Offset(0, -3), size);
        vm.zoomAt(const Offset(600, 245), 1.007, size);
      }
      final page = vm.currentVisiblePage(size);
      expect(page, 100);
      for (var i = 0; i < 150; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if ((vm.pdfImageForPage(page)?.width ?? 0) >= 1600) break;
      }
      expect(vm.pdfImageForPage(page)?.width, greaterThanOrEqualTo(1600));
      expect(
        (await vm.sourcePages[page]!.loadText())?.fullText,
        contains('page 101'),
      );

      // Switch tabs during a pinch followed by a pan. The hidden reader
      // should release its pages and defer typesetting until reactivated.
      await vm.renderAllNotes();
      final beforePinch = vm.displayImageForNote(note.id);
      expect(beforePinch, isNotNull);
      vm.zoomAndPanAt(
        const Offset(600, 245),
        2.5 / vm.zoom,
        const Offset(0, -4),
        size,
      );
      vm.panBy(const Offset(0, -3), size);
      vm.setReaderActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(vm.pdfImageForPage(page), isNull);
      expect(vm.highResTile, isNull);
      expect(vm.displayImageForNote(note.id), same(beforePinch));

      vm.setReaderActive(true);
      for (var i = 0; i < 150; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if ((vm.pdfImageForPage(page)?.width ?? 0) >= 1600 &&
            vm.displayImageForNote(note.id) != beforePinch) {
          break;
        }
      }
      expect(vm.currentVisiblePage(size), page);
      expect(vm.pdfImageForPage(page)?.width, greaterThanOrEqualTo(1600));
      expect(vm.displayImageForNote(note.id), isNotNull);
      expect(vm.displayImageForNote(note.id), isNot(same(beforePinch)));
    } finally {
      vm.dispose();
      ffi.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      root.deleteSync(recursive: true);
    }
  });
}
