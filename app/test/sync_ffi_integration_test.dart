import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/repositories/sync_repository.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/domain/models/sync_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Closing a vault waits for outstanding background calls', () async {
    final root = await Directory.systemTemp.createTemp('paste_worker_');
    final ffi = PasteFfiService.open(root.path);
    try {
      expect(SyncRepository(ffi: ffi).isRunning, isFalse);
      final calls = Future.wait([
        ffi.invokeInBackground('vault_info', {}),
        ffi.invokeInBackground('sync_get_status', {}),
      ]);
      ffi.dispose();
      expect(() => ffi.invoke('vault_info'), throwsA(isA<PasteFfiException>()));
      final replies = await calls;
      expect(replies[0]['root'], root.path);
      expect(replies[1]['isSyncing'], false);
    } finally {
      ffi.dispose();
      await root.delete(recursive: true);
    }
  });

  test(
    'Sync keeps identical note IDs on different canvases independent',
    () async {
      final root = await Directory.systemTemp.createTemp('paste_note_ids_');
      addTearDown(() => root.delete(recursive: true));
      final config = SyncConfigModel(
        mode: SyncMode.localDir,
        localDirPath: '${root.path}/shared',
        blobCachePolicy: BlobCachePolicy.full,
      );

      // Old installations seeded separate papers with the same fixed note IDs.
      Future<String> seedAndSync(String device) async {
        final ffi = PasteFfiService.open('${root.path}/$device');
        try {
          final item = await LibraryRepository(ffi: ffi).seedDemoWorkspace();
          final sync = SyncRepository(ffi: ffi);
          await sync.saveConfig(config);
          await sync.runSyncBlocking();
          return item.id;
        } finally {
          ffi.dispose();
        }
      }

      final first = await seedAndSync('desktop');
      final second = await seedAndSync('laptop');
      expect(first, isNot(second));

      final tablet = PasteFfiService.open('${root.path}/tablet');
      addTearDown(tablet.dispose);
      final sync = SyncRepository(ffi: tablet);
      final library = LibraryRepository(ffi: tablet);
      final canvas = CanvasRepository(ffi: tablet);
      await sync.saveConfig(config);
      await sync.runSyncBlocking();
      Future<void> checkHits(List<String> items) async {
        // Short queries use SQLite LIKE. Longer queries use the FTS5 index.
        for (final query in ['备忘', '推导备忘']) {
          final hits = await library.fullTextSearch(query);
          expect(hits.map((hit) => hit.itemId), unorderedEquals(items));
          expect(hits.every((hit) => hit.blockId == 'demo_note_typst'), isTrue);
        }
      }

      await checkHits([first, second]);
      await canvas.deleteNote(first, 'demo_note_typst');
      await sync.runSyncBlocking();
      await checkHits([second]);
      final other = await canvas.loadCanvas(second);
      expect(other.notes.map((note) => note.id), contains('demo_note_typst'));
    },
  );

  test(
    'End-to-end Dart <-> Rust FFI multi-device incremental sync & concurrent CRDT merge',
    () async {
      final rootDir = await Directory.systemTemp.createTemp(
        'paste_sync_ffi_test_',
      );
      final vaultADir = Directory('${rootDir.path}/vault_a')..createSync();
      final vaultBDir = Directory('${rootDir.path}/vault_b')..createSync();
      final remoteDir = Directory('${rootDir.path}/PasteLibrary')..createSync();

      final ffiA = PasteFfiService.open(vaultADir.path);
      final ffiB = PasteFfiService.open(vaultBDir.path);
      try {
        final libA = LibraryRepository(ffi: ffiA);
        final canvasA = CanvasRepository(ffi: ffiA);
        final syncA = SyncRepository(ffi: ffiA);

        final libB = LibraryRepository(ffi: ffiB);
        final canvasB = CanvasRepository(ffi: ffiB);
        final syncB = SyncRepository(ffi: ffiB);

        final sharedCfg = SyncConfigModel(
          mode: SyncMode.localDir,
          localDirPath: remoteDir.path,
          exportOpenMirror: true,
          blobCachePolicy: BlobCachePolicy.full,
        );

        final statusA = await syncA.saveConfig(sharedCfg);
        final statusB = await syncB.saveConfig(sharedCfg);
        expect(statusA.isConfigured, isTrue);
        expect(statusB.isConfigured, isTrue);

        // 1. Device A seeds demo workspace and pushes to shared remote
        final demo = await libA.seedDemoWorkspace();
        final inserted = await canvasA.editPage(
          demo.id,
          sourceCount: demo.pageCount,
          pageId: 'source:1',
          action: PageAction.insertAfter,
        );
        final pushA1 = await syncA.runSyncBlocking();
        expect(pushA1.catalogOpsPushed, greaterThanOrEqualTo(1));
        expect(pushA1.canvasOpsPushed, greaterThanOrEqualTo(1));
        expect(pushA1.blobsUploaded, greaterThanOrEqualTo(1));
        expect(pushA1.uploadedBytes, greaterThan(0));
        expect(pushA1.filesUploaded, greaterThanOrEqualTo(pushA1.blobsUploaded));
        expect(File('${remoteDir.path}/manifest.json').existsSync(), isTrue);
        expect(
          File('${remoteDir.path}/exports/library.bib').existsSync(),
          isTrue,
        );

        // 2. Device B pulls full library, PDF blob, and canvas annotations
        final pullB1 = await syncB.runSyncBlocking();
        expect(pullB1.pulledAnyChanges, isTrue);
        expect(pullB1.blobsDownloaded, greaterThanOrEqualTo(1));
        expect(pullB1.downloadedBytes, greaterThan(0));
        final storage = await syncB.manageStorage();
        expect(storage.totalFiles, greaterThanOrEqualTo(1));
        expect(storage.unusedPdfs, 0);
        final idle = await syncB.runSyncBlocking();
        expect(idle.exportsWritten, 0);
        expect(idle.uploadedBytes, 0);

        final treeB = await libB.getCollectionTree();
        expect(treeB.length, 2);
        final itemB = await libB.getItem(demo.id);
        expect(itemB, isNotNull);
        expect(itemB!.title, demo.title);
        expect(itemB.pdfSha256, demo.pdfSha256);

        final pdfPathB = libB.resolvePdfPath(itemB.pdfSha256);
        expect(pdfPathB, isNotNull);
        expect(File(pdfPathB!).existsSync(), isTrue);

        final canvasStateB = await canvasB.loadCanvas(demo.id);
        expect(canvasStateB.notes.length, greaterThanOrEqualTo(2));
        expect(canvasStateB.pages.last.id, inserted.pages.last.id);
        expect(canvasStateB.pages.last.isBlank, isTrue);

        // 3. Concurrent offline edits on Device A and Device B
        // Device B (tablet): stars item + adds stylus ink stroke
        await libB.setItemStarred(demo.id, true);
        await libB.setItemReadingStatus(demo.id, ReadingStatus.reproduced);
        const tabletStroke = StrokeModel(
          id: 'tablet_stroke_sync_1',
          pageIndex: 2,
          tool: StrokeTool.pen,
          colorArgb: 0xFF2563EB,
          baseWidthPt: 2.2,
          opacity: 1.0,
          points: [
            StrokePoint(x: 560, y: 200, pressure: 0.45),
            StrokePoint(x: 640, y: 230, pressure: 0.80, dtMs: 10),
          ],
          bbox: RectPt(x: 558, y: 198, w: 84, h: 34),
        );
        await canvasB.upsertStroke(demo.id, tabletStroke);

        // Device A (desktop): adds a new tag + new Typst derivation note
        await libA.upsertTag(const TagModel(id: 'tag_sde', name: 'SDE', color: '#7C3AED'));
        await libA.setItemTag(demo.id, 'tag_sde', attached: true);
        final desktopNote = NoteBlockModel(
          id: 'desktop_note_sync_1',
          format: NoteFormat.typst,
          anchor: const SpatialAnchor(
            pageIndex: 0,
            xPt: 560,
            yPt: 420,
            widthPt: 280,
          ),
          content: r'= Sync Derivation\n$ dif x = f(x, t) dif t + g(t) dif w $',
          createdAt: 100,
          updatedAt: 100,
        );
        await canvasA.upsertNote(demo.id, desktopNote);
        await canvasA.editPage(
          demo.id,
          sourceCount: demo.pageCount,
          pageId: 'source:0',
          action: PageAction.insertBefore,
        );

        // 4. Sync both ways and verify lossless convergence
        await syncA.runSyncBlocking();
        final mergeB = await syncB.runSyncBlocking();
        expect(mergeB.pulledAnyChanges, isTrue);
        final mergeA = await syncA.runSyncBlocking();
        expect(mergeA.pulledAnyChanges, isTrue);

        final finalItemA = (await libA.getItem(demo.id))!;
        final finalItemB = (await libB.getItem(demo.id))!;
        expect(finalItemA.starred, isTrue);
        expect(finalItemB.starred, isTrue);
        expect(finalItemA.readingStatus, ReadingStatus.reproduced);
        expect(finalItemB.readingStatus, ReadingStatus.reproduced);
        expect(finalItemA.tagIds, contains('tag_sde'));
        expect(finalItemB.tagIds, contains('tag_sde'));

        final finalCanvasA = await canvasA.loadCanvas(demo.id);
        final finalCanvasB = await canvasB.loadCanvas(demo.id);
        for (final state in [finalCanvasA, finalCanvasB]) {
          expect(state.pages.map((p) => p.isBlank), [true, false, false, true]);
          expect(state.strokes.single.pageIndex, 3);
          expect(state.notes.every((n) => n.anchor.pageIndex == 1), isTrue);
        }
        expect(
          finalCanvasA.strokes.any((s) => s.id == 'tablet_stroke_sync_1'),
          isTrue,
        );
        expect(
          finalCanvasB.strokes.any((s) => s.id == 'tablet_stroke_sync_1'),
          isTrue,
        );
        expect(
          finalCanvasA.notes.any((n) => n.id == 'desktop_note_sync_1'),
          isTrue,
        );
        expect(
          finalCanvasB.notes.any((n) => n.id == 'desktop_note_sync_1'),
          isTrue,
        );

        final finalStatusA = await syncA.getStatus();
        expect(finalStatusA.lastSyncAtMs, isNotNull);
        expect(finalStatusA.lastError, isNull);
        expect(finalStatusA.lastReport, isNotNull);
      } finally {
        ffiA.dispose();
        ffiB.dispose();
        await rootDir.delete(recursive: true);
      }
    },
  );
}
