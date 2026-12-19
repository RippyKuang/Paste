import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/view_models/literature_graph.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';
import 'package:paste_app/ui/features/library/widgets/link_picker_dialog.dart';
import 'package:paste_app/ui/features/library/widgets/related_graph.dart';
import 'package:paste_app/ui/features/library/widgets/related_items_pane.dart';
import 'package:pdfrx/pdfrx.dart' show Pdfrx, pdfrxFlutterInitialize;

import 'text_pdf.dart';

// The importer only indexes the first five pages. Put all reference entries on
// an unvisited sixth page and a misleading title in the body.
File _paper(Directory dir, String name, List<String> refs) =>
    textPdf(dir, name, [
      for (int i = 0; i < 5; i++) ['Body text about Unrelated Results.'],
      ['References', ...refs],
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });
  late Directory dir;
  late PasteFfiService ffi;
  late LibraryRepository repo;
  late LibraryViewModel vm;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paste_citations_');
    ffi = PasteFfiService.open(dir.path);
    repo = LibraryRepository(ffi: ffi);
    vm = LibraryViewModel(repository: repo);
  });

  tearDown(() {
    vm.dispose();
    ffi.dispose();
    dir.deleteSync(recursive: true);
  });

  test('Analysis reads unvisited PDF tails across collections and caches both directions', () async {
    final subset = await repo.createCollection(name: 'Subset');
    final target = await repo.upsertItem(
      const LiteratureItem(
        id: '',
        title: 'Earlier Method',
        doi: '10.1234/earlier',
      ),
    );
    await repo.upsertItem(
      const LiteratureItem(id: '', title: 'Unrelated Results'),
    );
    final middle = await repo.importPdf(
      _paper(dir, 'Important Study', [
        '[1] A. Earlier Method. doi:10.1234/EARLIER.',
      ]).path,
      fetchOnline: false,
      collectionIds: [subset.id],
    );
    final later = await repo.importPdf(
      _paper(dir, 'Later Work', ['[1] B. Important Study, 2008.']).path,
      fetchOnline: false,
    );
    vm.setScopeCollection(subset.id);
    await vm.reloadSilently();
    expect(vm.items.single.id, middle.id);
    await vm.citations.load(vm.allItems, middle);
    expect(vm.citations.failed, isFalse);
    expect(vm.citations.completed, 2);
    expect(vm.citations.references(middle.id), {target.id: 'doi'});
    expect(vm.citations.citedBy(middle.id), {later.id: 'title'});
    expect(vm.citations.references(later.id).keys, [middle.id]);
    expect(vm.citations.citedBy(target.id).keys, [middle.id]);
    expect((await repo.getItemLinks(middle.id)).outgoing, isEmpty);

    // Only the middle paper is in the active folder. Follow both directions
    // through it without adding the unrelated paper from the same library.
    for (final start in [target, later]) {
      final graph = LiteratureGraph(
        root: start,
        lookup: vm.findItemById,
        citations: vm.citations,
        links: const [],
      );
      expect(graph.nodes.map((item) => item.id), [
        start.id,
        middle.id,
        start == later ? target.id : later.id,
      ]);
      expect(graph.edges, hasLength(2));
      for (final edge in graph.edges) {
        expect(edge.reverse, start == target);
        expect(edge.forward, start == later);
      }
    }

    await vm.deleteItem(target.id);
    await vm.citations.load(vm.allItems, middle);
    expect(vm.citations.total, 0);
    expect(vm.citations.references(middle.id), isEmpty);
    await vm.restoreItem(target.id);
    await vm.citations.load(vm.allItems, middle);
    expect(vm.citations.references(middle.id), {target.id: 'doi'});
  });

  testWidgets(
    'Related tab filters while typing and keeps manual links separate',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final source = await repo.upsertItem(
        const LiteratureItem(id: '', title: 'Source paper'),
      );
      final target = await repo.upsertItem(
        const LiteratureItem(
          id: '',
          title: 'Robotic Motion',
          year: 2023,
          doi: '10.1234/motion',
          authors: [Author(given: 'Li', family: 'Zhang')],
        ),
      );
      await repo.upsertItem(const LiteratureItem(id: '', title: 'Other study'));
      ffi.invoke('index_pdf_page_text', {
        'itemId': source.id,
        'pageIndex': 8,
        'text': 'References\nRobotic motion.',
      });
      await vm.reloadSilently();
      vm.toggleInspector(true);
      await vm.selectItem(source.id);
      await tester.runAsync(() => vm.citations.load(vm.allItems, source));
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: LibraryScreen(
              viewModel: vm,
              onOpenCanvas: (item, {initialPage}) => opened.add(item.id),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      final graph = find.byType(RelatedGraph);
      final viewport = find.byType(GraphViewport);
      Future<void> showGraph() async {
        await tester.runAsync(() => vm.graphLinks());
        await tester.tap(find.text('关系图谱'));
        await settleGraph(tester);
        expect(graph, findsOneWidget);
        expect(find.byType(RelatedItemsPane), findsNothing);
      }

      expect(graph, findsNothing);
      expect(
        tester.getCenter(find.text('相关')).dx,
        lessThan(tester.getCenter(find.text('关系图谱')).dx),
      );
      await tap(find.text('相关'));
      expect(graph, findsNothing);
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('被引'), findsOneWidget);
      expect(find.textContaining('标题匹配'), findsOneWidget);
      await tap(find.text('添加关联'));
      Finder inPicker(Finder match) =>
          find.descendant(of: find.byType(LinkPickerDialog), matching: match);
      final fields = inPicker(find.byType(TextField));
      expect(inPicker(find.text(source.title)), findsNothing);
      expect(inPicker(find.text('Other study')), findsOneWidget);
      await tester.enterText(fields.first, 'zhANG 2023');
      await tester.pump();
      expect(inPicker(find.text('Other study')), findsNothing);
      await tap(inPicker(find.text(target.title)));
      await tester.enterText(fields.first, 'missing keyword');
      await tester.pump();
      expect(inPicker(find.text('没有匹配的条目')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(inPicker(find.byType(FilledButton)))
            .onPressed,
        isNull,
      );
      await tester.enterText(fields.first, '10.1234/motion');
      await tester.pump();
      await tap(inPicker(find.text(target.title)));
      await tester.enterText(fields.last, 'Compare data');
      await tap(inPicker(find.text('关联')));
      expect(vm.selectedItemLinks.outgoing.single.dstItemId, target.id);
      expect(find.textContaining('Compare data'), findsOneWidget);
      await showGraph();
      final combined = tester
          .widget<GraphViewport>(viewport)
          .graph
          .edges
          .single;
      expect(combined.forward && combined.manual, isTrue);
      expect(combined.reverse, isFalse);
      LiteratureGraph shown() => tester.widget<GraphViewport>(viewport).graph;
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('手动关联'), findsOneWidget);
      expect(find.text('被引'), findsNothing);
      await tap(find.text('相关'));
      await tap(find.text('添加关联'));
      expect(inPicker(find.text(target.title)), findsNothing);
      await tap(inPicker(find.text('取消')));
      await tap(find.byTooltip('移除关联'));
      expect(vm.selectedItemLinks.outgoing, isEmpty);
      expect(find.textContaining('标题匹配'), findsOneWidget);
      await showGraph();
      final citation = tester
          .widget<GraphViewport>(viewport)
          .graph
          .edges
          .single;
      expect(citation.manual, isFalse);
      expect(citation.forward, isTrue);
      await exerciseCamera(
        tester,
        tester.widget<GraphViewport>(viewport).graph,
      );
      expect(
        find.descendant(of: graph, matching: find.textContaining('Zhang')),
        findsNothing,
      );
      expect(
        find.descendant(of: graph, matching: find.textContaining('2023')),
        findsNothing,
      );
      expect(find.byTooltip(target.title), findsNothing);
      final title = find.descendant(
        of: graph,
        matching: find.text(target.title),
      );
      final dot = find.byKey(ValueKey('graph-node-${target.id}'));
      final before = tester.getCenter(dot);
      await tester.tap(title, kind: ui.PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(vm.selectedItem!.id, source.id);
      expect(shown().nodes.first.id, source.id);
      expect(tester.getCenter(dot), before);
      expect(opened, isEmpty);
      expect(tester.widget<Text>(title).maxLines, isNull);
      expect(tester.widget<Text>(title).style?.color, PasteColors.accent);
      await tester.tapAt(tester.getTopLeft(viewport) + const Offset(6, 6));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(title).maxLines, isNotNull);
      await doubleClick(tester, dot, ui.PointerDeviceKind.mouse);
      expect(opened, [target.id]);
      expect(vm.selectedItem!.id, source.id);
      await vm.selectItem(target.id);
      await settleGraph(tester);
      final backlink = tester.widget<GraphViewport>(viewport).graph;
      expect(backlink.nodes.first.id, target.id);
      expect(backlink.nodes.last.id, source.id);
      expect(backlink.edges.single.reverse, isTrue);
      expect(
        find.descendant(of: graph, matching: find.text(source.title)),
        findsOneWidget,
      );
      await tap(find.text('相关'));
      expect(find.text(source.title), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'A wide inspector adapts on resize and keeps the whole citation graph',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final papers = <LiteratureItem>[];
      for (final title in [
        'Learning Motion Primitives',
        'A Computationally Efficient Motion Primitive for Quadrocopter Trajectory Generation in Complex Environments',
        'Optimal Path Planning',
        'Vision Guided Control',
        'Online Semantic Mapping',
        'Rotor Dynamics',
      ]) {
        papers.add(await repo.upsertItem(LiteratureItem(id: '', title: title)));
      }
      for (final (from, to) in [(0, 1), (1, 2), (3, 0), (4, 3)]) {
        ffi.invoke('index_pdf_page_text', {
          'itemId': papers[from].id,
          'pageIndex': 8,
          'text': 'References\n${papers[to].title}.',
        });
      }
      await repo.addDocLink(
        DocLinkModel(
          id: '',
          srcItemId: papers[5].id,
          dstItemId: papers.first.id,
        ),
      );
      await vm.reloadSilently();
      vm.toggleInspector(true);
      await vm.selectItem(papers.first.id);
      await tester.runAsync(() => vm.citations.load(vm.allItems, papers.first));
      await tester.runAsync(() => vm.graphLinks());
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: LibraryScreen(
              viewModel: vm,
              onOpenCanvas: (item, {initialPage}) => opened.add(item.id),
            ),
          ),
        ),
      );
      await tester.tap(find.text('关系图谱'));
      await settleGraph(tester);
      final inspector = find.byType(RelatedGraph);
      final viewport = find.byType(GraphViewport);
      LiteratureGraph graph() => tester.widget<GraphViewport>(viewport).graph;
      expect(graph().nodes, hasLength(6));
      expect(graph().edges.where((e) => e.forward), hasLength(2));
      expect(graph().edges.where((e) => e.reverse), hasLength(2));
      Future<void> dragDivider(double dx) async {
        final edge = tester.getTopLeft(inspector) + const Offset(-2, 60);
        await tester.dragFrom(
          edge,
          Offset(dx, 0),
          kind: ui.PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
      }

      await dragDivider(-1200);
      final wide = tester.getSize(inspector).width;
      expect(wide, greaterThan(1000));
      for (final width in [1280.0, 1040.0, 1920.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(tester.getSize(inspector).width, closeTo(width - 644, 1));
        expect(tester.getSize(find.text('标题')).width, greaterThan(55));
      }
      await dragDivider(1200);
      expect(tester.getSize(inspector).width, 270);
      expect(graph().nodes, hasLength(6));
      expect(graph().edges, hasLength(5));
      expect(graph().edges.where((edge) => edge.manual), hasLength(1));
      // The legend only describes the graph, even in the narrow inspector.
      for (final label in ['引用', '手动关联']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(graph().nodes, hasLength(6));
        expect(graph().edges, hasLength(5));
      }

      // A target outside the list filter must not open on a single click.
      vm.setSearchText('Learning Motion Primitives');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(vm.items.map((i) => i.id), isNot(contains(papers[1].id)));
      final dot = find.byKey(ValueKey('graph-node-${papers[1].id}'));
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.moveTo(tester.getCenter(dot));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byTooltip(papers[1].title), findsNothing);
      await mouse.removePointer();
      await tester.tap(dot);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      final full = find.descendant(
        of: viewport,
        matching: find.text(papers[1].title),
      );
      expect(tester.widget<Text>(full).maxLines, isNull);
      expect(
        tester.getRect(viewport).contains(tester.getTopLeft(full)),
        isTrue,
      );
      expect(
        tester.getRect(viewport).contains(tester.getBottomRight(full)),
        isTrue,
      );
      await doubleClick(tester, dot, ui.PointerDeviceKind.mouse);
      expect(opened, [papers[1].id]);
      expect(vm.selectedItem?.id, papers.first.id);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('Mutual citations share one edge with arrows at both ends', () async {
    final first = await repo.upsertItem(
      const LiteratureItem(id: '', title: 'Trajectory Generation Methods'),
    );
    final second = await repo.upsertItem(
      const LiteratureItem(id: '', title: 'Learning Robot Dynamics'),
    );
    for (final (from, to) in [(first, second), (second, first)]) {
      ffi.invoke('index_pdf_page_text', {
        'itemId': from.id,
        'pageIndex': 8,
        'text': 'References\n${to.title}.',
      });
    }
    await vm.reloadSilently();
    await vm.citations.load(vm.allItems, first);
    final graph = LiteratureGraph(
      root: first,
      lookup: vm.findItemById,
      citations: vm.citations,
      links: const [],
    );
    expect(graph.edges.single, (
      from: 0,
      to: 1,
      forward: true,
      reverse: true,
      manual: false,
    ));
  });

  test('Deep cycles keep cross-links but deleted neighbors do not bridge components', () {
    final items = {
      for (var i = 0; i < 1204; i++)
        '$i': LiteratureItem(id: '$i', title: 'Paper $i', deleted: i == 1201),
    };
    DocLinkModel link(int a, int b) =>
        DocLinkModel(id: '', srcItemId: '$a', dstItemId: '$b');
    final graph = LiteratureGraph(
      root: items['0']!,
      lookup: (id) => items[id],
      citations: vm.citations,
      links: [
        for (var i = 0; i < 1203; i++) link(i + 1, i),
        link(0, 1),
        link(2, 0),
        link(1, 1),
        link(0, 2000),
      ],
    );
    expect(graph.nodes, hasLength(1201));
    expect(graph.edges, hasLength(1201));
    expect(graph.layout().toSet(), hasLength(graph.nodes.length));
  });

  testWidgets('Slow touch drag in the tablet graph stays in the open drawer', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 960);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const paper = LiteratureItem(id: 'root', title: 'Paper');
    const other = LiteratureItem(id: 'linked', title: 'Other');
    final graph = LiteratureGraph(
      root: paper,
      lookup: (id) => id == paper.id ? paper : other,
      citations: vm.citations,
      links: [
        DocLinkModel(id: 'link', srcItemId: paper.id, dstItemId: other.id),
      ],
    );
    final scaffold = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: PasteTheme.light(),
        home: Scaffold(
          key: scaffold,
          endDrawer: Drawer(
            width: 340,
            child: Column(
              children: [
                const SizedBox(height: 56),
                Expanded(
                  child: GraphViewport(graph: graph, onOpen: (_) {}),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    scaffold.currentState!.openEndDrawer();
    await tester.pumpAndSettle();
    final viewport = find.byType(GraphViewport);
    final origin = tester.getTopLeft(viewport);
    final node = find.byKey(const ValueKey('graph-node-root'));
    final linked = find.byKey(const ValueKey('graph-node-linked'));
    final start = tester.getCenter(node);
    final still = tester.getCenter(linked);
    Future<void> slowDrag(Offset from) async {
      final gesture = await tester.startGesture(
        from,
        kind: ui.PointerDeviceKind.touch,
      );
      for (var step = 0; step < 18; step++) {
        await gesture.moveBy(const Offset(4, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.getTopLeft(viewport), origin);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(scaffold.currentState!.isEndDrawerOpen, isTrue);
    }

    await slowDrag(start);
    expect(tester.getCenter(node).dx - start.dx, greaterThan(55));
    expect(tester.getCenter(linked), still);
    await slowDrag(origin + const Offset(20, 15));
    expect(tester.getCenter(linked).dx - still.dx, greaterThan(55));
    // Outside the graph, the standard drawer drag should still work.
    await tester.dragFrom(origin + const Offset(30, -24), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(scaffold.currentState!.isEndDrawerOpen, isFalse);
  });

  testWidgets('Phone graph includes indirect links, cycles, drag and pinch', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final paper = await repo.upsertItem(
      const LiteratureItem(id: '', title: 'Selected paper', year: 2026),
    );
    final others = <LiteratureItem>[];
    for (var i = 0; i < 8; i++) {
      final item = await repo.upsertItem(
        LiteratureItem(id: '', title: 'Related $i', year: 2021),
      );
      others.add(item);
      await repo.addDocLink(
        DocLinkModel(
          id: '',
          srcItemId: i == 7 ? others.first.id : paper.id,
          dstItemId: item.id,
        ),
      );
    }
    await repo.addDocLink(
      DocLinkModel(id: '', srcItemId: others.last.id, dstItemId: others[1].id),
    );
    await repo.upsertItem(const LiteratureItem(id: '', title: 'Disconnected'));
    await vm.reloadSilently();
    await tester.runAsync(() => vm.citations.load(vm.allItems, paper));
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: PasteTheme.light(),
        home: Scaffold(
          body: LibraryScreen(
            viewModel: vm,
            onOpenCanvas: (item, {initialPage}) => opened.add(item.id),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text(paper.title),
      matching: find.byType(Card),
    );
    await tester.tap(
      find.descendant(of: card, matching: find.byTooltip('分类、标签与详情')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => vm.graphLinks());
    expect(find.text('相关'), findsOneWidget);
    await tester.tap(find.text('关系图谱'));
    await settleGraph(tester);
    final graph = tester
        .widget<GraphViewport>(find.byType(GraphViewport))
        .graph;
    expect(
      graph.nodes.map((n) => n.id),
      unorderedEquals([paper.id, ...others.map((i) => i.id)]),
    );
    expect(graph.edges, hasLength(9));
    expect(graph.edges.every((e) => e.manual), isTrue);
    expect(find.byTooltip('下一组关系'), findsNothing);
    await exerciseCamera(tester, graph, pinch: true);
    final root = find.byKey(ValueKey('graph-node-${paper.id}'));
    await tester.tap(root);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.byType(GraphViewport), findsOneWidget);
    final next = graph.nodes[1];
    await doubleClick(
      tester,
      find.byKey(ValueKey('graph-node-${next.id}')),
      ui.PointerDeviceKind.touch,
    );
    expect(opened, [next.id]);
    expect(find.byType(GraphViewport), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

Future<void> doubleClick(
  WidgetTester tester,
  Finder node,
  ui.PointerDeviceKind kind,
) async {
  await tester.tap(node, kind: kind);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(node, kind: kind);
  await tester.pumpAndSettle();
}

Future<void> settleGraph(WidgetTester tester) async {
  // Manual links are read by a real worker outside the widget test clock.
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

Future<void> exerciseCamera(
  WidgetTester tester,
  LiteratureGraph graph, {
  bool pinch = false,
}) async {
  Offset point(int i) =>
      tester.getCenter(find.byKey(ValueKey('graph-node-${graph.nodes[i].id}')));
  Future<void> reset() async {
    await tester.tap(find.byTooltip('适配图谱'));
    await tester.pumpAndSettle();
  }

  final initialRoot = point(0), initialNeighbor = point(1);
  final kind = pinch ? ui.PointerDeviceKind.touch : ui.PointerDeviceKind.mouse;
  await tester.dragFrom(initialNeighbor, const Offset(46, 25), kind: kind);
  await tester.pumpAndSettle();
  expect((point(1) - initialNeighbor).distance, greaterThan(15));
  expect((point(0) - initialRoot).distance, lessThan(.01));
  await reset();
  // Fitting recenters the graph but keeps the dragged node's new position.
  final root = point(0), neighbor = point(1);
  final change = (neighbor - root) - (initialNeighbor - initialRoot);
  expect(change.distance, greaterThan(10));
  final origin = tester.getTopLeft(find.byType(GraphViewport));
  await tester.dragFrom(
    origin + const Offset(15, 12),
    const Offset(38, 34),
    kind: kind,
  );
  await tester.pumpAndSettle();
  expect((point(0) - root).distance, greaterThan(12));
  expect(((point(0) - root) - (point(1) - neighbor)).distance, lessThan(.01));
  await reset();
  final before = (neighbor - root).distance;
  if (pinch) {
    final focus = (root + neighbor) / 2;
    final a = await tester.startGesture(
      focus - const Offset(48, 0),
      pointer: 44,
    );
    final b = await tester.startGesture(
      focus + const Offset(48, 0),
      pointer: 45,
    );
    for (int i = 0; i < 5; i++) {
      await a.moveBy(const Offset(-6, 0));
      await b.moveBy(const Offset(6, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
  } else {
    await tester.sendEventToBinding(
      PointerScrollEvent(position: root, scrollDelta: const Offset(0, -90)),
    );
  }
  await tester.pumpAndSettle();
  expect((point(1) - point(0)).distance, greaterThan(before * 1.1));
  await reset();
  expect((point(1) - neighbor).distance, lessThan(.01));
}
