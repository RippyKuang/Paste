import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'End-to-end Dart <-> Rust FFI: demo vault, trash/restore, custom canvas size, FTS5 & offline Typst GPU decode',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'paste_dart_ffi_test_',
      );
      final ffi = PasteFfiService.open(tempDir.path);
      try {
        final libRepo = LibraryRepository(ffi: ffi);
        final canvasRepo = CanvasRepository(ffi: ffi);

        // 1. Seed demo workspace & verify Zotero creator display formatting
        final demo = await libRepo.seedDemoWorkspace();
        expect(demo.title, contains('Score-Based Generative Modeling'));
        expect(demo.collectionIds.length, 2);
        expect(demo.zoteroCreatorDisplay, 'Song 等');
        expect(demo.pdfSha256, isNotNull);

        const singleAuthor = LiteratureItem(
          id: 'a1',
          title: 'Optimal Control',
          authors: [Author(given: 'Anil', family: 'Rao')],
        );
        expect(singleAuthor.zoteroCreatorDisplay, 'Rao');
        const twoAuthors = LiteratureItem(
          id: 'a2',
          title: 'Minimum Snap',
          authors: [
            Author(given: 'Daniel', family: 'Mellinger'),
            Author(given: 'Vijay', family: 'Kumar'),
          ],
        );
        expect(twoAuthors.zoteroCreatorDisplay, 'Mellinger 和 Kumar');

        final pdfPath = libRepo.resolvePdfPath(demo.pdfSha256);
        expect(pdfPath, isNotNull);
        expect(File(pdfPath!).existsSync(), isTrue);

        // 2. Verify Trash & Restore workflow
        await libRepo.deleteItem(demo.id);
        final trashed = await libRepo.listTrashedItems();
        expect(trashed.any((i) => i.id == demo.id), isTrue);
        await libRepo.restoreItem(demo.id);
        final trashedAfter = await libRepo.listTrashedItems();
        expect(trashedAfter.any((i) => i.id == demo.id), isFalse);

        // 3. Verify Zotero-style collection tree & FTS5 search
        final tree = await libRepo.getCollectionTree();
        expect(tree.length, 2);
        final hits = await libRepo.fullTextSearch('Fokker-Planck');
        expect(hits, isNotEmpty);
        expect(hits.first.source, 'note');

        // 4. Verify Custom Canvas Size & Infinite mode persistence + coordinate invariance
        const customCfg = SheetConfig(
          sizeMode: CanvasSizeMode.customSize,
          presetName: 'ultrawide',
          customWidthPt: 2400.0,
          customHeightPt: 1200.0,
          pdfAnchorXRatio: 0.2,
          bgPattern: PaperBackground.engineeringGrid,
        );
        await canvasRepo.setSheetConfig(demo.id, customCfg);
        final reloadedCustom = await canvasRepo.loadCanvas(demo.id);
        expect(reloadedCustom.sheetConfig.sizeMode, CanvasSizeMode.customSize);
        expect(reloadedCustom.sheetConfig.customWidthPt, closeTo(2400.0, 0.1));
        expect(reloadedCustom.sheetConfig.customHeightPt, closeTo(1200.0, 0.1));
        expect(
          reloadedCustom.sheetConfig.bgPattern,
          PaperBackground.engineeringGrid,
        );

        final metrics = const [
          PdfPageMetrics(pageIndex: 0, widthPt: 516, heightPt: 729),
        ];
        final layoutCustom = DocumentLayout.compute(metrics, customCfg);
        expect(layoutCustom.pages.first.sheetWorldRect.w, closeTo(2400.0, 0.1));
        final wPt = layoutCustom.pageLocalToWorld(0, 620.0, 210.0)!;
        final back = layoutCustom.worldToPageLocal(wPt.dx, wPt.dy)!;
        expect(back.localX, closeTo(620.0, 0.01));
        expect(back.localY, closeTo(210.0, 0.01));

        await canvasRepo.setSheetConfig(
          demo.id,
          customCfg.copyWith(sizeMode: CanvasSizeMode.infinite),
        );
        final reloadedInf = await canvasRepo.loadCanvas(demo.id);
        expect(reloadedInf.sheetConfig.sizeMode, CanvasSizeMode.infinite);

        // 5. Verify offline native high-DPI Typst RGBA render -> Flutter ui.Image
        final typstNote = reloadedInf.notes.firstWhere(
          (n) => n.format == NoteFormat.typst,
        );
        final rendered = await canvasRepo.renderNoteBlock(
          format: typstNote.format,
          source: typstNote.content,
          preamble: reloadedInf.preamble,
          widthPt: typstNote.anchor.widthPt,
          dpiScale: 4.5,
        );
        expect(
          rendered.ok,
          isTrue,
          reason:
              'diagnostics: ${rendered.diagnostics.map((d) => d.message).toList()}',
        );
        expect(rendered.image, isNotNull);
        expect(rendered.widthPx, greaterThan(1100));
        expect(rendered.heightPx, greaterThan(300));
        rendered.image?.dispose();

        // 5b. Verify Zotero auto-detection FFI endpoint
        final zoteroInfo = await libRepo.detectZotero();
        if (zoteroInfo.found) {
          expect(zoteroInfo.path, isNotNull);
          expect(
            File('${zoteroInfo.path}/zotero.sqlite').existsSync(),
            isTrue,
          );
        }

        // 6. Verify stroke roundtrip persistence
        final stroke = StrokeModel(
          id: 'test_stroke_1',
          pageIndex: 0,
          tool: StrokeTool.fountain,
          colorArgb: 0xFFDC2626,
          baseWidthPt: 2.0,
          opacity: 1.0,
          points: const [
            StrokePoint(x: 540, y: 120, pressure: 0.4),
            StrokePoint(x: 620, y: 145, pressure: 0.85, dtMs: 12),
          ],
          bbox: const RectPt(x: 538, y: 118, w: 84, h: 29),
        );
        await canvasRepo.upsertStroke(demo.id, stroke);
        final reloaded = await canvasRepo.loadCanvas(demo.id);
        expect(reloaded.strokes.length, 1);
        expect(reloaded.strokes.first.points.length, 2);
      } finally {
        ffi.dispose();
        await tempDir.delete(recursive: true);
      }
    },
  );
}
