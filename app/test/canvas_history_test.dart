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

import 'pdf_fixture.dart';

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
    return deletePdfFixture(dir);
  });
  Future<CanvasStateModel> saved() => repo.loadCanvas(vm.item.id);

  test('Inline formulas keep the same ink as the full note, including fraction denominators', () async {
    vm = create(item);
    await vm.initialize(size, 1);

    Future<int> ink(ui.Image image) async {
      final rgba = (await image.toByteData())!.buffer.asUint8List();
      var sum = 0;
      for (var i = 3; i < rgba.length; i += 4) {
        sum += rgba[i];
      }
      image.dispose();
      return sum;
    }

    for (final (format, source) in [
      (NoteFormat.markdown, r'$\frac{1}{2}$'),
      (NoteFormat.typst, r'$1/2$'),
      (NoteFormat.markdown, r'$x^2_y$'),
      (NoteFormat.typst, '#text[gyp]'),
    ]) {
      final fragment = await vm.renderNoteFragment(format, source);
      final note = await repo.renderNoteBlock(
        format: format,
        source: source,
        preamble: '',
        widthPt: 340,
        dpiScale: 3,
      );
      final ratio = await ink(fragment.image!) / await ink(note.image!);
      // A change of subpixel alignment can change the antialiased edges.
      expect(ratio, closeTo(1, .08), reason: source);
    }
  });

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

  Finder getOutline() => find.byKey(const ValueKey('note-outline'));

  testWidgets(
    'Tab indents the focused note, keeping undo and the original selection',
    (tester) async {
      await openScreen(tester);
      await tester.runAsync(
        () => vm.createNoteAtScreen(const Offset(190, 210)),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final input = tester.widget<TextField>(field);
      final controller = input.controller!;

      Future<void> tab({bool shift = false}) async {
        if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(input.focusNode!.hasPrimaryFocus, isTrue);
        expect(vm.editingNote!.content, controller.text);
      }

      await tester.pump(const Duration(milliseconds: 650));
      await tab();
      expect(controller.text, '    ');
      expect(controller.selection.extentOffset, 4);
      await tester.pump(const Duration(milliseconds: 650));
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      expect(vm.editingNote!.content, isEmpty);
      await tab(shift: true);
      expect(controller.text, isEmpty);
      await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect(vm.editingNote!.content, '    ');

      const source = '- 父项\n- 子项🐈\n- 子项二\n- 末项';
      await tester.enterText(field, source);
      final first = source.indexOf('- 子项');
      final last = source.indexOf('- 末项');
      final original = TextSelection(baseOffset: last, extentOffset: first);
      controller.selection = original;
      await tab();
      expect(controller.text, '- 父项\n    - 子项🐈\n    - 子项二\n- 末项');
      expect(controller.selection.baseOffset, last + 8);
      expect(controller.selection.extentOffset, first + 4);
      final indented = controller.selection;
      controller.selection = const TextSelection.collapsed(offset: 0);
      final preview = controller.buildTextSpan(
        context: tester.element(field),
        withComposing: true,
      );
      expect(preview.toPlainText(), '- 父项\n    • 子项🐈\n    • 子项二\n• 末项');
      controller.selection = indented;
      await tab(shift: true);
      expect(controller.text, source);
      expect(controller.selection, original);

      await tester.enterText(field, '\t一\n  二');
      await tab(shift: true);
      expect(controller.text, '\t一\n二');
      controller.selection = const TextSelection.collapsed(offset: 1);
      await tab(shift: true);
      expect(controller.text, '一\n二');
      expect(controller.selection.extentOffset, 0);

      await tester.tap(find.text('Typst'));
      await tester.pumpAndSettle();
      await tester.enterText(field, '甲🐈乙');
      controller.selection = const TextSelection.collapsed(offset: 3);
      await tab();
      expect(controller.text, '甲🐈    乙');
      expect(controller.selection.extentOffset, 7);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(vm.editingNote, isNull);
      expect((await saved()).notes.single.content, '甲🐈    乙');
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'An inline note keeps the canvas width, supports dragging, and saves both dimensions',
    (tester) async {
      await openScreen(tester);
      final paper = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
      );
      final area = tester.getRect(paper);
      final outline = getOutline();
      const mouse = ui.PointerDeviceKind.mouse;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.tapAt(point(tester, 140, 180), kind: mouse);
      await tester.pumpAndSettle();
      expect(tester.getRect(paper), area);
      final id = vm.editingNoteId!;
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.getRect(outline).contains(tester.getCenter(field)), isTrue);
      final box = tester.widget<DecoratedBox>(outline);
      expect((box.decoration as BoxDecoration).color, isNull);
      await tester.enterText(field, '原位 **编辑**');
      await tester.pumpAndSettle();
      final start = tester.getRect(outline);
      final zoom = vm.zoom;
      final anchor = vm.editingNote!.anchor;
      await tester.dragFrom(
        start.bottomRight - const Offset(4, 4),
        const Offset(50, 72),
        kind: mouse,
      );
      await tester.pumpAndSettle();
      final resized = tester.getRect(outline);
      expect(resized.width - start.width, closeTo(50, 1));
      expect(resized.height - start.height, closeTo(72, 5));
      expect(vm.editingNote!.anchor.minHeightPt, greaterThan(60));
      final afterResize = vm.editingNote!.anchor;
      await tester.dragFrom(
        resized.topLeft + const Offset(48, 0),
        const Offset(22, 28),
        kind: mouse,
      );
      await tester.pumpAndSettle();
      final moved = tester.getRect(outline);
      expect(moved.left - resized.left, closeTo(22, 1));
      expect(moved.top - resized.top, closeTo(28, 1));
      expect(vm.editingNote!.content, '原位 **编辑**');
      await tester.tapAt(area.bottomRight - const Offset(25, 25), kind: mouse);
      await tester.pumpAndSettle();
      expect(outline, findsNothing);
      expect(field, findsNothing);
      final restored = (await saved()).notes.single;
      expect(restored.content, '原位 **编辑**');
      expect(restored.anchor.xPt, closeTo(anchor.xPt + 22 / zoom, .01));
      expect(restored.anchor.widthPt, closeTo(afterResize.widthPt, .01));
      expect(
        restored.anchor.minHeightPt,
        closeTo(afterResize.minHeightPt, .01),
      );
      await tester.tapAt(moved.center, kind: mouse);
      await tester.pumpAndSettle();
      expect(vm.selectedNoteId, id);
      expect(outline, findsOneWidget);
      expect(field, findsNothing);
      await tester.tapAt(moved.center, kind: mouse);
      await tester.pumpAndSettle();
      expect(vm.editingNoteId, id);
      await tester.tap(find.byTooltip('完成编辑'));
      await tester.pumpAndSettle();
      expect(vm.selectedNoteId, isNull);
      await tester.runAsync(vm.undo);
      await tester.pumpAndSettle();
      expect(vm.canvas.notes.single.anchor.xPt, anchor.xPt);
      await tester.runAsync(vm.undo);
      await tester.pumpAndSettle();
      expect(vm.canvas.notes.single.anchor.minHeightPt, 0);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Markdown and Typst render inside one field, preserving source offsets and IME composition',
    (tester) async {
      await openScreen(tester);
      await tester.runAsync(
        () => vm.createNoteAtScreen(const Offset(190, 210)),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final controller = tester.widget<TextField>(field).controller!;
      final expression = find.descendant(
        of: field,
        matching: find.byType(RawImage),
      );
      const markdown =
          '# 推导\n**Bold** and 🐈\n'
          r'$$\sum_{i=1}^n i$$';
      await tester.enterText(field, markdown);
      await tester.pump();
      Future<void> settleExpression() async {
        await tester.pump(const Duration(milliseconds: 160));
        for (int i = 0; i < 25 && expression.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump();
        }
        expect(expression, findsOneWidget);
        expect(
          tester.getRect(getOutline()).contains(tester.getCenter(expression)),
          isTrue,
        );
      }

      await settleExpression();
      TextSpan spans() => controller.buildTextSpan(
        context: tester.element(field),
        style: const TextStyle(fontSize: 12),
        withComposing: true,
      );
      expect(
        spans().toPlainText(includeSemanticsLabels: false).length,
        markdown.length,
      );
      expect(
        spans().children!.whereType<TextSpan>().any(
          (s) => s.text == 'Bold' && s.style?.fontWeight == FontWeight.bold,
        ),
        isTrue,
      );
      await tester.tap(expression, kind: ui.PointerDeviceKind.mouse);
      await tester.pump();
      expect(controller.selection.baseOffset, markdown.length - 2);
      expect(expression, findsOneWidget);
      expect(controller.text, markdown);
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: markdown.length,
      );
      await tester.pump();
      expect(spans().toPlainText(), markdown);
      await tester.tap(find.text('Typst'));
      await tester.pumpAndSettle();
      expect(vm.editingNote!.format, NoteFormat.typst);
      const typst =
          '= 证明\n'
          '\$\n  x^2 + y^2\n\$';
      await tester.enterText(field, typst);
      await tester.pump();
      await settleExpression();
      const composing = TextEditingValue(
        text: '中文输入\n$typst',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      );
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        tester.widget<TextField>(field).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      expect(controller.value, composing);
      expect(
        spans().children!.whereType<TextSpan>().any(
          (s) =>
              s.text == '中文输入' &&
              s.style?.decoration == TextDecoration.underline,
        ),
        isTrue,
      );
      expect(expression, findsOneWidget);
      await tester.tap(find.byTooltip('完成编辑'));
      await tester.pumpAndSettle();
      expect((await saved()).notes.single.content, composing.text);
      expect(getOutline(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'A phone keyboard leaves the inline editor accessible on the sheet',
    (tester) async {
      await openScreen(tester, view: const Size(360, 700));
      vm.setTool(CanvasTool.placeNote);
      await tester.pump();
      await tester.tapAt(const Offset(100, 460));
      await tester.pumpAndSettle();
      expect(vm.editingNoteId, isNotNull);
      await tester.enterText(find.byType(TextField), '点按编辑');
      await tester.pumpAndSettle();
      final notePoint = tester.getCenter(getOutline());
      await tester.tap(find.byTooltip('完成编辑'));
      await tester.pumpAndSettle();
      await tester.tapAt(notePoint);
      await tester.pumpAndSettle();
      expect(vm.selectedNoteId, isNotNull);
      await tester.tapAt(notePoint);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getRect(getOutline()).bottom, lessThan(380));
      expect(tester.getRect(getOutline()).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(getOutline()).right, lessThanOrEqualTo(360));
      await tester.enterText(find.byType(TextField), '中文笔记\n' * 20);
      await tester.pumpAndSettle();
      expect(tester.getRect(getOutline()).bottom, lessThan(380));
      expect(vm.editingNote!.content, '中文笔记\n' * 20);
      await tester.tap(find.byTooltip('删除笔记块'));
      await tester.pumpAndSettle();
      expect((await saved()).notes, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Canvas Ctrl+Z works with an inline note open and respects text-field undo',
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
