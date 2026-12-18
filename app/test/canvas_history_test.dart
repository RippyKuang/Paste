import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/canvas/widgets/canvas_painters.dart';
import 'package:pdfrx/pdfrx.dart' show Pdfrx, pdfrxFlutterInitialize;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });
  const size = Size(1120, 820);
  const item = LiteratureItem(id: 'history', title: 'History', pageCount: 1);
  late Directory dir;
  late PasteFfiService ffi;
  late CanvasRepository repo;
  late CanvasViewModel vm;

  CanvasViewModel create(LiteratureItem paper, [String? path]) =>
      CanvasViewModel(
        item: paper,
        pdfPath: path,
        repository: repo,
        clipboardService: ClipboardImageService(),
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paste_undo_');
    ffi = PasteFfiService.open(dir.path);
    repo = CanvasRepository(ffi: ffi);
  });
  tearDown(() {
    vm.dispose();
    ffi.dispose();
    dir.deleteSync(recursive: true);
  });
  Future<CanvasStateModel> saved() => repo.loadCanvas(vm.item.id);

  test('Mixed undo and redo preserve note edits, image data and stacking across page changes', () async {
    vm = create(item);
    await vm.initialize(size, 1);
    await vm.createNoteAtScreen(const Offset(210, 210));
    final id = vm.editingNoteId!;
    vm.updateEditingNoteContent(id, 'first');
    vm.updateEditingNoteContent(id, 'just typed');
    await vm.undo();
    expect(vm.editingNote, isNull);
    expect(vm.canUndo, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 170));
    expect((await saved()).notes, isEmpty);
    await vm.redo();
    expect((await saved()).notes.single.content, 'just typed');
    expect(vm.displayImageForNote(id), isNotNull);

    final old = vm.canvas.notes.single.anchor;
    vm.moveNoteLocally(id, const Offset(2, 5));
    vm.moveNoteLocally(id, const Offset(8, 10));
    await vm.commitNoteAnchor(id);
    await vm.undo();
    expect(vm.canvas.notes.single.anchor.xPt, old.xPt);
    await vm.redo();
    expect(vm.canvas.notes.single.anchor.xPt, old.xPt + 10);
    await vm.addImageFile(
      File('branding/drawable-nodpi/paste_icon.png').absolute.path,
      size,
    );
    final img = vm.canvas.images.single;
    vm.resizeImageLocally(img.id, const Offset(-70, 0));
    await vm.commitImage(img.id);
    await vm.undo();
    expect((await saved()).images.single.widthPt, closeTo(img.widthPt, .001));
    await vm.undo();
    expect(vm.selectedImageId, isNull);
    expect((await saved()).images, isEmpty);
    await vm.editPage(vm.layout.pages.first, PageAction.insertBefore, size);
    await vm.redo();
    expect((await saved()).images.single.pageIndex, 1);
    expect(vm.decodedImageFor(vm.canvas.images.single), isNotNull);
    await vm.redo();
    expect(vm.canvas.images.single.widthPt, img.widthPt - 70);
    await vm.deleteImage(img.id);
    await vm.deleteNote(id);
    await vm.undo();
    expect((await saved()).notes.single.anchor.pageIndex, 1);
    await vm.undo();
    expect((await saved()).images.single.imgSha256, img.imgSha256);
    vm.setTool(CanvasTool.pen);
    vm.beginStroke(const Offset(180, 200), pressure: .5);
    await vm.endStroke();
    expect(vm.canRedo, isFalse);
    await vm.undo();
    await vm.editPage(vm.layout.pages.last, PageAction.delete, size);
    expect(vm.canUndo, isFalse);
    expect(vm.canRedo, isTrue);
    await vm.redo();
    expect((await saved()).strokes.single.pageIndex, 0);
  });

  test('PDF text and margin note form one edit, with independent deletion and link undo', () async {
    final library = LibraryRepository(ffi: ffi);
    final demo = await library.seedDemoWorkspace();
    vm = create(demo, library.resolvePdfPath(demo.pdfSha256));
    await vm.initialize(size, 1);
    vm.setTool(CanvasTool.textSelect);
    final page = vm.pdfDoc!.pages.first;
    final raw = (await page.loadText())!;
    Offset position(int index) {
      final glyph = raw.charRects[index];
      final p = vm.layout.pageLocalToWorld(
        0,
        (glyph.left + glyph.right) / 2,
        page.height - (glyph.top + glyph.bottom) / 2,
      )!;
      return vm.worldToScreen(p.dx, p.dy);
    }

    final first = raw.fullText.indexOf('data is easy');
    final last = raw.fullText.indexOf('slowly injecting') + 15;
    expect(first, isNonNegative);
    for (var i = 0; i < 100 && vm.selectionDraft == null; i++) {
      vm.beginTextSelection(position(first));
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    vm.updateTextSelection(position(last));
    final selection = vm.selectionDraft!;
    expect(selection.text, startsWith('data is easy'));
    // Even when PDFium supplies tiny space glyphs, each line should be
    // highlighted continuously and share an edge with the next one.
    expect(selection.rects, hasLength(3));
    expect(selection.rects.first.maxY, closeTo(selection.rects[1].y, .001));
    expect(selection.rects[1].maxY, closeTo(selection.rects.last.y, .001));
    final notes = vm.canvas.notes.length;
    await vm.deriveFromSelectionInMargin();
    final note = vm.editingNote!;
    expect(vm.renderResultForNote(note.id)?.ok, isTrue);
    final mark = vm.canvas.highlights.last;
    expect(mark.linkedNoteId, note.id);
    await vm.undo();
    expect((await saved()).highlights, hasLength(1));
    expect(vm.canvas.notes, hasLength(notes));
    await vm.redo();
    expect((await saved()).notes, hasLength(notes + 1));
    await vm.deleteNote(note.id);
    expect((await saved()).highlights.last.linkedNoteId, isNull);
    await vm.undo();
    expect((await saved()).highlights.last.linkedNoteId, note.id);
    await vm.deleteHighlight(mark.id);
    expect((await saved()).notes, hasLength(notes + 1));
    await vm.undo();
    vm.selectHighlight(mark.id);
    await vm.deriveFromSelectionInMargin();
    expect(vm.editingNoteId, note.id);
    expect(vm.canvas.highlights, hasLength(2));
    vm.closeNoteEditor();
    vm.beginTextSelection(position(first));
    vm.updateTextSelection(position(first + 6));
    final second = (await vm.commitSelectionHighlight())!;
    await vm.undo();
    expect((await saved()).highlights, hasLength(2));
    await vm.redo();
    vm.selectHighlight(second.id);
    await vm.deriveFromSelectionInMargin();
    expect(vm.canvas.highlights, hasLength(3));
    expect(vm.canvas.notes, hasLength(notes + 2));
    await vm.undo();
    expect((await saved()).highlights.last.linkedNoteId, isNull);
    expect(vm.canvas.notes, hasLength(notes + 1));
  });

  Future<void> openScreen(WidgetTester tester, {Size view = size}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = view;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    vm = create(item);
    await tester.pumpWidget(
      MaterialApp(
        theme: PasteTheme.light(),
        home: Scaffold(
          body: SpatialCanvasScreen(viewModel: vm, onBackToLibrary: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Offset point(WidgetTester tester, double x, double y) {
    final viewport = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
    );
    final world = vm.layout.pageLocalToWorld(0, x, y)!;
    return tester.getTopLeft(viewport) + vm.worldToScreen(world.dx, world.dy);
  }

  Future<void> ctrl(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
  }) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  const highlight = HighlightModel(
    id: 'multiline',
    pageIndex: 0,
    selectedText: 'multi-line selection',
    rects: [
      RectPt(x: 160, y: 110, w: 270, h: 18),
      RectPt(x: 80, y: 128, w: 160, h: 18),
    ],
  );

  testWidgets(
    'Click a wrapped highlight to recolor, delete and restore with keyboard shortcuts',
    (tester) async {
      await repo.upsertHighlight(item.id, highlight);
      await openScreen(tester);
      Future<void> click(double x, double y) async {
        await tester.tapAt(
          point(tester, x, y),
          kind: ui.PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
      }

      await click(110, 119);
      expect(vm.selectedHighlightId, isNull);
      await click(110, 134);
      expect(vm.selectedHighlightId, highlight.id);
      expect(find.byTooltip('删除高亮'), findsOneWidget);
      await tester.tap(find.byTooltip('高亮颜色'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('绿色'));
      await tester.pumpAndSettle();
      final green = (await saved()).highlights.single.colorArgb;
      expect(green, isNot(highlight.colorArgb));
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect((await saved()).highlights.single.colorArgb, highlight.colorArgb);
      await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect((await saved()).highlights.single.colorArgb, green);
      await click(210, 122);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect((await saved()).highlights, isEmpty);
      expect(find.byTooltip('删除高亮'), findsNothing);
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect((await saved()).highlights.single.colorArgb, green);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await click(210, 122);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(vm.selectedHighlightId, isNull);
      expect(vm.tool, CanvasTool.textSelect);
      await click(210, 122);
      await tester.tap(find.byTooltip('删除高亮'));
      await tester.pumpAndSettle();
      expect((await saved()).highlights, isEmpty);
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect((await saved()).highlights.single.rects, hasLength(2));
      await ctrl(tester, LogicalKeyboardKey.keyY);
      expect((await saved()).highlights, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Canvas Ctrl+Z works with the note panel open and respects text-field undo',
    (tester) async {
      await openScreen(tester);
      await tester.runAsync(
        () => vm.createNoteAtScreen(const Offset(120, 190)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect((await saved()).notes, isEmpty);
      expect(find.byType(TextField), findsNothing);
      await ctrl(tester, LogicalKeyboardKey.keyY);
      final note = (await saved()).notes.single;
      vm.selectNote(note.id, openEditor: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      await tester.pump(const Duration(milliseconds: 650));
      await tester.enterText(find.byType(TextField), 'Edit in the text field');
      await tester.pump(const Duration(milliseconds: 650));
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect(vm.canvas.notes, hasLength(1));
      expect(vm.editingNote?.content, note.content);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(vm.editingNote, isNull);
      await tester.runAsync(
        () => vm.addImageFile(
          File('branding/drawable-nodpi/paste_icon.png').absolute.path,
          size,
        ),
      );
      await tester.pumpAndSettle();
      expect((await saved()).images, hasLength(1));
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect((await saved()).images, isEmpty);
      await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect((await saved()).images, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Phone highlight actions fit the viewport and dragging from a highlight pans',
    (tester) async {
      await repo.upsertHighlight(item.id, highlight);
      await openScreen(tester, view: const Size(360, 680));
      vm.setTool(CanvasTool.panSelect);
      vm.setFingerAction(FingerAction.pan);
      await tester.pump();
      final pan = vm.pan;
      await tester.dragFrom(point(tester, 170, 118), const Offset(-35, 15));
      await tester.pumpAndSettle();
      expect(vm.pan.dx, lessThan(pan.dx));
      expect(vm.selectedHighlightId, isNull);
      await tester.tapAt(point(tester, 110, 135));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除高亮'));
      await tester.pumpAndSettle();
      expect((await saved()).highlights, isEmpty);
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect((await saved()).highlights.single.id, highlight.id);
      vm.setFingerAction(FingerAction.erase);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
