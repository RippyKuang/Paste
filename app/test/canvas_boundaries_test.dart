import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/services/android_platform_service.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/library_models.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/widgets/canvas_painters.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const viewport = ui.Size(480, 480);
  const sheet = SheetConfig(
    sizeMode: CanvasSizeMode.customSize,
    customWidthPt: 400,
    customHeightPt: 400,
    bgPattern: PaperBackground.plain,
  );
  late Directory dir;
  late PasteFfiService ffi;
  late CanvasRepository repo;
  late CanvasViewModel vm;

  test(
    'Scrolling finds mixed-height pages and keeps gaps outside the paper',
    () {
      final layout = DocumentLayout.compute([
        for (var i = 0; i < 1000; i++)
          PdfPageMetrics(
            pageIndex: i,
            widthPt: 600,
            heightPt: i.isEven ? 800 : 400,
          ),
      ], const SheetConfig());
      final a = layout.pages[998].sheetWorldRect;
      final b = layout.pages.last.sheetWorldRect;
      expect(layout.pagesBetween(a.maxY, b.y).map((p) => p.pageIndex), [
        998,
        999,
      ]);
      expect(layout.pagesBetween(a.maxY + 1, b.y - 1), isEmpty);
      expect(layout.pagesBetween(b.maxY + 1, b.maxY + 100), isEmpty);
      expect(layout.worldToPageLocal(0, a.maxY)?.pageIndex, 998);
      expect(layout.worldToPageLocal(0, a.maxY + 1), isNull);
      expect(layout.worldToPageLocal(-1, b.center.dy), isNull);
      expect(layout.worldToPageLocal(0, b.maxY + 1), isNull);
      // Navigation in a gap uses the closer sheet center, even when the
      // taller sheet's edge is closer. Ink still cannot start in the gap.
      int? nearest(double y) =>
          layout.worldToPageLocal(-1, y, nearest: true)?.pageIndex;
      expect(nearest(-100), 0);
      expect(nearest(a.maxY + 1), 999);
      expect(nearest(b.maxY + 100), 999);
    },
  );

  Future<void> open({bool paper = false}) async {
    dir = Directory.systemTemp.createTempSync('paste_edges_');
    ffi = PasteFfiService.open(dir.path);
    repo = CanvasRepository(ffi: ffi);
    vm = CanvasViewModel(
      item: LiteratureItem(
        id: 'edge',
        title: 'Test',
        pageCount: 2,
        itemType: paper ? ItemType.article : ItemType.note,
      ),
      pdfPath: null,
      repository: repo,
      clipboardService: ClipboardImageService(),
    );
    addTearDown(() {
      vm.dispose();
      ffi.dispose();
      dir.deleteSync(recursive: true);
    });
    await vm.initialize(viewport, 2);
    vm.setTool(CanvasTool.pen);
  }

  Future<Uint8List> pixels() async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    SpatialPaperAndInkPainter(vm: vm).paint(canvas, viewport);
    ActiveInkOverlayPainter(vm: vm).paint(canvas, viewport);
    final picture = recorder.endRecording();
    final image = await picture.toImage(480, 480);
    final data = await image.toByteData();
    image.dispose();
    picture.dispose();
    return data!.buffer.asUint8List();
  }

  test('Pressure preview and committed ink have identical pixels, even at the paper edge', () async {
    await open();
    vm.setPenWidth(14);
    vm.setPenColor(0xffff0000);
    expect(vm.canUseNativeInk(viewport), isFalse);
    vm.setPressureEnabled(false);
    expect(vm.canUseNativeInk(viewport), isTrue);
    await vm.updateSheetConfig(sheet);
    expect(vm.canUseNativeInk(viewport), isFalse);
    vm.setPressureEnabled(true);
    final blank = await pixels();
    var rebuilds = 0;
    vm.addListener(() => rebuilds++);
    vm.beginStroke(const ui.Offset(40, 120), pressure: .1);
    for (var x = 41; x <= 420; x++) {
      vm.appendStrokePoint(
        ui.Offset(x.toDouble(), 120),
        pressure: x < 190 ? .1 : .95,
      );
    }
    expect(rebuilds, 0, reason: 'Live input only invalidates the ink overlay');
    final wet = await pixels();
    int thickness(int x) => [
      for (var y = 90; y < 150; y++)
        if (wet[4 * (480 * y + x) + 1] < 128) y,
    ].length;
    expect(thickness(260), greaterThan(thickness(80) * 1.6));
    expect(thickness(80), greaterThan(0));
    for (var y = 100; y < 140; y++) {
      final start = (y * 480 + 400) * 4;
      expect(wet.sublist(start, start + 80), blank.sublist(start, start + 80));
    }
    await vm.endStroke();
    expect(listEquals(wet, await pixels()), isTrue);
    expect(vm.canvas.strokes.single.points.last.x, closeTo(400, .001));
  });

  test('Only paper and its margins accept ink and formulas, with one undo across an excursion', () async {
    await open(paper: true);
    final page = vm.layout.pages.first;
    final r = page.sheetWorldRect;
    ui.Offset at(double x, double y) => vm.worldToScreen(r.x + x, r.y + y);
    for (final outside in [
      at(-2, 50),
      at(r.w + 2, 50),
      at(80, -5),
      at(80, r.h + 5),
    ]) {
      vm.beginStroke(outside, pressure: .4);
      vm.appendStrokePoint(at(42, 40), pressure: .6);
      await vm.endStroke();
      await vm.createNoteAtScreen(outside);
    }
    expect(vm.canvas.strokes, isEmpty);
    expect(vm.canvas.notes, isEmpty);
    vm.beginStroke(at(15, 30), pressure: .2);
    vm.appendStrokePoint(at(-15, 30), pressure: .8);
    vm.appendStrokePoint(at(-15, 80), pressure: .6);
    vm.appendStrokePoint(at(15, 80), pressure: .4);
    expect(vm.activeInkSegments, hasLength(2));
    await vm.endStroke();
    final parts = vm.canvas.strokes;
    expect(parts, hasLength(2));
    expect(parts.first.points.last.x, closeTo(page.localSheetRect.left, .001));
    expect(parts.first.points.last.pressure, closeTo(.5, .001));
    expect(
      parts.last.points.first.y,
      closeTo(page.localSheetRect.top + 80, .001),
    );
    await vm.undo();
    expect((await repo.loadCanvas('edge')).strokes, isEmpty);
    await vm.redo();
    expect((await repo.loadCanvas('edge')).strokes, hasLength(2));
  });

  test(
    'Native batches cannot start outside a sheet or leak into its neighbor',
    () async {
      await open(paper: true);
      final page = vm.layout.pages.first;
      final r = page.sheetWorldRect;
      const origin = ui.Offset(8, 48);
      NativeStylusSample sample(double y) {
        final pos = origin + vm.worldToScreen(r.center.dx, y);
        return NativeStylusSample(
          xLogical: pos.dx,
          yLogical: pos.dy,
          pressure: .5,
          tilt: 0,
          dtMs: 4,
        );
      }

      Future<void> stroke(double y) => vm.commitNativeStylusStroke(
        NativeStylusStrokeEvent(
          tool: 'highlighter',
          colorArgb: 0xffff0000,
          opacity: .34,
          samples: [sample(y), sample(r.maxY + 60)],
        ),
        origin,
      );
      await stroke(r.maxY + 10);
      expect(vm.canvas.strokes, isEmpty);
      await stroke(r.maxY - 20);
      expect(
        vm.canvas.strokes.single.points.last.y,
        closeTo(page.localSheetRect.bottom, .001),
      );
      expect(vm.canvas.strokes.single.pageIndex, 0);
    },
  );

  test(
    'Inserting, moving and resizing an image or formula stays inside the sheet',
    () async {
      await open();
      await vm.updateSheetConfig(sheet);
      final bounds = vm.layout.pages.single.sheetWorldRect;
      void fits(RectPt r) {
        expect(r.x, greaterThanOrEqualTo(bounds.x));
        expect(r.y, greaterThanOrEqualTo(bounds.y));
        expect(r.maxX, lessThanOrEqualTo(bounds.maxX + .001));
        expect(r.maxY, lessThanOrEqualTo(bounds.maxY + .001));
      }

      await vm.createNoteAtScreen(
        const ui.Offset(399, 399),
        format: NoteFormat.typst,
      );
      final id = vm.canvas.notes.single.id;
      fits(vm.noteWorldRect(vm.canvas.notes.single)!);
      vm.updateEditingNoteContent(id, r'$ integral_0^1 x dif x $');
      await vm.updateNoteFormat(id, NoteFormat.typst);
      vm.moveNoteLocally(id, const ui.Offset(-600, 600));
      vm.resizeNoteWidthLocally(id, 900);
      await vm.commitNoteAnchor(id, rerender: true);
      fits(vm.noteWorldRect(vm.canvas.notes.single)!);
      expect(vm.hitTestNotes(401, 395), isNull);

      final file = File('branding/drawable-nodpi/paste_icon.png').absolute.path;
      await vm.addImageFile(file, viewport);
      final image = vm.canvas.images.single;
      fits(vm.imageWorldRect(image)!);
      vm.moveImageLocally(image.id, const ui.Offset(500, -600));
      vm.resizeImageLocally(image.id, const ui.Offset(500, 500));
      await vm.commitImage(image.id);
      final stored = await repo.loadCanvas('edge');
      fits(vm.imageWorldRect(stored.images.single)!);
      fits(vm.noteWorldRect(stored.notes.single)!);
      expect(vm.hitTestImages(401, 5), isNull);
      vm.panBy(const ui.Offset(1000, 1000), viewport);
      await vm.addImageFile(file, viewport);
      expect(vm.canvas.images, hasLength(1));
      await vm.updateSheetConfig(
        sheet.copyWith(sizeMode: CanvasSizeMode.infinite),
      );
      vm.moveImageLocally(image.id, const ui.Offset(-900, 0));
      vm.moveNoteLocally(id, const ui.Offset(900, 0));
      expect(vm.canvas.images.single.xPt, isNegative);
      expect(vm.canvas.notes.single.anchor.xPt, greaterThan(400));
      vm.beginStroke(const ui.Offset(20, 20), pressure: .4);
      await vm.endStroke();
      expect(vm.canvas.strokes.single.points.first.x, isNegative);
    },
  );

  test(
    'Shrinking paper hides old ink, formulas and images without deleting them',
    () async {
      await open();
      await vm.updateSheetConfig(sheet);
      final emptySheet = await pixels();
      final infinite = sheet.copyWith(sizeMode: CanvasSizeMode.infinite);
      await vm.updateSheetConfig(infinite);
      vm.beginStroke(const ui.Offset(415, 95), pressure: .5);
      vm.appendStrokePoint(const ui.Offset(440, 95), pressure: 1);
      await vm.endStroke();
      await vm.createNoteAtScreen(
        const ui.Offset(420, 180),
        format: NoteFormat.typst,
      );
      vm.updateEditingNoteContent(vm.editingNoteId!, r'$ x^2 $');
      await vm.updateNoteFormat(vm.editingNoteId!, NoteFormat.typst);
      vm.closeNoteEditor();
      await vm.addImageFile(
        File('branding/drawable-nodpi/paste_icon.png').absolute.path,
        viewport,
      );
      final img = vm.canvas.images.single;
      vm.moveImageLocally(img.id, ui.Offset(420 - img.xPt, 265 - img.yPt));
      await vm.commitImage(img.id);
      vm.setTool(CanvasTool.pen);
      final original = await pixels();
      await vm.updateSheetConfig(sheet);
      expect(listEquals(await pixels(), emptySheet), isTrue);
      expect(vm.hitTestImages(425, 290), isNull);
      expect(vm.hitTestNotes(425, 182), isNull);
      await vm.updateSheetConfig(infinite);
      expect(listEquals(await pixels(), original), isTrue);
      final saved = await repo.loadCanvas('edge');
      expect(saved.images.single.xPt, 420);
      expect(saved.notes.single.content, r'$ x^2 $');
      expect(saved.strokes.single.points.first.x, 415);
    },
  );

  test(
    'Bounded shape and lasso moves preserve geometry and can change page',
    () async {
      await open(paper: true);
      final first = vm.layout.pages.first.sheetWorldRect;
      final second = vm.layout.pages.last.sheetWorldRect;
      vm.setTool(CanvasTool.shape);
      vm.setShape(InkShape.rectangle);
      vm.beginStroke(
        vm.worldToScreen(first.maxX - 50, first.maxY - 30),
        pressure: .4,
      );
      vm.appendStrokePoint(
        vm.worldToScreen(first.maxX + 70, first.maxY + 10),
        pressure: .4,
      );
      await vm.endStroke();
      final shape = vm.canvas.strokes.single;
      final local = vm.layout.pages.first.localSheetRect;
      expect(shape.points[2].x, closeTo(local.right, .01));
      expect(shape.points[2].y, closeTo(local.bottom, .01));
      vm.selectedStrokeIds.add(shape.id);
      vm.moveSelectedStrokesLocally(const ui.Offset(-9999, 0));
      await vm.commitSelectedStrokes();
      expect(vm.canvas.strokes.single.points.first.x, closeTo(local.left, .01));
      vm.moveSelectedStrokesLocally(ui.Offset(0, second.y - first.y));
      await vm.commitSelectedStrokes();
      final saved = (await repo.loadCanvas('edge')).strokes.single;
      expect(saved.pageIndex, 1);
      expect(saved.points[2].x - saved.points[0].x, closeTo(50, .1));
    },
  );
}
