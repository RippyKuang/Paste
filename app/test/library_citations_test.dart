import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';
import 'package:paste_app/ui/features/library/widgets/link_picker_dialog.dart';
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
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: LibraryScreen(
              viewModel: vm,
              onOpenCanvas: (_, {initialPage}) {},
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('相关'));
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
      await tap(find.text('添加关联'));
      expect(inPicker(find.text(target.title)), findsNothing);
      await tap(inPicker(find.text('取消')));
      await tap(find.byTooltip('移除关联'));
      expect(vm.selectedItemLinks.outgoing, isEmpty);
      expect(find.textContaining('标题匹配'), findsOneWidget);
      await vm.selectItem(target.id);
      await tester.pumpAndSettle();
      expect(find.text(source.title), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
