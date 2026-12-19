import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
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
import 'package:paste_app/ui/features/canvas/view_models/pdf_outline.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/canvas/widgets/reader_sidebar.dart';
import 'package:paste_app/ui/features/canvas/widgets/reader_thumbnails.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_fixture.dart';
import 'text_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });
  late Directory dir;
  late PasteFfiService ffi;
  late CanvasRepository repo;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('paste_sidebar_');
    ffi = PasteFfiService.open(dir.path);
    repo = CanvasRepository(ffi: ffi);
  });
  tearDown(() {
    ffi.dispose();
    return deletePdfFixture(dir);
  });

  test(
    'Copy, move, export and persist annotated pages without rewriting the PDF',
    () async {
      final library = LibraryRepository(ffi: ffi);
      final paper = await library.seedDemoWorkspace();
      final path = library.resolvePdfPath(paper.pdfSha256)!;
      final bytes = File(path).readAsBytesSync();
      const size = Size(1100, 820);
      final vm = CanvasViewModel(
        item: paper,
        pdfPath: path,
        repository: repo,
        clipboardService: ClipboardImageService(),
      );
      try {
        await vm.initialize(size, 1);
        expect(vm.pdfDoc!.pages, hasLength(2));
        final original = vm.canvas;
        expect(
          await vm.editPages(
            {'source:1', 'source:0'},
            PageBatchAction.copy,
            size,
          ),
          isTrue,
          reason: vm.toastMessage,
        );
        expect(vm.layout.pages.map((p) => p.pdfIndex), [0, 1, 0, 1]);
        final hits = await library.fullTextSearch('Hutchinson');
        expect(hits.where((h) => h.source == 'pdf').map((h) => h.pageIndex), [
          1,
          3,
        ]);
        final copy = vm.layout.pages[2].id;
        expect(vm.canvas.notes, hasLength(original.notes.length * 2));
        expect(vm.canvas.strokes, hasLength(original.strokes.length * 2));
        final highlight = vm.canvas.highlights.singleWhere(
          (h) => h.pageIndex == 2,
        );
        expect(highlight.id, isNot(original.highlights.first.id));
        expect(
          highlight.linkedNoteId,
          isNot(original.highlights.first.linkedNoteId),
        );
        expect(
          vm.notesForPage(2).map((n) => n.id),
          contains(highlight.linkedNoteId),
        );
        expect(
          await vm.editPages(
            {copy},
            PageBatchAction.move,
            size,
            before: 'source:0',
          ),
          isTrue,
        );
        expect(vm.layout.pages.first.id, copy);
        expect(
          vm.canvas.highlights
              .singleWhere((h) => h.id == highlight.id)
              .pageIndex,
          0,
        );
        expect(
          await vm.editPages(
            {'source:1', 'source:0'},
            PageBatchAction.delete,
            size,
          ),
          isTrue,
        );
        expect(vm.layout.pages.map((p) => p.pdfIndex), [0, 1]);
        expect(vm.canvas.notes, hasLength(original.notes.length));
        expect(vm.canvas.highlights.single.id, highlight.id);
        expect(
          await vm.editPages(
            vm.layout.pages.map((p) => p.id).toSet(),
            PageBatchAction.delete,
            size,
          ),
          isFalse,
        );
        await vm.editPage(vm.layout.pages.first, PageAction.insertBefore, size);
        expect(vm.layout.pages.map((p) => p.pdfIndex), [null, 0, 1]);
        PdfDocument? pdf;
        await vm.exportPdf((file, name) async {
          pdf = await PdfDocument.openData(await file.readAsBytes());
          return Uri.file(name);
        }, selectedIds: {copy});
        expect(pdf?.pages, hasLength(1), reason: vm.toastMessage);
        final text = (await pdf!.pages.single.loadText())!.fullText;
        expect(text, contains('Reverse-Time'));
        expect(text, isNot(contains('Hutchinson')));
        expect(text, contains('Fokker'));
        await pdf!.dispose();
        expect(File(path).readAsBytesSync(), bytes);
      } finally {
        vm.dispose();
      }
      ffi.dispose();
      ffi = PasteFfiService.open(dir.path);
      final saved = await CanvasRepository(ffi: ffi).loadCanvas(paper.id);
      expect(saved.pages, hasLength(3));
      expect(saved.highlights.single.pageIndex, 1);
      expect(saved.notes.every((n) => n.pageIndex == 1), isTrue);
    },
  );

  test('External PDFs keep text, page order, bookmarks and annotations across export and reopen', () async {
    final library = LibraryRepository(ffi: ffi);
    final paper = await library.seedDemoWorkspace();
    final path = library.resolvePdfPath(paper.pdfSha256)!;
    final original = File(path).readAsBytesSync();
    final a = textPdf(dir, 'appendix', [
      ['1. Introduction', 'New material on multilayer structures.'],
      ['1.1 Design', 'This is the test appendix.'],
    ]);
    final b = textPdf(dir, 'supplement', [
      ['2. Results', 'Quantitative comparisons of multilayer structures.'],
    ]);
    const size = Size(1080, 800);
    Future<CanvasViewModel> open() async {
      final vm = CanvasViewModel(
        item: paper,
        pdfPath: path,
        repository: CanvasRepository(ffi: ffi),
        clipboardService: ClipboardImageService(),
      );
      await vm.initialize(size, 1);
      return vm;
    }

    final vm = await open();
    try {
      expect(await vm.loadReaderOutline(), hasLength(4));
      expect(vm.outlineProgress.value, isNull);
      await vm.editPage(vm.layout.pages.first, PageAction.insertAfter, size);
      final blank = vm.layout.pages[1].id;
      final inserted = await vm.insertPdfs([a.path, b.path], 'source:0', size);
      expect(inserted, hasLength(3), reason: vm.toastMessage);
      expect(vm.currentVisiblePage(size), 1);
      expect(vm.layout.pages.map((p) => p.pdfIndex), [0, 2, 3, 4, null, 1]);
      expect(vm.layout.pages[4].id, blank);
      expect(vm.canvas.pdfSources.map((src) => src.count), [2, 1]);
      expect(vm.canvas.highlights.single.pageIndex, 0);
      final bookmarks = await vm.loadReaderOutline();
      final intro = bookmarks.singleWhere((n) => n.title == '1. Introduction');
      expect(intro.dest!.pageNumber, 3);
      expect(intro.children.single.title, '1.1 Design');
      expect(intro.children.single.dest!.pageNumber, 4);
      expect(bookmarks.last.dest!.pageNumber, 5);
      vm.searchText('multilayer');
      for (var i = 0; i < 100 && vm.search!.searching; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(vm.search!.matchingPages, [1, 3]);
      vm.searchText('');
      await vm.editPages({inserted.first}, PageBatchAction.copy, size);
      expect(vm.layout.pages.last.pdfIndex, 2);
      final ids = {'source:0', inserted.last};
      final note = vm.canvas.notes.first;
      expect(await vm.editPages(ids, PageBatchAction.delete, size), isTrue);
      expect(vm.canvas.highlights, isEmpty);
      expect(await vm.editPages(ids, PageBatchAction.restore, size), isTrue);
      expect(vm.canvas.highlights.single.pageIndex, 0);
      expect(vm.canvas.notes.map((n) => n.id), contains(note.id));
      expect(File(path).readAsBytesSync(), original);
      expect((await library.getItem(paper.id))?.pdfSha256, paper.pdfSha256);
    } finally {
      vm.dispose();
    }
    // Android's picker can discard its temporary files immediately.
    a.deleteSync();
    b.deleteSync();
    ffi.dispose();
    ffi = PasteFfiService.open(dir.path);
    final reopened = await open();
    try {
      expect(reopened.layout.pages.map((p) => p.pdfIndex), [
        0,
        2,
        3,
        4,
        null,
        1,
        2,
      ]);
      expect(reopened.sourcePages, hasLength(5));
      expect(
        (await reopened.sourcePages[4]!.loadText())!.fullText,
        contains('Quantitative'),
      );
      PdfDocument? exported;
      await reopened.exportPdf(
        (file, name) async {
          exported = await PdfDocument.openData(await file.readAsBytes());
          return Uri.file(name);
        },
        selectedIds: {
          for (final i in [1, 3, 5, 6]) reopened.layout.pages[i].id,
        },
      );
      expect(exported?.pages, hasLength(4), reason: reopened.toastMessage);
      for (final (i, text) in [
        'Introduction',
        'Quantitative',
        'Hutchinson',
        'Introduction',
      ].indexed) {
        expect((await exported!.pages[i].loadText())!.fullText, contains(text));
      }
      await exported!.dispose();
    } finally {
      reopened.dispose();
    }
  });

  test('Printed TOC calibrates cover pages and groups Chinese subheadings', () {
    final index = PdfHeadingIndex();
    void add(int page, String text) => index.addPage(
      page,
      800,
      PdfPageRawText(
        text,
        List.filled(text.length, const PdfRect(20, 710, 40, 698)),
      ),
    );
    add(0, '封面');
    add(1, '目 录\n第一章 引言 …… 1\n1.1 背景 …… 2\n实验设计与数据 …… 3');
    add(2, '前言和出版信息');
    add(3, '第一章 引言\n图1 这是图注');
    add(4, '1.1 背景');
    add(5, '数据分析的正文。');
    final sections = index.build();
    expect(sections.map((n) => n.title), ['第一章 引言', '实验设计与数据']);
    expect(sections.first.dest!.pageNumber, 4);
    expect(sections.first.children.single.dest!.pageNumber, 5);
    expect(sections.last.dest!.pageNumber, 6);
    expect(sections.last.dest!.command, PdfDestCommand.fit);
    expect(PdfHeadingIndex().build(), isEmpty);
  });

  testWidgets(
    'The plus button cancels cleanly and selects just the inserted pages',
    (tester) async {
      const viewport = Size(940, 720);
      final vm = (await tester.runAsync(() async {
        final lib = LibraryRepository(ffi: ffi);
        final paper = await lib.seedDemoWorkspace();
        final vm = CanvasViewModel(
          item: paper,
          pdfPath: lib.resolvePdfPath(paper.pdfSha256),
          repository: repo,
          clipboardService: ClipboardImageService(),
        );
        await vm.initialize(viewport, 1);
        vm.preferPageThumbnails = true;
        return vm;
      }))!;
      addTearDown(vm.dispose);
      final path = textPdf(dir, 'picker', [
        ['1 Overview'],
        ['2 Conclusion'],
      ]).path;
      var picks = 0;
      final overlays = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: ListenableBuilder(
                listenable: vm,
                builder: (_, _) => ReaderSidebar(
                  vm: vm,
                  viewportSize: () => viewport,
                  active: true,
                  onNavigate: (_, _) {},
                  onResize: null,
                  onDelete: (_) {},
                  onExport: (_) {},
                  onMenuVisibility: overlays.add,
                  pickPdfs: () async => ++picks == 1 ? [] : [path],
                ),
              ),
            ),
          ),
        ),
      );
      final plus = find.byTooltip('在当前页后导入 PDF');
      await tester.tap(find.byKey(const ValueKey('select-page-source:0')));
      await tester.pump();
      await tester.tap(plus);
      await tester.pump();
      expect(vm.layout.pages, hasLength(2));
      expect(find.text('已选 1 页'), findsOneWidget);
      await tester.tap(plus);
      for (var i = 0; i < 120 && overlays.length < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(overlays, [true, false, true, false]);
      expect(vm.layout.pages.map((p) => p.pdfIndex), [
        0,
        2,
        3,
        1,
      ], reason: vm.toastMessage);
      expect(find.text('已选 2 页'), findsOneWidget);
      expect(vm.currentVisiblePage(viewport), 1);
      // A wide preview may take up most of the list. Inspect each checkbox
      // after scrolling it into view, including both original pages.
      final scrollable = find.descendant(
        of: find.byType(ReaderThumbnails),
        matching: find.byType(Scrollable),
      );
      for (final page in vm.layout.pages) {
        final check = find.byKey(ValueKey('select-page-${page.id}'));
        await tester.scrollUntilVisible(check, 180, scrollable: scrollable);
        expect(tester.widget<Checkbox>(check).value, page.pdfIndex! >= 2);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final (platform, width) in [
    (TargetPlatform.android, 390.0),
    (TargetPlatform.android, 820.0),
    (TargetPlatform.linux, 1280.0),
  ]) {
    testWidgets('Sidebar manages long documents at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final vm = CanvasViewModel(
        item: const LiteratureItem(
          id: 'paper',
          title: 'Reader test',
          pageCount: 678,
        ),
        pdfPath: null,
        repository: repo,
        clipboardService: ClipboardImageService(),
      );
      addTearDown(vm.dispose);
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Finder key(String name) => find.byKey(ValueKey(name));
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: SpatialCanvasScreen(
              viewModel: vm,
              onBackToLibrary: () => fail('back'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('打开侧边栏'));
      expect(find.byType(ReaderThumbnails), findsOneWidget);
      expect(
        find.textContaining(RegExp('new', caseSensitive: false)),
        findsNothing,
      );
      expect(key('thumbnail-source:677'), findsNothing);
      final drag = await tester.startGesture(
        tester.getCenter(key('thumbnail-source:0')),
      );
      await tester.pump(const Duration(milliseconds: 550));
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(0, 28));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
      expect(vm.layout.pages[1].id, 'source:0');
      final undoDrag = await tester.startGesture(
        tester.getCenter(key('thumbnail-source:0')),
      );
      await tester.pump(const Duration(milliseconds: 550));
      for (var i = 0; i < 6; i++) {
        await undoDrag.moveBy(const Offset(0, -28));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      await undoDrag.up();
      await tester.pumpAndSettle();
      expect(vm.layout.pages.first.id, 'source:0');
      if (platform == TargetPlatform.linux) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tap(key('thumbnail-source:1'));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('已复制 1 页'), findsOneWidget);
        await tap(find.text('完成'));
      }
      if (width >= 640) {
        final original = tester.getSize(find.byType(ReaderSidebar)).width;
        await tester.drag(key('reader-sidebar-resize'), const Offset(44, 0));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byType(ReaderSidebar)).width,
          greaterThan(original),
        );
      }
      await tap(key('thumbnail-source:1'));
      if (width < 640) {
        expect(vm.sidebarOpen, isFalse);
        await tap(find.byTooltip('打开侧边栏'));
      }
      final viewport = tester
          .widget<ReaderSidebar>(find.byType(ReaderSidebar))
          .viewportSize();
      expect(vm.currentVisiblePage(viewport), 1);
      await tap(key('select-page-source:0'));
      await tap(key('select-page-source:1'));
      expect(find.text('已选 2 页'), findsOneWidget);
      await tap(find.text('管理'));
      expect(find.text('导出所选页…'), findsOneWidget);
      await tap(find.text('复制'));
      await tap(key('paste-before-source:0'));
      expect(vm.layout.pages.take(4).map((p) => p.pdfIndex), [0, 1, 0, 1]);
      expect(find.text('完成'), findsNothing);
      final first = vm.layout.pages.first.id;
      await tap(key('select-page-$first'));
      await tap(find.text('管理'));
      await tap(find.text('剪切'));
      await tap(find.text('撤销'));
      expect(vm.layout.pages.first.id, first);
      await tap(key('select-page-$first'));
      await tap(find.text('管理'));
      await tap(find.text('删除'));
      await tap(find.text('删除').last);
      expect(vm.layout.pages, hasLength(679));
      await tap(find.text('撤销'));
      expect(vm.layout.pages.first.id, first);
      await tap(key('select-page-$first'));
      await tap(find.text('管理'));
      await tap(find.text('删除'));
      await tap(find.text('删除').last);
      expect(vm.layout.pages, hasLength(679));
      expect(find.byTooltip('在当前页后导入 PDF'), findsOneWidget);
      expect(find.byTooltip('在当前页后插入空白页'), findsNothing);
      await tap(find.byTooltip('关闭侧边栏'));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tap(find.byTooltip('页面操作'));
      await tap(find.text('在后面插入空白页'));
      expect(vm.layout.pages, hasLength(680));
      expect(vm.layout.pages[1].hasPdf, isFalse);
      vm.jumpToPage(679, viewport);
      await tester.pumpAndSettle();
      await tap(find.byTooltip('打开侧边栏'));
      expect(key('thumbnail-source:677'), findsOneWidget);
      await tap(find.byTooltip('关闭侧边栏'));
      expect(vm.currentVisiblePage(Size(width, viewport.height)), 679);
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
    'Outline expands and maps original PDF destinations through page edits',
    (tester) async {
      int? target;
      double? y;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderOutline(
              entries: const [
                PdfOutlineNode(
                  title: 'Chapter',
                  dest: null,
                  children: [
                    PdfOutlineNode(
                      title: 'Section',
                      dest: PdfDest(1, PdfDestCommand.xyz, [0, 550, null]),
                      children: [],
                    ),
                  ],
                ),
              ],
              pages: const [
                PageLayout(
                  id: 'copy',
                  pageIndex: 0,
                  pdfIndex: 0,
                  sheetWorldRect: RectPt(x: 0, y: 0, w: 300, h: 700),
                ),
                PageLayout(
                  id: 'blank',
                  pageIndex: 1,
                  sheetWorldRect: RectPt(x: 0, y: 700, w: 300, h: 700),
                ),
                PageLayout(
                  id: 'source:0',
                  pageIndex: 2,
                  pdfIndex: 0,
                  sheetWorldRect: RectPt(x: 0, y: 1400, w: 300, h: 700),
                ),
              ],
              current: 0,
              folded: true,
              onNavigate: (i, top) {
                target = i;
                y = top;
              },
            ),
          ),
        ),
      );
      expect(find.text('Section'), findsNothing);
      await tester.enterText(find.byType(TextField), 'SECt');
      await tester.pumpAndSettle();
      expect(find.text('Section'), findsOneWidget);
      await tester.tap(find.byTooltip('清空目录搜索'));
      await tester.pumpAndSettle();
      expect(find.text('Section'), findsNothing);
      await tester.tap(find.text('Chapter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Section'));
      expect(target, 2);
      expect(y, 550);
    },
  );
}
