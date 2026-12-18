import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/domain/models/pdf_text.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/canvas/widgets/canvas_search_bar.dart';
import 'package:pdfrx/pdfrx.dart' show Pdfrx, pdfrxFlutterInitialize;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });

  test(
    'Search returns source glyph offsets through line breaks and hyphenation',
    () {
      const text = 'PDF  archi-\r\ntectures  and \n  layers. 正文\r\n搜索';
      String found(String query) => pdfSearchRanges(
        text,
        RegExp(RegExp.escape(query), caseSensitive: false),
      ).single.textInside(text);
      expect(
        found('Architectures and layers.'),
        'archi-\r\ntectures  and \n  layers.',
      );
      expect(found('正文搜索'), '正文\r\n搜索');
    },
  );

  late Directory dir;
  late PasteFfiService ffi;
  late CanvasRepository repo;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('reader_find_');
    ffi = PasteFfiService.open(dir.path);
    repo = CanvasRepository(ffi: ffi);
  });
  tearDown(() {
    ffi.dispose();
    dir.deleteSync(recursive: true);
  });

  test('Find scans unvisited PDF pages, follows page edits and leaves annotations alone', () async {
    final library = LibraryRepository(ffi: ffi);
    final paper = await library.seedDemoWorkspace();
    final vm = CanvasViewModel(
      item: paper,
      pdfPath: library.resolvePdfPath(paper.pdfSha256),
      repository: repo,
      clipboardService: ClipboardImageService(),
    );
    addTearDown(vm.dispose);
    const size = Size(960, 260);
    await vm.initialize(size, 1);
    Future<void> waitForSearch() async {
      final done = Completer<void>();
      void check() {
        if (!vm.search!.searching && !done.isCompleted) done.complete();
      }

      vm.addListener(check);
      check();
      try {
        await done.future.timeout(const Duration(seconds: 5));
      } finally {
        vm.removeListener(check);
      }
    }

    final highlights = vm.canvas.highlights.length;
    final zoom = vm.zoom;
    expect(vm.pdfImageForPage(1), isNull);
    vm.searchText('Reverse-Time');
    vm.searchText('hUTCHINSON');
    await waitForSearch();
    expect(vm.search!.count, 1);
    expect(vm.search!.current!.pageIndex, 1);
    expect(vm.currentVisiblePage(size), 1);
    final box = vm.search!.current!.lines.first;
    final center = vm.layout.pageLocalToWorld(1, box.center.dx, box.center.dy)!;
    expect(
      (Offset.zero & size).contains(vm.worldToScreen(center.dx, center.dy)),
      isTrue,
    );
    expect(vm.zoom, zoom);
    expect(vm.selectionDraft, isNull);
    expect(vm.canvas.highlights.length, highlights);
    expect(vm.canUndo, isFalse);

    await vm.editPage(vm.layout.pages.first, PageAction.insertAfter, size);
    await waitForSearch();
    expect(vm.currentVisiblePage(size), 1);
    expect(vm.search!.current!.pageIndex, 2);
    vm.moveSearch(1);
    expect(vm.currentVisiblePage(size), 2);
    vm.searchText('sde');
    await waitForSearch();
    expect(vm.search!.matchingPages, [0, 2]);
    expect(vm.search!.count, greaterThan(2));
    vm.moveSearch(-1);
    expect(vm.currentVisiblePage(size), 2);
    vm.moveSearch(1);
    expect(vm.currentVisiblePage(size), 0);
    await vm.editPage(vm.layout.pages.last, PageAction.delete, size);
    await waitForSearch();
    expect(vm.search!.matchingPages, [0]);
    vm.searchText('Hutchinson');
    await waitForSearch();
    expect(vm.search!.count, 0);
    vm.searchText('data');
    vm.searchText('');
    expect(vm.search, isNull);
    expect(vm.selectionDraft, isNull);
  });

  testWidgets(
    'Find works across infinite notes with buttons and keyboard shortcuts',
    (tester) async {
      final mobile = defaultTargetPlatform == TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = mobile
          ? const Size(320, 600)
          : const Size(960, 650);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const item = LiteratureItem(
        id: 'find',
        title: 'Search',
        itemType: ItemType.note,
      );
      await repo.editPage(
        item.id,
        sourceCount: 1,
        pageId: 'source:0',
        action: PageAction.insertAfter,
      );
      for (var page = 0; page < 2; page++) {
        await repo.upsertNote(
          item.id,
          NoteBlockModel(
            id: 'note$page',
            format: page == 0 ? NoteFormat.markdown : NoteFormat.typst,
            anchor: SpatialAnchor(pageIndex: page, xPt: -600, yPt: 2000),
            content: 'Page $page (SDE) test',
          ),
        );
      }
      final vm = CanvasViewModel(
        item: item,
        pdfPath: null,
        repository: repo,
        clipboardService: ClipboardImageService(),
      );
      addTearDown(vm.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: SpatialCanvasScreen(viewModel: vm, onBackToLibrary: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (mobile) {
        await tester.tap(find.byTooltip('正文搜索'));
      } else {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
      expect(find.byType(CanvasSearchBar), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      expect(vm.tool, CanvasTool.pen);
      await tester.enterText(find.byType(TextField), '(sde)');
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
      expect(vm.search!.count, 2);
      expect(vm.search!.current!.noteId, 'note0');
      expect(vm.layout.activeSheet, 0);
      if (mobile) {
        tester.view.physicalSize = const Size(600, 320);
        tester.view.viewInsets = const FakeViewPadding(bottom: 196);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('下一个结果'));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await tester.pumpAndSettle();
      expect(vm.search!.current!.noteId, 'note1');
      expect(vm.layout.activeSheet, 1);
      if (mobile) {
        tester.view.resetViewInsets();
        tester.view.physicalSize = const Size(320, 600);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('上一个结果'));
      } else {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.pumpAndSettle();
      expect(vm.layout.activeSheet, 0);
      await tester.enterText(find.byType(TextField), '.*');
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
      expect(find.text('无结果'), findsOneWidget);
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      expect(vm.search, isNull);
      await tester.enterText(find.byType(TextField), 'Page');
      if (mobile) {
        await tester.tap(find.byTooltip('关闭搜索'));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      await tester.pumpAndSettle();
      expect(vm.search, isNull);
      expect(find.byType(CanvasSearchBar), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      expect(vm.tool, CanvasTool.eraser);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );
}
