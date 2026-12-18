import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/repositories/sync_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/domain/models/sync_models.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';

void main() {
  late Directory dir;
  late PasteFfiService ffi;
  late LibraryRepository repo;
  late LibraryViewModel library;
  LiteratureItem? opened;

  void openVault() {
    ffi = PasteFfiService.open(dir.path);
    repo = LibraryRepository(ffi: ffi);
    library = LibraryViewModel(repository: repo);
  }

  void closeVault() {
    library.dispose();
    ffi.dispose();
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paste_items_');
    openVault();
    opened = null;
  });

  tearDown(() {
    closeVault();
    dir.deleteSync(recursive: true);
  });

  Future<void> showLibrary(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await library.reloadSilently();
    await tester.pumpWidget(
      MaterialApp(
        theme: PasteTheme.light(),
        home: Scaffold(
          body: LibraryScreen(
            viewModel: library,
            onOpenCanvas: (item, {int? initialPage}) => opened = item,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  test('A standalone note retains its type, collection, content and search index through trash and restart', () async {
    final folder = await repo.createCollection(name: 'Research');
    library.setScopeCollection(folder.id);
    final article = await library.createBlankItem(title: 'Ordinary paper');
    final note = await library.createStandaloneNote('  自由画布  ');
    expect(note.id, isNotEmpty);
    expect(note.pdfSha256, isNull);
    expect(note.title, '自由画布');
    expect(note.collectionIds, [folder.id]);
    expect(note.itemType, ItemType.note);
    expect(article.isStandaloneNote, isFalse);
    final bib = await repo.exportBibtex();
    expect(bib, contains('Ordinary paper'));
    expect(bib, isNot(contains(note.title)));
    final canvas = CanvasRepository(ffi: ffi);
    await canvas.upsertNote(
      note.id,
      const NoteBlockModel(
        id: 'block',
        format: NoteFormat.markdown,
        anchor: SpatialAnchor(pageIndex: 0, xPt: 20, yPt: 20),
        content: 'Topological entropy 公式',
      ),
    );
    expect((await repo.fullTextSearch('entropy')).single.itemId, note.id);
    await library.deleteItem(note.id);
    expect(library.items.single.id, article.id);
    expect(library.trashedItems.single.deleted, isTrue);
    expect(await repo.fullTextSearch('entropy'), isEmpty);
    expect(await repo.fullTextSearch('公式'), isEmpty);
    closeVault();
    openVault();
    await library.restoreItem(note.id);
    final restored = (await repo.getItem(note.id))!;
    expect(restored.isStandaloneNote, isTrue);
    expect(restored.collectionIds, [folder.id]);
    expect((await repo.fullTextSearch('公式')).single.itemId, note.id);
    expect(
      (await CanvasRepository(ffi: ffi).loadCanvas(note.id))
          .notes
          .single
          .content,
      contains('entropy'),
    );
    await library.deleteItem(note.id);
    await library.permanentDeleteItem(note.id);
    expect(library.trashedItems, isEmpty);
    expect(await repo.getItem(note.id), isNull);
    expect(await repo.fullTextSearch('entropy'), isEmpty);
  });

  test(
    'Opening a standalone note fetches its deferred canvas on another device',
    () async {
      final remote = Directory('${dir.path}/remote')..createSync();
      final other = Directory('${dir.path}/other')..createSync();
      final otherFfi = PasteFfiService.open(other.path);
      addTearDown(otherFfi.dispose);
      final source = SyncRepository(ffi: ffi);
      final receiver = SyncRepository(ffi: otherFfi);
      final config = SyncConfigModel(
        mode: SyncMode.localDir,
        localDirPath: remote.path,
      );
      await source.saveConfig(config);
      await receiver.saveConfig(
        config.copyWith(blobCachePolicy: BlobCachePolicy.onDemand),
      );
      final item = await library.createStandaloneNote('工作记录');
      await CanvasRepository(ffi: ffi).upsertNote(
        item.id,
        const NoteBlockModel(
          id: 'sync-block',
          format: NoteFormat.markdown,
          anchor: SpatialAnchor(pageIndex: 0, xPt: 30, yPt: 40),
          content: 'Remote canvas',
        ),
      );
      await source.runSyncBlocking();
      await receiver.runSyncBlocking();
      final otherLibrary = LibraryRepository(ffi: otherFfi);
      final otherCanvas = CanvasRepository(ffi: otherFfi);
      final copy = (await otherLibrary.getItem(item.id))!;
      expect(copy.isStandaloneNote, isTrue);
      expect((await otherCanvas.loadCanvas(copy.id)).notes, isEmpty);
      final vm = CanvasViewModel(
        item: copy,
        pdfPath: null,
        repository: otherCanvas,
        clipboardService: ClipboardImageService(),
        onDemandFetchItem: (opened) async {
          await receiver.fetchItemOnDemand(opened.id);
          return null;
        },
      );
      addTearDown(vm.dispose);
      await vm.initialize(const Size(360, 720), 1);
      expect(vm.canvas.notes.single.content, 'Remote canvas');
      await library.deleteItem(item.id);
      await source.runSyncBlocking();
      await receiver.runSyncBlocking();
      expect((await otherLibrary.listTrashedItems()).single.id, item.id);
    },
  );

  testWidgets(
    'Phone add menu creates and opens an ink canvas without PDF controls',
    (tester) async {
      await showLibrary(tester, const Size(390, 780));
      await tap(tester, find.byTooltip('添加或导入文献'));
      expect(find.textContaining('加载示例'), findsNothing);
      await tap(tester, find.text('新建独立笔记').last);
      await tester.enterText(find.byType(TextFormField), '速写');
      await tap(tester, find.text('创建'));
      expect(opened?.isStandaloneNote, isTrue);
      final item = opened!;
      expect(library.items.single.title, '速写');
      await tap(tester, find.byTooltip('分类、标签与详情'));
      expect(find.text('关联 PDF'), findsNothing);
      await tap(tester, find.text('重命名笔记'));
      await tester.enterText(find.byType(TextFormField), '新标题');
      await tap(tester, find.text('保存'));
      expect(library.items.single.title, '新标题');
      final canvas = CanvasRepository(ffi: ffi);
      final vm = CanvasViewModel(
        item: library.items.single,
        pdfPath: null,
        repository: canvas,
        clipboardService: ClipboardImageService(),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: SpatialCanvasScreen(viewModel: vm, onBackToLibrary: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('下一页'), findsNothing);
      expect(vm.canvas.sheetConfig.sizeMode, CanvasSizeMode.infinite);
      expect(vm.focusMode, isFalse);
      expect(vm.pdfDoc, isNull);
      expect(vm.tool, CanvasTool.pen);
      final pen = await tester.startGesture(
        const Offset(80, 185),
        kind: ui.PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(160, 45));
      await pen.up();
      await tester.pumpAndSettle();
      expect((await canvas.loadCanvas(item.id)).strokes, hasLength(1));
      await tap(tester, find.byTooltip('更多操作'));
      expect(find.text('适配正文'), findsNothing);
      await tap(tester, find.text('设置'));
      expect(find.text('四周留白'), findsNothing);
      await tap(tester, find.text('自定义宽高'));
      expect(find.text('PDF 水平位置'), findsNothing);
      await tap(tester, find.text('确定'));
      final sheet = vm.canvas.sheetConfig;
      await vm.updateSheetConfig(
        sheet.copyWith(customWidthPt: 460, customHeightPt: 640),
      );
      expect(vm.layout.worldWidthPt, 460);
      expect(vm.layout.worldHeightPt, 640);
      tester.view.physicalSize = const Size(320, 700);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('页面操作'));
      final delete = find.widgetWithText(MenuItemButton, '删除当前页');
      expect(tester.widget<MenuItemButton>(delete).onPressed, isNull);
      await tap(tester, find.text('在前面插入空白页'));
      expect(find.text('1 / 2'), findsOneWidget);
      expect(vm.layout.pages.every((page) => !page.hasPdf), isTrue);
      expect(vm.canvas.strokes.single.pageIndex, 1);
      await tap(tester, find.byTooltip('页面操作'));
      await tap(tester, find.text('删除当前页'));
      await tap(tester, find.text('删除'));
      expect(find.text('1 / 1'), findsOneWidget);
      expect(vm.canvas.strokes.single.pageIndex, 0);
      await tester.runAsync(() => vm.createNoteAtScreen(const Offset(70, 95)));
      await tester.pumpAndSettle();
      expect(vm.editingNote?.content, isEmpty);
      await tester.enterText(find.byType(TextField), '记下最后一行');
      // Close the tab before the edit debounce fires.
      await tester.pumpWidget(const SizedBox());
      vm.dispose();
      expect((await canvas.loadCanvas(item.id)).notes.single.content, '记下最后一行');
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Phone delete is cancellable and allows restoring or purging the selected row',
    (tester) async {
      await library.createBlankItem(title: 'My paper');
      await showLibrary(tester, const Size(360, 700));
      await tap(tester, find.byTooltip('移入回收站'));
      await tap(tester, find.text('取消'));
      expect(library.items.single.title, 'My paper');
      await tap(tester, find.byTooltip('移入回收站'));
      await tap(tester, find.text('移入回收站'));
      expect(library.items, isEmpty);
      library.setScopeTrash();
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('还原到文库'));
      expect(library.allItems.single.title, 'My paper');
      await library.deleteItem(library.allItems.single.id);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('彻底删除'));
      await tap(tester, find.text('彻底删除'));
      expect(library.trashedItems, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Desktop menu, toolbar, Delete key and trash stay scoped to the visible selection',
    (tester) async {
      await library.createBlankItem(title: 'My paper');
      await showLibrary(tester, const Size(1080, 800));
      await tap(tester, find.byTooltip('新建 / 导入条目'));
      expect(find.textContaining('加载示例'), findsNothing);
      await tap(tester, find.text('新建独立笔记'));
      await tap(tester, find.text('创建'));
      expect(opened?.title, '未命名笔记');
      expect(find.text('PDF 附件'), findsNothing);
      await tap(tester, find.text('独立笔记').first);
      expect(library.items.single.isStandaloneNote, isTrue);
      expect(find.text('My paper'), findsNothing);
      await tap(tester, find.text('我的文库').first);
      await tap(tester, find.text('My paper'));
      expect(library.selectedItem?.title, 'My paper');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      await tap(tester, find.text('移入回收站'));
      expect(library.items.single.isStandaloneNote, isTrue);
      await tap(tester, find.text('未命名笔记').first);
      await tap(tester, find.byTooltip('移入回收站'));
      await tap(tester, find.text('移入回收站'));
      expect(library.items, isEmpty);
      library.setScopeTrash();
      await tester.pumpAndSettle();
      expect(library.selectedItem, isNull);
      await tap(tester, find.text('My paper'));
      await tap(tester, find.byTooltip('还原到文库'));
      expect(library.items.single.isStandaloneNote, isTrue);
      expect(library.allItems.single.title, 'My paper');
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
