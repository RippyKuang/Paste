import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/view_models/pdf_links.dart';
import 'package:paste_app/ui/features/canvas/view_models/pdf_visual_references.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/canvas/widgets/pdf_link_preview.dart';
import 'package:paste_app/ui/features/canvas/widgets/reader_scrollbar.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_fixture.dart';
import 'text_pdf.dart';

const _paper = [
  [
    'See [2] and [1, 3-5].',
    'A date [2022] and a missing entry [40].',
    'https://example.org/Project.',
    'Figure 1',
  ],
  ['Body text.'],
  [
    'References',
    '1. First author. First work, 2001.',
    '2. Second author. A longer title with',
    'a continuation line, 2002.',
    '3. Third author. Third work, 2003.',
    'Appendix A',
    'Additional data.',
  ],
];

const _annotations = {
  0:
      '<< /Type /Annot /Subtype /Link /Rect [60 696 216 711] '
      '/A << /S /URI /URI (https://example.org/Project) >> >> '
      '<< /Type /Annot /Subtype /Link /Rect [60 678 108 693] '
      '/Dest [5 0 R /XYZ 60 600 null] >>',
};

PdfPageRawText _raw(List<(double, double, String)> rows) {
  final text = StringBuffer();
  final rects = <PdfRect>[];
  for (final (x, y, line) in rows) {
    text.writeln(line);
    for (var i = 0; i <= line.length; i++) {
      rects.add(PdfRect(x + 5 * i, 800 - y, x + 5 * i + 5, 790 - y));
    }
  }
  return PdfPageRawText(text.toString(), rects);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('paste_references_'));
  tearDown(() => deletePdfFixture(dir));

  test(
    'Numeric entries can span columns, without absorbing the next entry',
    () {
      final raw = _raw([
        (40, 680, '参考文献'),
        (40, 710, '[1] Author. Soft hy\u0002phen.'),
        (60, 725, 'Continued in the next column,'),
        (325, 52, 'Journal, 2020.'),
        (310, 66, '[2] Another author, 2021.'),
        (310, 90, '附录'),
      ]);
      final refs = pdfReferences(4, raw, 800);
      expect(refs.map((r) => r.number), [1, 2]);
      expect(
        refs.first.text,
        '[1] Author. Soft hyphen. Continued in the next column, Journal, 2020.',
      );
      expect(refs.first.lines, hasLength(3));
      expect(refs.first.blocks, hasLength(2));
      expect(refs.last.text, endsWith('2021.'));
      expect(
        pdfReferences(
          0,
          _raw([
            (20, 150, '1. Introduction'),
            (20, 175, '2. Methods'),
            (20, 190, '[9] was used as a baseline.'),
          ]),
          800,
        ),
        isEmpty,
      );
    },
  );

  test('Lookup stays in the inserted PDF, shares reads and ignores unknown numbers', () async {
    final doc = await PdfDocument.openFile(
      textPdf(dir, 'citations', _paper).path,
    );
    addTearDown(doc.dispose);
    final reads = <int>[];
    final pages = [...doc.pages, ...doc.pages];
    final index = PdfLinkIndex(pages, (i) {
      reads.add(i);
      return pages[i].loadText();
    });
    await index.prepare(3, (await pages[3].loadText())!);
    final marks = index.onPage(3).where((m) => m.number != null).toList();
    expect(marks.map((m) => m.number), [2, 1, 3, 5, 40]);
    expect(reads, isEmpty);
    marks.first.destination = const PdfDest(3, PdfDestCommand.xyz, [
      60,
      700,
      null,
    ]);
    final refs = await Future.wait([
      index.resolve(marks.first),
      index.resolve(marks[1]),
    ]);
    expect(reads, [5]);
    expect(refs.first!.source, 5);
    expect(
      refs.first!.text,
      '2. Second author. A longer title with a continuation line, 2002.',
    );
    expect(refs.first!.lines, hasLength(2));
    expect(refs.first!.blocks, hasLength(1));
    expect(refs.last!.number, 1);
    expect(await index.resolve(marks.last), isNull);
    expect(reads, [5, 4, 3]);
    index.dispose();
    expect(await index.resolve(marks[1]), isNull);
  });

  test('Match first author and year, preserve suffixes and refuse ambiguous matches', () async {
    final doc = await PdfDocument.openFile(textPdf(dir, 'year', _paper).path);
    addTearDown(doc.dispose);
    final body = _raw([(30, 30, 'Lee et al. (2022b) and (Doe, 2021).')]);
    final bibliography = _raw([
      (40, 60, 'References'),
      (40, 75, 'J. Lee, R. Miller. One paper.'),
      (52, 89, 'Journal, 2022a.'),
      (40, 106, 'J. Lee, R. Miller. Another paper.'),
      (52, 118, 'Journal, 2022b.'),
      (40, 135, 'Doe, A. Science, 2021.'),
      (40, 153, 'Doe, B. Systems, 2021.'),
    ]);
    final index = PdfLinkIndex(
      doc.pages,
      (i) async => i == 2 ? bibliography : body,
    );
    await index.prepare(0, body);
    final marks = index.onPage(0).where((m) => m.authorYear != null);
    expect(marks, hasLength(2));
    expect(
      (await index.resolve(marks.first))!.text,
      contains('Another paper.'),
    );
    expect(await index.resolve(marks.last), isNull);
  });

  test(
    'Resolve a PDF destination and merge detected and embedded URI boxes',
    () async {
      final doc = await PdfDocument.openFile(
        textPdf(dir, 'links', _paper, annotations: _annotations).path,
      );
      addTearDown(doc.dispose);
      final index = PdfLinkIndex(doc.pages, (i) => doc.pages[i].loadText());
      await index.prepare(0, (await doc.pages.first.loadText())!);
      final links = index.onPage(0);
      expect(
        links.where((l) => l.url != null).single.url.toString(),
        'https://example.org/Project',
      );
      final jump = links.singleWhere((l) => l.destination != null);
      final result = (await index.resolve(jump))!;
      expect(result.source, 1);
      expect(result.point, const Offset(60, 242));
      for (final bad in [
        'javascript:alert(1)',
        'file:///tmp/a',
        'https://user@host.org',
        'data:text/html,abc',
        'http:///nodomain',
      ]) {
        expect(isPdfWebLink(Uri.tryParse(bad)), isFalse);
      }
    },
  );

  const figure =
      'q 1 0 0 rg 60 650 210 55 re f Q '
      'BT /F1 10 Tf 60 634 Td (Figure 1. A red rectangle.) Tj ET';

  test('Visuals resolve by kind and number, crop real pixels and stay inside one PDF', () async {
    final pdf = textPdf(
      dir,
      'visuals',
      [
        ['Compare Fig. 1, Table I, Eq. (1) and Figure 42.', 'See (1).'],
        ['Body text.'],
        [],
        [],
      ],
      graphics: {
        1: figure,
        2:
            'BT /F1 10 Tf 140 640 Td (TABLE I) Tj ET '
            '60 630 240 1 re f 60 590 240 1 re f '
            'BT /F1 11 Tf 90 608 Td (Sample data) Tj ET',
        3: 'BT /F1 12 Tf 170 580 Td (a + b = c) Tj 330 0 Td ((1)) Tj ET',
      },
    );
    final doc = await PdfDocument.openFile(pdf.path);
    addTearDown(doc.dispose);
    var reads = 0;
    final pages = [...doc.pages, ...doc.pages];
    final index = PdfLinkIndex(pages, (i) {
      reads++;
      return pages[i].loadText();
    });
    await index.prepare(4, (await pages[4].loadText())!);
    final marks = index.onPage(4).where((m) => m.visual != null).toList();
    expect(marks, hasLength(5));
    expect(await index.resolve(marks[2], cancelled: () => true), isNull);
    expect(reads, 0);
    for (final (i, kind) in VisualKind.values.indexed) {
      final target = (await index.resolve(marks[i]))!;
      expect(target.source, 5 + i);
      final visual = target.visual!;
      expect(visual.key.kind, kind);
      final page = pages[target.source];
      final image = (await visual.render(
        page,
        page.createCancellationToken(),
      ))!;
      addTearDown(image.dispose);
      expect(image.width, greaterThan(300));
      expect(visual.content, isNotNull);
      final repeat = (await visual.render(
        page,
        page.createCancellationToken(),
      ))!;
      addTearDown(repeat.dispose);
      expect((repeat.width, repeat.height), (image.width, image.height));
      if (kind == VisualKind.figure) {
        final pixels = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        final offset =
            4 * (image.width * (image.height ~/ 3) + image.width ~/ 2);
        expect(pixels.sublist(offset, offset + 4), [255, 0, 0, 255]);
      }
      if (kind == VisualKind.equation) expect(image.height, lessThan(100));
    }
    expect(await index.resolve(marks[3]), isNull);
    expect((await index.resolve(marks.last))!.source, 7);
    expect(reads, 3);
  });

  test('Chinese labels, figure panels and prose are distinct from captions and years', () {
    final raw = _raw([
      (50, 100, '如图 2(a)、表 3 和公式（4）所示。'),
      (50, 124, 'Fig. 2 illustrates the result (2023).'),
      (50, 160, '图 2：示意图'),
      (50, 188, '表 3 数据'),
      (475, 300, '（4）'),
    ]);
    final marks = visualMarks(raw, 600, 800).toList();
    expect(marks.where((m) => m.caption).map((m) => m.key.number), [
      '2',
      '3',
      '4',
    ]);
    expect(marks.where((m) => !m.caption).map((m) => m.key.number), [
      '2',
      '3',
      '4',
      '2',
    ]);
  });

  const size = Size(1060, 760);
  Future<CanvasViewModel> createReader() async {
    final ffi = PasteFfiService.open(dir.path);
    addTearDown(ffi.dispose);
    final path = textPdf(
      dir,
      'paper',
      _paper,
      annotations: _annotations,
      graphics: {1: figure},
    ).path;
    final item = await LibraryRepository(ffi: ffi)
        .importPdf(path, fetchOnline: false);
    final vm = CanvasViewModel(
      item: item,
      pdfPath: path,
      repository: CanvasRepository(ffi: ffi),
      clipboardService: ClipboardImageService(),
    );
    addTearDown(vm.dispose);
    await vm.initialize(size, 1);
    final page = vm.sourcePages.first!;
    final raw = (await page.loadText())!;
    final char = raw.charRects[raw.fullText.indexOf('2')];
    final origin = vm.layout.pages.first.pdfWorldRect;
    final pos = vm.worldToScreen(
      origin.x + (char.left + char.right) / 2,
      origin.y + page.height - (char.top + char.bottom) / 2,
    );
    final hit = vm.pdfLinkAt(pos)!;
    expect((await vm.resolveLink(hit))!.number, 2);
    await page.loadLinks();
    return vm;
  }

  test(
    'Page changes remap a reference, and deleting the destination disables it',
    () async {
      final vm = await createReader();
      final pdf = vm.layout.pages.first.pdfWorldRect;
      final hit = vm.pdfLinkAt(vm.worldToScreen(pdf.x + 90, pdf.y + 103))!;
      final ref = (await vm.resolveLink(hit))!;
      await vm.editPage(vm.layout.pages.first, PageAction.insertAfter, size);
      vm.followLink(hit, ref, size);
      expect(vm.referencePage, 3);
      await vm.editPage(vm.layout.pages.last, PageAction.delete, size);
      expect(vm.reference, isNull);
      expect(await vm.resolveLink(hit), isNull);
    },
  );

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.windows,
    TargetPlatform.android,
  ]) {
    testWidgets(
      'Preview, jump and return to the original camera on $platform',
      (tester) async {
        final mobile = platform == TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = mobile ? const Size(390, 760) : size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final vm = (await tester.runAsync(createReader))!;
        final opened = <Uri>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: PasteTheme.light(),
            home: Scaffold(
              body: SpatialCanvasScreen(
                viewModel: vm,
                onBackToLibrary: () {},
                openWebLink: (uri) async {
                  opened.add(uri);
                  return true;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final paper = find.byType(ReaderScrollbar);
        final viewport = tester.getSize(paper);
        final pdf = vm.layout.pages.first.pdfWorldRect;
        final local = vm.worldToScreen(pdf.x + 90, pdf.y + 103);
        expect(vm.pdfLinkAt(local)?.mark.number, 2);
        final point = tester.getTopLeft(paper) + local;
        final before = vm.pan;
        final zoom = vm.zoom;
        final preview = find.byType(PdfLinkPreview);
        // The PDFium futures were created outside the widget test's fake clock.
        Future<void> pumpReader() async {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pumpAndSettle();
        }

        final gesture = await tester.createGesture(
          kind: mobile
              ? ui.PointerDeviceKind.touch
              : ui.PointerDeviceKind.mouse,
        );
        if (mobile) {
          await gesture.down(point);
          await tester.pump(const Duration(milliseconds: 500));
          await gesture.up();
        } else {
          await gesture.addPointer(location: Offset.zero);
          await gesture.moveTo(point);
          await tester.pump(const Duration(milliseconds: 200));
        }
        await pumpReader();
        expect(vm.reference, isNull);
        expect(preview, findsOneWidget);
        expect(find.textContaining('Second author'), findsOneWidget);
        expect(find.textContaining('Third author'), findsNothing);
        await gesture.down(point);
        await gesture.up();
        await pumpReader();
        expect(preview, findsNothing);
        expect(vm.reference?.number, 2);
        expect(vm.currentVisiblePage(viewport), 2);
        expect(vm.canvas.highlights, isEmpty);
        expect(vm.canUndo, isFalse);
        await tester.tap(find.text('返回第 1 页'));
        await tester.pumpAndSettle();
        expect(vm.reference, isNull);
        expect((vm.pan - before).distance, lessThan(.001));
        expect(vm.zoom, zoom);
        // A second click/tap on the target dismisses just the temporary
        // marker, even with Android's default finger eraser enabled.
        await gesture.down(point);
        await gesture.up();
        await pumpReader();
        final target = vm.layout.pages.last.pdfWorldRect;
        final line = vm.reference!.lines.first.toUiRect().center;
        final marker =
            tester.getTopLeft(paper) +
            vm.worldToScreen(target.x + line.dx, target.y + line.dy);
        expect(tester.getRect(paper).contains(marker), isTrue);
        final atTarget = vm.pan;
        await gesture.down(marker);
        await gesture.up();
        await pumpReader();
        expect(vm.reference, isNull);
        expect(find.text('返回第 1 页'), findsNothing);
        expect(vm.currentVisiblePage(viewport), 2);
        expect(vm.pan, atTarget);
        expect(vm.zoom, zoom);
        expect(vm.canUndo, isFalse);
        vm.panBy(before - vm.pan, viewport);
        await pumpReader();
        Offset at(double y) =>
            tester.getTopLeft(paper) + vm.worldToScreen(pdf.x + 90, pdf.y + y);
        if (mobile) {
          await gesture.down(at(140));
          await tester.pump(const Duration(milliseconds: 500));
          await gesture.up();
        } else {
          await gesture.moveTo(at(140));
          await tester.pump(const Duration(milliseconds: 200));
        }
        await pumpReader();
        expect(opened, isEmpty);
        expect(find.text('https://example.org/Project'), findsOneWidget);
        await gesture.down(at(140));
        await gesture.up();
        await pumpReader();
        expect(opened.single.toString(), 'https://example.org/Project');
        expect((vm.pan - before).distance, lessThan(.001));
        if (mobile) {
          await gesture.down(at(158));
          await tester.pump(const Duration(milliseconds: 500));
          await gesture.up();
        } else {
          await gesture.moveTo(at(158));
          await tester.pump(const Duration(milliseconds: 200));
        }
        final picture = find.descendant(
          of: preview,
          matching: find.byType(RawImage),
        );
        for (var i = 0; i < 80 && picture.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(picture, findsOneWidget);
        expect(find.textContaining('图 1'), findsOneWidget);
        expect(vm.reference, isNull);
        expect(
          tester.getRect(paper).contains(tester.getCenter(picture)),
          isTrue,
        );
        await tester.tap(picture);
        await pumpReader();
        expect(vm.currentVisiblePage(viewport), 1);
        await tester.tap(find.text('返回第 1 页'));
        await tester.pumpAndSettle();
        if (mobile) {
          // Android defaults to the pen tool, with a separate finger action.
          // A pen stroke beginning on a URL must never launch the browser.
          expect(vm.tool, CanvasTool.pen);
          final pen = await tester.startGesture(
            at(140),
            kind: ui.PointerDeviceKind.stylus,
          );
          await pen.moveBy(const Offset(32, 3));
          await pen.up();
          await pumpReader();
          expect(opened, hasLength(1));
          expect(vm.canvas.strokes, hasLength(1));
          vm.setFingerAction(FingerAction.pan);
        } else {
          vm.setTool(CanvasTool.textSelect);
          await gesture.down(point);
          await gesture.moveBy(const Offset(28, 0));
          await gesture.up();
          await pumpReader();
          expect(vm.reference, isNull);
          expect(vm.selectionDraft?.text, contains('2'));
          vm.setTool(CanvasTool.panSelect);
          await tester.pumpAndSettle();
        }
        await gesture.down(point);
        await gesture.up();
        await pumpReader();
        expect(vm.reference?.number, 2);
        final blank = tester.getCenter(paper);
        await gesture.down(blank);
        await gesture.moveBy(const Offset(0, 55));
        await gesture.up();
        await pumpReader();
        expect(vm.reference?.number, 2);
        expect(vm.pan, isNot(atTarget));
        if (!mobile) vm.setTool(CanvasTool.textSelect);
        await gesture.down(blank);
        await gesture.up();
        await pumpReader();
        expect(vm.reference, isNull);
        vm.panBy(before - vm.pan, viewport);
        vm.setTool(CanvasTool.panSelect);
        await pumpReader();
        await gesture.down(point);
        await gesture.moveBy(const Offset(0, -55));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(vm.pan, isNot(before));
        expect(vm.reference, isNull);
        expect(preview, findsNothing);
        await gesture.removePointer();
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
