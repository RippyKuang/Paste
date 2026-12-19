import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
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

import 'text_pdf.dart';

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

  testWidgets('Inspector follows refreshed metadata without discarding an active draft', (tester) async {
    const paper = LiteratureItem(
      id: 'lookup',
      title: '2007.03465',
      arxivId: '2007.03465',
      year: 2019,
    );
    await repo.upsertItem(paper);
    await showLibrary(tester, const Size(1320, 870));
    await library.selectItem(paper.id);
    library.toggleInspector(true);
    await tester.pumpAndSettle();
    Finder input(String hint) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == hint,
    );
    final year = input('年份如 2021');
    final authors = input('逗号分隔多个作者');
    await tester.enterText(year, '');
    await tester.tap(authors);
    await tester.pumpAndSettle();
    expect((await repo.getItem(paper.id))!.year, isNull);
    await tester.enterText(authors, 'My draft');
    await repo.upsertItem(paper.copyWith(
      title: 'RAPTOR',
      authors: const [Author(given: 'Boyu', family: 'Zhou')],
      year: 2020,
    ));
    await library.reloadSilently();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(year).controller!.text, '2020');
    expect(tester.widget<TextField>(authors).controller!.text, 'My draft');
    expect(find.text('RAPTOR'), findsWidgets);
    expect(find.text('重新检索元数据'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  for (final (width, tooltip) in [(1280.0, '新建 / 导入条目'), (390.0, '添加或导入文献')]) {
    testWidgets('Library shows the project license at width $width', (
      tester,
    ) async {
      await showLibrary(tester, Size(width, 800));
      await tap(tester, find.byTooltip(tooltip));
      await tap(tester, find.text('开源许可…'));
      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.textContaining('GPL-3.0-only'), findsOneWidget);
    });
  }

  testWidgets('Unused tags can be managed without filtering out the library', (
    tester,
  ) async {
    await repo.upsertItem(const LiteratureItem(id: 'paper', title: 'Paper'));
    await repo.upsertItem(
      const LiteratureItem(
        id: 'note',
        title: 'Notebook',
        itemType: ItemType.note,
      ),
    );
    for (final id in ['unused', 'used', 'handwriting']) {
      await repo.upsertTag(TagModel(id: id, name: id));
    }
    await repo.setItemTag('paper', 'used', attached: true);
    await repo.setItemTag('note', 'handwriting', attached: true);
    await showLibrary(tester, const Size(1280, 800));
    expect(find.text('unused'), findsNothing);
    expect(find.text('handwriting'), findsOneWidget);
    await tap(tester, find.byTooltip('显示未使用的标签'));
    await tap(tester, find.text('unused'));
    expect(library.items, hasLength(2));
    await tester.tap(
      find.text('unused'),
      kind: ui.PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('删除标签'));
    expect(find.text('unused'), findsNothing);
    expect(library.hasUnusedTags, isFalse);

    await tap(tester, find.text('used'));
    expect(library.items.single.id, 'paper');
    await repo.deleteItem('paper');
    await library.reloadSilently();
    await tester.pumpAndSettle();
    expect(library.selectedTagIds, isEmpty);
    expect(find.text('used'), findsNothing);
    expect(library.items.single.id, 'note');
    await repo.restoreItem('paper');
    await library.reloadSilently();
    await tester.pumpAndSettle();
    expect(find.text('used'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    closeVault();
    openVault();
    await library.reloadSilently();
    expect(
      library.tags.map((t) => t.id),
      unorderedEquals(['used', 'handwriting']),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final (platform, width) in [
    (TargetPlatform.android, 390.0),
    (TargetPlatform.android, 820.0),
    (TargetPlatform.android, 1180.0),
    (TargetPlatform.linux, 1280.0),
  ]) {
    testWidgets(
      'Library tree menu edits folders and saved searches at width $width',
      (tester) async {
        final android = platform == TargetPlatform.android;
        final parent = await repo.createCollection(
          name: 'AI & Machine Learning',
        );
        final keep = await repo.createCollection(
          name: 'Stochastic Calculus & Theory',
          color: '#047857',
        );
        await repo.upsertSmartFilter(
          const SmartFilterModel(
            id: 'saved',
            name: 'aa',
            query: FilterQuery(starredOnly: true),
          ),
        );
        await showLibrary(tester, Size(width, 850));
        if (width < 1040) await tap(tester, find.byIcon(Icons.menu));
        expect(find.text('管理'), findsNothing);

        Future<void> menu(String name) async {
          final row = find.text(name).last;
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          if (android) {
            await tester.longPress(row);
          } else {
            await tester.tap(
              row,
              kind: ui.PointerDeviceKind.mouse,
              buttons: kSecondaryMouseButton,
            );
          }
          await tester.pumpAndSettle();
        }

        Future<void> submit(String text, String action) async {
          final field = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          );
          await tester.enterText(field, text);
          await tap(tester, find.text(action));
        }

        await menu(keep.name);
        expect(find.textContaining('设置文件夹颜色'), findsNothing);
        if (android) {
          expect(
            tester.getTopLeft(find.byTooltip('绿色')).dy,
            greaterThan(tester.getBottomLeft(find.text(keep.name)).dy),
          );
        }
        for (final label in ['蓝色', '靛蓝', '绿色', '橙色', '红色']) {
          expect(find.byTooltip(label), findsOneWidget);
        }
        expect(
          find.descendant(
            of: find.byTooltip('绿色'),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        await tap(tester, find.byTooltip('橙色'));
        expect(library.scope, LibraryScope.all);
        expect(find.text('删除分类'), findsNothing);
        expect(
          tester
              .widgetList<Icon>(find.byIcon(Icons.folder_outlined))
              .map((i) => i.color),
          contains(const Color(0xFFD97706)),
        );
        await menu(keep.name);
        await tap(tester, find.text('重命名分类…'));
        await submit('Theory', '保存');
        await menu(parent.name);
        await tap(tester, find.text('新建子分类…'));
        await submit('Nested', '确定');
        final child = library.flattenCollections().singleWhere(
          (c) => c.name == 'Nested',
        );
        expect(child.parentId, parent.id);
        await menu('Nested');
        expect(find.text('移至顶层'), findsOneWidget);
        await tap(tester, find.byTooltip('红色'));
        await repo.upsertItem(
          LiteratureItem(
            id: 'p',
            title: 'Paper',
            collectionIds: [child.id, keep.id],
          ),
        );
        await repo.upsertItem(
          LiteratureItem(
            id: 'n',
            title: 'Note',
            itemType: ItemType.note,
            collectionIds: [parent.id],
          ),
        );
        await library.reloadSilently();
        await tester.pumpAndSettle();
        await tap(tester, find.text('Nested'));
        expect(library.activeCollectionId, child.id);
        await menu(parent.name);
        expect(library.activeCollectionId, child.id);
        await tap(tester, find.text('删除分类'));
        if (android) {
          expect(find.textContaining('所有子分类'), findsOneWidget);
          await tap(tester, find.text('取消'));
          expect(library.flattenCollections(), hasLength(3));
          await menu(parent.name);
          await tap(tester, find.text('删除分类'));
          await tap(tester, find.text('确认删除'));
        }
        expect(library.scope, LibraryScope.all);
        expect(library.findItemById('p')!.collectionIds, [keep.id]);
        expect(library.findItemById('n')!.collectionIds, isEmpty);
        await tap(tester, find.text('aa'));
        await menu('aa');
        expect(find.byTooltip('橙色'), findsNothing);
        await tap(tester, find.text('重命名智能检索…'));
        await submit('Stars', '保存');
        expect(library.activeSmartFilter!.name, 'Stars');
        expect(library.activeSmartFilter!.query.starredOnly, isTrue);
        await menu('Stars');
        await tap(tester, find.text('删除智能检索'));
        if (android) await tap(tester, find.text('确认删除'));
        expect(library.scope, LibraryScope.all);
        await tester.pumpWidget(const SizedBox());
        closeVault();
        openVault();
        await library.reloadSilently();
        expect(library.smartFilters, isEmpty);
        final remaining = library.flattenCollections().single;
        expect(remaining.id, keep.id);
        expect(remaining.name, 'Theory');
        expect(remaining.color, '#D97706');
        expect(library.allItems.map((i) => i.id), unorderedEquals(['p', 'n']));
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  test(
    'Status searches combine with keywords and persist as saved filters',
    () async {
      final papers = <ReadingStatus, LiteratureItem>{};
      for (final status in ReadingStatus.values) {
        papers[status] = await repo.upsertItem(
          LiteratureItem(
            id: '',
            title: 'Paper ${status.index}',
            readingStatus: status,
          ),
        );
      }
      final note = await library.createStandaloneNote('精读笔记 Learning to Read');
      Future<List<String>> search(String query) async {
        library.setSearchText(query);
        await library.reloadSilently();
        return library.items.map((i) => i.id).toList();
      }

      for (final entry in papers.entries) {
        expect(await search(entry.key.label), [entry.value.id]);
        expect(library.searchHitsByItem, isEmpty);
      }
      expect(await search('精读笔记'), [note.id]);
      expect(await search('Learning to Read'), [note.id]);
      expect(
        await search('未读/精读 Paper'),
        unorderedEquals([
          papers[ReadingStatus.unread]!.id,
          papers[ReadingStatus.reading]!.id,
        ]),
      );
      expect(await search('Paper 1 未读'), isEmpty);
      expect(await search('Paper 1 精读'), [papers[ReadingStatus.reading]!.id]);
      expect(library.buildActiveFilter().text, 'Paper 1');
      expect(
        library.searchHitsByItem,
        contains(papers[ReadingStatus.reading]!.id),
      );
      final done = papers[ReadingStatus.reproduced]!.id;
      expect(await search('status:reproduced'), [done]);
      expect(await search('以复现'), [done]);
      expect(await search('状态：已复现 Paper'), [done]);
      await library.saveCurrentAsSmartFilter('Completed papers');
      closeVault();
      openVault();
      await library.reloadSilently();
      final saved = library.smartFilters.single;
      expect(saved.query.statuses, [ReadingStatus.reproduced]);
      expect(saved.query.text, 'Paper');
      library.setScopeSmartFilter(saved);
      expect(await search(''), [done]);
      expect(library.items.single.readingStatus, ReadingStatus.reproduced);
    },
  );

  testWidgets(
    'Desktop status icons, context menu and search menu share the same states',
    (tester) async {
      await repo.upsertItem(const LiteratureItem(id: '', title: 'Alpha'));
      await repo.upsertItem(
        const LiteratureItem(
          id: '',
          title: 'Alpha Beta',
          readingStatus: ReadingStatus.read,
        ),
      );
      await repo.upsertItem(const LiteratureItem(id: '', title: 'Gamma'));
      await showLibrary(tester, const Size(1280, 800));
      expect(find.byTooltip('未读'), findsNWidgets(2));
      expect(find.byTooltip('已读'), findsOneWidget);
      expect(find.byIcon(Icons.circle_outlined), findsNothing);
      expect(find.byIcon(Icons.article_outlined), findsNothing);
      expect(find.byIcon(Icons.task_rounded), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip('未读'),
          matching: find.byIcon(Icons.description_outlined),
        ),
        findsNWidgets(2),
      );
      await tester.tap(
        find.text('Alpha'),
        kind: ui.PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('已复现'));
      expect(find.byTooltip('已复现'), findsOneWidget);
      final field = find.ancestor(
        of: find.byTooltip('按阅读状态搜索'),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'Alpha 已读');
      await tester.pump(const Duration(milliseconds: 200));
      expect(library.items.single.title, 'Alpha Beta');
      await tap(tester, find.byTooltip('按阅读状态搜索'));
      await tap(tester, find.text('已复现'));
      expect(tester.widget<TextField>(field).controller!.text, '已复现 Alpha');
      expect(library.items.single.title, 'Alpha');
      await tap(tester, find.byTooltip('按阅读状态搜索'));
      await tap(tester, find.text('全部状态'));
      expect(library.searchText, 'Alpha');
      expect(library.items, hasLength(2));
      await tester.enterText(field, '未读 Alpha');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('没有符合筛选条件的文献'), findsOneWidget);
      await tap(
        tester,
        find.descendant(of: field, matching: find.byIcon(Icons.close)),
      );
      expect(library.items, hasLength(3));
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Compact status shortcuts and typed searches replace each other',
    (tester) async {
      for (final status in ReadingStatus.values) {
        await repo.upsertItem(
          LiteratureItem(
            id: '',
            title: 'Paper ${status.index}',
            readingStatus: status,
          ),
        );
      }
      await showLibrary(tester, const Size(390, 800));
      await tap(tester, find.text('未读'));
      expect(library.items.single.readingStatus, ReadingStatus.unread);
      await tester.enterText(find.byType(TextField), '精读 Paper');
      await tester.pump(const Duration(milliseconds: 200));
      expect(library.items.single.readingStatus, ReadingStatus.reading);
      await tap(tester, find.text('全部'));
      expect(library.searchText, 'Paper');
      expect(library.items, hasLength(ReadingStatus.values.length));
      await tester.drag(find.text('星标'), const Offset(-340, 0));
      await tester.pumpAndSettle();
      await tap(tester, find.text('已复现'));
      expect(library.searchText, 'Paper');
      expect(library.items.single.readingStatus, ReadingStatus.reproduced);
      expect(find.byIcon(Icons.done_all_rounded), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test(
    'Recent reading follows visits through metadata changes, trash and restart',
    () async {
      final a = await library.createBlankItem(title: 'Alpha');
      final b = await library.createBlankItem(title: 'Beta');
      final never = await library.createBlankItem(title: 'Not opened');
      final note = await library.createStandaloneNote('Notes');
      await library.setItemReadingStatus(never.id, ReadingStatus.reading);
      final before = (await repo.getItem(a.id))!;
      await library.selectItem(never.id);
      library.setScopeRecent();
      await library.reloadSilently();
      expect(library.items, isEmpty);

      library.recordRead(a.id);
      library.recordRead(b.id);
      library.recordRead(note.id);
      library.recordRead(a.id);
      await Future<void>.delayed(Duration.zero);
      List<String> order() => library.items.map((i) => i.id).toList();
      expect(order(), [a.id, note.id, b.id]);
      expect((await repo.getItem(a.id))!.toJson(), before.toJson());
      expect(library.sortField, isNull);
      await library.setItemReadingStatus(b.id, ReadingStatus.reproducing);
      await repo.upsertItem(b.copyWith(starred: true));
      await library.reloadSilently();
      expect(order(), [a.id, note.id, b.id]);

      library.setSort(LibrarySortField.title);
      expect(order(), [a.id, b.id, note.id]);
      library.setScopeRecent();
      await library.reloadSilently();
      expect(order(), [a.id, note.id, b.id]);
      await library.deleteItem(note.id);
      expect(order(), [a.id, b.id]);
      closeVault();
      openVault();
      await library.reloadSilently();
      library.setScopeRecent();
      await library.reloadSilently();
      expect(order(), [a.id, b.id]);
      await library.restoreItem(note.id);
      expect(order(), [a.id, note.id, b.id]);
      library.setSearchText('Beta');
      await library.reloadSilently();
      expect(order(), [b.id]);
      library.setScopeAll();
      library.setSearchText('');
      await library.reloadSilently();
      expect(library.items, hasLength(4));
    },
  );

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
    'New phone notes have page controls and independent infinite sheets',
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
      await tester.pumpWidget(const SizedBox());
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
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.byTooltip('新建空白页'), findsOneWidget);
      expect(find.byTooltip('适配画布'), findsOneWidget);
      expect(find.byTooltip('批注'), findsOneWidget);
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
      final first = vm.canvas.strokes.single;
      vm.zoomAt(const Offset(30, 60), 1.5, const Size(390, 680));
      final pan = vm.pan;
      await tap(tester, find.byTooltip('新建空白页'));
      expect(find.text('2 / 2'), findsOneWidget);
      expect(vm.layout.pageLocalToWorld(0, 0, 0), isNull);
      expect(vm.layout.worldToPageLocal(-5000, 7500)?.pageIndex, 1);
      expect(vm.zoom, 1);
      expect(vm.pan, Offset.zero);
      final point = Offset(first.points.first.x, first.points.first.y);
      vm.beginEraseGesture(point);
      await vm.finishEraseGesture();
      expect(vm.canvas.strokes.single.id, first.id);
      vm.beginStroke(point, pressure: .7);
      await vm.endStroke();
      expect(vm.canvas.strokes.map((s) => s.pageIndex), [0, 1]);
      await tap(tester, find.byTooltip('上一页'));
      expect(vm.zoom, 1.5);
      expect(vm.pan, pan);
      expect(vm.layout.pageLocalToWorld(1, 0, 0), isNull);
      await tap(tester, find.byTooltip('下一页'));
      await tap(tester, find.byTooltip('页面操作'));
      await tap(tester, find.text('删除当前页'));
      await tap(tester, find.text('删除'));
      expect(find.text('1 / 1'), findsOneWidget);
      expect(vm.canvas.strokes.single.id, first.id);
      expect(vm.zoom, 1.5);
      await tap(tester, find.byTooltip('适配画布'));
      expect(vm.pan, Offset.zero);
      expect(vm.zoom, 1);

      tester.view.physicalSize = const Size(1040, 720);
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(find.byTooltip('批注')).dy,
        tester.getCenter(find.byTooltip('选择工具与粗细')).dy,
      );
      expect(find.text('1 / 1'), findsOneWidget);
      tester.view.physicalSize = const Size(390, 780);
      await tester.pumpAndSettle();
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

  Future<void> showPapers(WidgetTester tester, {double width = 1280}) async {
    for (final title in ['Alpha', 'Beta', 'Gamma']) {
      await repo.upsertItem(LiteratureItem(id: '', title: title));
    }
    await showLibrary(tester, Size(width, 800));
  }

  Future<void> clickPaper(
    WidgetTester tester,
    String title, {
    bool ctrl = false,
  }) async {
    if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.text(title), kind: ui.PointerDeviceKind.mouse);
    if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  Iterable<String> selection() =>
      library.selectedItems.map((item) => item.title);

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.windows,
    TargetPlatform.android,
  ]) {
    for (final width in [390.0, 1280.0]) {
      testWidgets('Reveal one stored PDF on $platform at width $width', (
        tester,
      ) async {
        final source = textPdf(dir, 'Test 论文', [
          ['Test'],
        ]);
        final paper = (await tester.runAsync(
          () => repo.importPdf(source.path, fetchOnline: false),
        ))!;
        final path = repo.resolvePdfPath(paper.pdfSha256)!;
        final folder = File(path).parent;
        expect(
          folder.uri.pathSegments.where((s) => s.isNotEmpty).last,
          paper.pdfSha256,
        );
        expect(folder.listSync().map((f) => f.path), [path]);
        source.deleteSync();
        final shown = <(String, String)>[];
        library.dispose();
        library = LibraryViewModel(
          repository: repo,
          onDemandFetchItem: (_) => fail('Local PDFs must work offline'),
          revealFile: (file, title) async {
            shown.add((file, title));
            return true;
          },
        );
        await showLibrary(tester, Size(width, 800));
        final row = find.text(paper.title).first;
        if (platform == TargetPlatform.android) {
          await tester.longPress(row);
          await tester.pumpAndSettle();
          await tap(tester, find.byTooltip('批量操作'));
        } else {
          await tester.tap(
            row,
            kind: ui.PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await tester.pumpAndSettle();
        }
        final reveal = find.text('打开文件目录');
        final menuItem = find.ancestor(
          of: reveal,
          matching: find.byType(PopupMenuItem<String>),
        );
        expect(menuItem, findsOneWidget);
        expect(
          find.descendant(of: menuItem, matching: find.byType(Icon)),
          findsNothing,
        );
        await tap(tester, reveal);
        expect(shown, [(path, paper.title)]);
        expect(opened, isNull);
        expect(selection(), [paper.title]);
        await tester.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(platform));
    }
  }

  test('Reveal only fetches missing PDFs and reports errors', () async {
    final paper = LiteratureItem(
      id: 'cloud',
      title: 'Cloud',
      pdfSha256: 'a' * 64,
    );
    final fetched = <String>[];
    final shown = <String>[];
    String? downloadPath;
    library.dispose();
    library = LibraryViewModel(
      repository: repo,
      onDemandFetchItem: (item) async {
        fetched.add(item.id);
        return downloadPath;
      },
      revealFile: (file, _) async {
        shown.add(file);
        return false;
      },
    );
    await library.showPdfInFolder(
      const LiteratureItem(id: 'no', title: 'No PDF'),
    );
    await library.showPdfInFolder(paper.copyWith(itemType: ItemType.note));
    await library.showPdfInFolder(paper.copyWith(deleted: true));
    expect(fetched, isEmpty);
    await library.showPdfInFolder(paper);
    expect(library.statusMessage, contains('本机没有'));
    expect(shown, isEmpty);
    downloadPath = textPdf(dir, 'Fetched', [
      ['Cloud'],
    ]).path;
    await library.showPdfInFolder(paper);
    expect(fetched, ['cloud', 'cloud']);
    expect(shown, [downloadPath]);
    expect(library.statusMessage, contains('文件管理器'));
  });

  testWidgets(
    'Ctrl-click toggles immediately without opening papers, plain clicks select and double-click opens',
    (tester) async {
      await showPapers(tester);
      await clickPaper(tester, 'Alpha');
      expect(library.selectedItem?.title, 'Alpha');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlRight);
      final mouse = await tester.startGesture(
        tester.getCenter(find.text('Gamma')),
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlRight);
      await mouse.up();
      await tester.pump();
      expect(selection(), unorderedEquals(['Alpha', 'Gamma']));
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(library.selectedItem, isNull);
      expect(find.byTooltip('在新标签页打开精读画布（或双击条目）'), findsNothing);
      await clickPaper(tester, 'Gamma', ctrl: true);
      expect(library.selectedItem?.title, 'Alpha');
      await clickPaper(tester, 'Gamma', ctrl: true);
      await clickPaper(tester, 'Beta', ctrl: true);
      expect(library.selectedCount, 3);
      await clickPaper(tester, 'Beta');
      expect(selection(), ['Beta']);
      expect(opened, isNull);
      await tester.pump(const Duration(milliseconds: 80));
      await clickPaper(tester, 'Beta');
      expect(opened?.title, 'Beta');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(selection(), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Selection follows IDs across sort and batch actions, and excludes filtered papers',
    (tester) async {
      final folder = await repo.createCollection(name: 'Research');
      await showPapers(tester);
      await clickPaper(tester, 'Alpha');
      await clickPaper(tester, 'Gamma', ctrl: true);
      await tap(tester, find.text('标题'));
      expect(selection(), ['Alpha', 'Gamma']);
      await tester.tap(
        find.text('Alpha'),
        kind: ui.PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('查看/编辑条目详情'), findsNothing);
      expect(find.text('打开文件目录'), findsNothing);
      await tap(tester, find.text('添加星标'));
      expect(
        library.allItems.where((i) => i.starred).map((i) => i.title),
        unorderedEquals(['Alpha', 'Gamma']),
      );
      final drag = await tester.startGesture(
        tester.getCenter(find.text('Gamma')),
        kind: ui.PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(-30, 0));
      await tester.pump();
      await drag.moveTo(tester.getCenter(find.text('Research')));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        library.allItems
            .where((i) => i.collectionIds.contains(folder.id))
            .map((i) => i.title),
        unorderedEquals(['Alpha', 'Gamma']),
      );
      await clickPaper(tester, 'Beta', ctrl: true);
      await tap(tester, find.text('星标条目'));
      expect(selection(), ['Alpha', 'Gamma']);
      library.setSearchText('Alpha');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(library.selectedItem?.title, 'Alpha');
      library.setSearchText('');
      await tester.pump(const Duration(milliseconds: 150));
      expect(selection(), ['Alpha']);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Delete confirms the group once and trash restores only selected papers',
    (tester) async {
      await showPapers(tester, width: 800);
      await clickPaper(tester, 'Alpha');
      await clickPaper(tester, 'Gamma', ctrl: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(find.text('将这 2 项移入回收站？'), findsOneWidget);
      await tap(tester, find.text('取消'));
      expect(library.items, hasLength(3));
      expect(library.selectedCount, 2);
      await tap(tester, find.byTooltip('移入回收站'));
      await tap(tester, find.text('移入回收站'));
      expect(library.items.single.title, 'Beta');
      expect(selection(), isEmpty);
      library.setScopeTrash();
      await tester.pumpAndSettle();
      await clickPaper(tester, 'Gamma');
      await clickPaper(tester, 'Alpha', ctrl: true);
      await tap(tester, find.byTooltip('还原到文库'));
      expect(library.trashedItems, isEmpty);
      expect(library.allItems, hasLength(3));
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Ctrl-click also selects in the compact card layout without opening a canvas',
    (tester) async {
      await showPapers(tester, width: 480);
      await clickPaper(tester, 'Alpha', ctrl: true);
      await clickPaper(tester, 'Gamma', ctrl: true);
      expect(selection(), unorderedEquals(['Alpha', 'Gamma']));
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(opened, isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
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
