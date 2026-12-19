import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/widgets/canvas_painters.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });

  Future<PdfDocument> export(CanvasViewModel vm) async {
    PdfDocument? result;
    File? temp;
    await vm.exportPdf((file, name) async {
      temp = file;
      result = await PdfDocument.openData(await file.readAsBytes());
      return Uri.file(name);
    });
    expect(result, isNotNull, reason: vm.toastMessage);
    expect(temp!.existsSync(), isFalse);
    expect(vm.toastMessage, 'PDF 已导出');
    return result!;
  }

  test('PDF export fits infinite ink outside the viewport, preserves pressure and cleans up on cancel', () async {
    final dir = Directory.systemTemp.createTempSync('paste_export_');
    final ffi = PasteFfiService.open(dir.path);
    final vm = CanvasViewModel(
      item: const LiteratureItem(
        id: 'standalone',
        title: 'A/B.pdf',
        itemType: ItemType.note,
      ),
      pdfPath: null,
      repository: CanvasRepository(ffi: ffi),
      clipboardService: ClipboardImageService(),
    );
    addTearDown(() {
      vm.dispose();
      ffi.dispose();
      return deletePdfFixture(dir);
    });
    const size = ui.Size(420, 580);
    await vm.initialize(size, 1);
    vm.setPressureEnabled(true);
    vm.setPenWidth(12);
    vm.setPenColor(0xffff0000);
    vm.beginStroke(const ui.Offset(-340, -150), pressure: .1);
    for (var i = 1; i <= 80; i++) {
      vm.appendStrokePoint(
        ui.Offset(-340 + i * 5.0, -150),
        pressure: i < 40 ? .1 : 1,
      );
    }
    await vm.endStroke();
    vm.panBy(const ui.Offset(1500, 1200), size);
    final doc = await export(vm);
    try {
      expect(doc.pages, hasLength(1));
      final p = doc.pages.single;
      expect(p.width, inInclusiveRange(448, 510));
      expect(p.height, inInclusiveRange(48, 110));
      final image = (await p.render())!;
      int redPixels(double fraction) {
        final column = (fraction * image.width).floor();
        var count = 0;
        for (var y = 0; y < image.height; y++) {
          final offset = (y * image.width + column) * 4;
          if (image.pixels[offset + 2] > 220 &&
              image.pixels[offset + 1] < 100) {
            count++;
          }
        }
        return count;
      }

      expect(redPixels(.2), greaterThan(2));
      expect(redPixels(.8), greaterThan(redPixels(.2) * 1.5));
      image.dispose();
    } finally {
      await doc.dispose();
    }
    vm.clearToast();
    File? pending;
    String? suggested;
    await vm.exportPdf((file, name) async {
      pending = file;
      suggested = name;
      return null;
    });
    expect(suggested, 'A_B.pdf');
    expect(pending!.existsSync(), isFalse);
    expect(vm.toastMessage, isNull);
    expect(vm.canExport, isTrue);
    // No debounce wait: the current text must be saved before the snapshot.
    await vm.createNoteAtScreen(
      const ui.Offset(150, 150),
      format: NoteFormat.markdown,
    );
    vm.updateEditingNoteContent(vm.editingNoteId!, 'Pending **markdown**');
    final edited = await export(vm);
    expect(
      (await edited.pages.single.loadText())?.fullText,
      contains('Pending'),
    );
    await edited.dispose();
  });

  test(
    'Fast scrolling cancels obsolete pages and sharpens the final preview',
    () async {
      const size = ui.Size(960, 240);
      final dir = Directory.systemTemp.createTempSync('paste_scroll_');
      final ffi = PasteFfiService.open(dir.path);
      final library = LibraryRepository(ffi: ffi);
      final paper = await library.seedDemoWorkspace();
      final vm = CanvasViewModel(
        item: paper,
        pdfPath: library.resolvePdfPath(paper.pdfSha256),
        repository: CanvasRepository(ffi: ffi),
        clipboardService: ClipboardImageService(),
      );
      addTearDown(() {
        vm.dispose();
        ffi.dispose();
        return deletePdfFixture(dir);
      });

      await vm.initialize(size, 1);
      expect(vm.pdfDoc!.pages, hasLength(2));
      vm.fitReadingView(size);
      final first = vm.layout.pages.first.pdfWorldRect;
      final last = vm.layout.pages.last.pdfWorldRect;
      void scrollTo(double top) {
        vm.panBy(ui.Offset(0, -vm.worldToScreen(0, top).dy), size);
      }

      // Leave and reenter the same render window while earlier requests are
      // still running. Keep the previous page warm without moving the camera.
      for (var i = 0; i < 6; i++) {
        scrollTo(first.y);
        scrollTo(last.maxY - 240);
      }
      final finalPan = vm.pan;
      final widths = <int>{};
      void recordWidth() {
        final image = vm.pdfImageForPage(1);
        if (image != null) widths.add(image.width);
      }

      vm.viewportRepaint.addListener(recordWidth);
      for (var i = 0; i < 200 && widths.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      vm.viewportRepaint.removeListener(recordWidth);
      expect(widths, hasLength(2));
      expect(widths.last, greaterThan(widths.first));
      for (var i = 0; i < 200 && vm.pdfImageForPage(0) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final previous = vm.pdfImageForPage(0);
      expect(previous, isNotNull);
      expect(vm.pdfImageForPage(1)!.width, widths.last);
      expect(vm.currentVisiblePage(size), 1);
      expect(vm.pan, finalPan);
      scrollTo(first.y);
      expect(vm.pdfImageForPage(0), same(previous));
    },
  );

  test(
    'Attaching a PDF after inserting a sheet keeps every source page',
    () async {
      final dir = Directory.systemTemp.createTempSync('paste_pages_attach_');
      final ffi = PasteFfiService.open(dir.path);
      addTearDown(() {
        ffi.dispose();
        return deletePdfFixture(dir);
      });
      final library = LibraryRepository(ffi: ffi);
      final repo = CanvasRepository(ffi: ffi);
      final demo = await library.seedDemoWorkspace();
      final paper = await library.upsertItem(
        const LiteratureItem(id: 'draft', title: 'Draft'),
      );
      final initial = await repo.editPage(
        paper.id,
        sourceCount: 1,
        pageId: 'source:0',
        action: PageAction.insertAfter,
      );
      final linked = await library.attachPdf(
        paper.id,
        library.resolvePdfPath(demo.pdfSha256)!,
      );
      expect(linked.pageCount, 2);
      final loaded = await repo.loadCanvas(paper.id);
      expect(loaded.pages.map((p) => p.id), [
        'source:0',
        initial.pages.last.id,
        'source:1',
      ]);
      final saved = await repo.editPage(
        paper.id,
        sourceCount: 2,
        pageId: 'source:1',
        action: PageAction.insertBefore,
      );
      expect(saved.pages.map((p) => p.isBlank), [false, true, true, false]);
    },
  );

  test(
    'PDF pages, annotations and search results follow edits across restart',
    () async {
      const size = ui.Size(480, 480);
      final dir = Directory.systemTemp.createTempSync('paste_pages_');
      var ffi = PasteFfiService.open(dir.path);
      addTearDown(() {
        ffi.dispose();
        return deletePdfFixture(dir);
      });
      final library = LibraryRepository(ffi: ffi);
      final repo = CanvasRepository(ffi: ffi);
      final paper = await library.seedDemoWorkspace();
      final file = File(library.resolvePdfPath(paper.pdfSha256)!);
      final original = file.readAsBytesSync();
      final vm = CanvasViewModel(
        item: paper,
        pdfPath: file.path,
        repository: repo,
        clipboardService: ClipboardImageService(),
      );
      try {
        await vm.initialize(size, 1);
        expect(vm.pdfDoc?.pages, hasLength(2), reason: vm.toastMessage);
        await vm.updateSheetConfig(
          const SheetConfig(bgPattern: PaperBackground.plain),
        );
        await vm.editPage(vm.layout.pages.first, PageAction.insertBefore, size);
        expect(vm.layout.pages.map((p) => p.pdfIndex), [null, 0, 1]);
        expect(vm.canvas.highlights.single.pageIndex, 1);
        expect(vm.canvas.notes.every((n) => n.anchor.pageIndex == 1), isTrue);
        expect(
          (await library.fullTextSearch('Fokker-Planck')).first.pageIndex,
          1,
        );
        expect(vm.currentVisiblePage(size), 0);

        // Render the blank sheet while the PDF is open. There must be no
        // central white PDF rectangle, text or rendering placeholder.
        final recorder = ui.PictureRecorder();
        SpatialPaperAndInkPainter(vm: vm).paint(ui.Canvas(recorder), size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(480, 480);
        final pixels = (await image.toByteData())!;
        image.dispose();
        picture.dispose();
        for (var y = 80; y < 420; y += 5) {
          for (var x = 30; x < 450; x += 5) {
            expect(pixels.getUint32(4 * (y * 480 + x)), 0xfcfbf9ff);
          }
        }

        vm.setTool(CanvasTool.pen);
        vm.beginStroke(const ui.Offset(120, 140), pressure: .4);
        await vm.endStroke();
        await vm.createNoteAtScreen(
          const ui.Offset(120, 180),
          format: NoteFormat.typst,
        );
        final note = vm.editingNote!;
        expect(note.content, isEmpty);
        vm.updateEditingNoteContent(note.id, r'UniqueFormula $x^2$');
        final icon = File('branding/drawable-nodpi/paste_icon.png');
        await vm.addImageFile(icon.absolute.path, size);
        await vm.editPage(vm.layout.pages.first, PageAction.insertBefore, size);
        expect(vm.canvas.images.single.pageIndex, 1);
        expect(vm.canvas.strokes.single.pageIndex, 1);
        expect(vm.notesForPage(1).single.content, contains('UniqueFormula'));
        expect(vm.canvas.highlights.single.pageIndex, 2);
        vm.jumpToPage(3, size);
        for (var i = 0; i < 200 && vm.pdfImageForPage(1) == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(vm.pdfImageForPage(1), isNotNull);
        expect(vm.currentVisiblePage(size), 3);
        final annotated = await export(vm);
        try {
          expect(annotated.pages, hasLength(4));
          expect(
            annotated.pages.first.width,
            closeTo(vm.layout.pages.first.sheetWorldRect.w, .1),
          );
          expect(
            (await annotated.pages[0].loadText())?.fullText ?? '',
            isEmpty,
          );
          expect(
            (await annotated.pages[1].loadText())?.fullText,
            contains('UniqueFormula'),
          );
          expect(await annotated.pages[1].loadImages(), isNotEmpty);
          expect(
            (await annotated.pages[2].loadText())?.fullText,
            contains('Reverse-Time'),
          );
          expect(
            (await annotated.pages[3].loadText())?.fullText,
            contains('Hutchinson'),
          );
        } finally {
          await annotated.dispose();
        }
        final hits = await library.fullTextSearch('Hutchinson');
        expect(hits.singleWhere((hit) => hit.source == 'pdf').pageIndex, 3);
        await vm.editPage(vm.layout.pages[1], PageAction.delete, size);
        expect(vm.canvas.strokes, isEmpty);
        expect(vm.canvas.images, isEmpty);
        expect(await library.fullTextSearch('UniqueFormula'), isEmpty);
        expect(vm.canUndo, isFalse);
        await vm.editPage(vm.layout.pages.last, PageAction.delete, size);
        expect(await library.fullTextSearch('Hutchinson'), isEmpty);
        expect(vm.layout.pages.map((p) => p.pdfIndex), [null, 0]);
        expect(vm.pdfDoc!.pages, hasLength(2));
        final reduced = await export(vm);
        expect(reduced.pages, hasLength(2));
        expect(
          (await reduced.pages.last.loadText())?.fullText,
          isNot(contains('Hutchinson')),
        );
        await reduced.dispose();
      } finally {
        vm.dispose();
      }
      ffi.dispose();
      ffi = PasteFfiService.open(dir.path);
      final reopened = await CanvasRepository(ffi: ffi).loadCanvas(paper.id);
      expect(reopened.pages.map((p) => p.isBlank), [true, false]);
      expect(reopened.highlights.single.pageIndex, 1);
      expect(reopened.notes.every((n) => n.anchor.pageIndex == 1), isTrue);
      expect(
        (await LibraryRepository(ffi: ffi).getItem(paper.id))!.pageCount,
        2,
      );
      expect(file.readAsBytesSync(), original);
    },
  );
}
