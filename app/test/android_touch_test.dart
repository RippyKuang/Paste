import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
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
import 'package:paste_app/ui/features/canvas/widgets/canvas_toolbar.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';

class _ExportPicker extends FilePickerPlatform {
  @override
  bool get supportsSaveFileFromStream => true;
  String? name;
  String? mime;
  final bytes = <int>[];

  @override
  Future<Uri?> saveFileFromStream({
    required String fileName,
    required Stream<Uint8List> data,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    name = fileName;
    mime = mimeType;
    await data.forEach(bytes.addAll);
    return Uri.parse('content://picker/output.pdf');
  }
}

void main() {
  late Directory dir;
  late PasteFfiService ffi;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paste_touch_');
    ffi = PasteFfiService.open(dir.path);
  });
  tearDown(() {
    ffi.dispose();
    dir.deleteSync(recursive: true);
  });

  void resize(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  const item = LiteratureItem(id: 'touch', title: 'Input test', pageCount: 3);
  Future<CanvasViewModel> openCanvas(WidgetTester tester, Size size) async {
    resize(tester, size);
    final vm = CanvasViewModel(
      item: item,
      pdfPath: null,
      repository: CanvasRepository(ffi: ffi),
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
    addTearDown(vm.dispose);
    return vm;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('Android library scrolls with one finger on a paper row', (
    tester,
  ) async {
    final repo = LibraryRepository(ffi: ffi);
    for (var i = 0; i < 50; i++) {
      await repo.upsertItem(
        LiteratureItem(
          id: 'p$i',
          title: 'Paper ${i.toString().padLeft(2, '0')}',
        ),
      );
    }
    final vm = LibraryViewModel(repository: repo);
    await vm.reloadSilently();
    for (final width in [390.0, 820.0, 1180.0]) {
      resize(tester, Size(width, 620));
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: LibraryScreen(
              key: ValueKey(width),
              viewModel: vm,
              onOpenCanvas: (_, {int? initialPage}) =>
                  fail('Drag opened a paper'),
            ),
          ),
        ),
      );
      await tester.pump();
      final row = find.text(vm.items[1].title).first;
      final scroll = Scrollable.of(tester.element(row)).position;
      await tester.dragFrom(tester.getCenter(row), const Offset(0, -190));
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(80), reason: 'Width $width');
    }
    await tester.pumpWidget(const SizedBox());
    vm.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Stylus pressure appears on the live overlay before lifting the pen',
    (tester) async {
      final vm = await openCanvas(tester, const Size(390, 760));
      vm.setPenWidth(14);
      await tester.pump();
      final overlay = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ActiveInkOverlayPainter,
      );
      final layer = tester.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(of: overlay, matching: find.byType(RepaintBoundary))
            .first,
      );
      final top = tester.getTopLeft(overlay);
      const kind = ui.PointerDeviceKind.stylus;
      const start = Offset(70, 200);
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 8,
          kind: kind,
          position: start,
          pressure: .1,
        ),
      );
      for (int x = 80; x <= 300; x += 10) {
        await tester.sendEventToBinding(
          PointerMoveEvent(
            pointer: 8,
            kind: kind,
            position: Offset(x.toDouble(), 200),
            delta: const Offset(10, 0),
            pressure: x < 180 ? .1 : .9,
          ),
        );
      }
      await tester.pump();
      expect(vm.canvas.strokes, isEmpty);
      expect(vm.activeStrokePoints.first.pressure, closeTo(.1, .001));
      expect(vm.activeStrokePoints.last.pressure, closeTo(.9, .001));
      await tester.runAsync(() async {
        final image = await layer.toImage();
        final rgba = await image.toByteData();
        int thickness(int x) {
          final y = (200 - top.dy).round();
          var count = 0;
          for (int i = y - 22; i <= y + 22; i++) {
            if (rgba!.getUint8((i * image.width + x) * 4 + 3) > 120) count++;
          }
          return count;
        }

        expect(thickness(120), greaterThan(0));
        expect(thickness(260), greaterThan(thickness(120)));
        image.dispose();
      });
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 8,
          kind: kind,
          position: Offset(300, 200),
        ),
      );
      await tester.pump();
      expect(vm.canvas.strokes.single.tool, StrokeTool.pen);
      expect(vm.activeStrokePoints, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Android pen, finger eraser and navigation have separate gestures',
    (tester) async {
      final vm = await openCanvas(tester, const Size(390, 760));
      final repo = CanvasRepository(ffi: ffi);
      expect(vm.tool, CanvasTool.pen);
      expect(vm.fingerAction, FingerAction.erase);
      const start = Offset(100, 205);
      const middle = Offset(160, 205);
      const end = Offset(220, 205);
      final pen = await tester.startGesture(
        start,
        kind: ui.PointerDeviceKind.stylus,
      );
      final palm = await tester.startGesture(middle);
      await palm.moveBy(const Offset(20, 40));
      await palm.up();
      await pen.moveTo(middle);
      await pen.moveTo(end);
      await pen.up();
      await tester.pump();
      expect(vm.canvas.strokes, hasLength(1));
      final id = vm.canvas.strokes.single.id;

      // The second finger converts a provisional erase into a pinch.
      final finger = await tester.startGesture(middle);
      expect(vm.canvas.strokes.map((s) => s.id), isNot(contains(id)));
      final second = await tester.startGesture(end + const Offset(40, 0));
      await second.moveBy(const Offset(60, 10));
      await second.up();
      await finger.up();
      await tester.pump();
      expect(vm.canvas.strokes.single.id, id);
      expect((await repo.loadCanvas(item.id)).strokes.single.id, id);

      final page = vm.layout.pages.first.pdfWorldRect;
      final point = vm.canvas.strokes.single.points.first;
      final origin = tester.getTopLeft(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
        ),
      );
      final newStart =
          origin + vm.worldToScreen(page.x + point.x, page.y + point.y);
      vm.setEraserMode(EraserMode.wholeStroke);
      final cancelled = await tester.startGesture(newStart);
      await cancelled.cancel();
      expect(vm.canvas.strokes.single.id, id);
      await tester.tapAt(newStart);
      await tester.pump();
      expect(vm.canvas.strokes, isEmpty);
      expect((await repo.loadCanvas(item.id)).strokes, isEmpty);
      expect(vm.tool, CanvasTool.pen);
      await tester.tap(find.byTooltip('撤销'));
      await tester.pump();
      expect(vm.canvas.strokes.single.id, id);

      Future<void> selectFingerAction(String label) async {
        expect(find.text('单指功能'), findsNothing);
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.text('单指功能'), findsOneWidget);
        expect(find.text('纸张大小'), findsOneWidget);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
      }

      await selectFingerAction('平移');
      final pan = vm.pan;
      await tester.dragFrom(middle, const Offset(0, -55));
      expect(vm.pan.dy, lessThan(pan.dy));
      expect(vm.canvas.strokes.single.id, id);

      await selectFingerAction('跟随工具');
      await tester.dragFrom(start, const Offset(60, 15));
      await tester.pump();
      expect(vm.canvas.strokes, hasLength(2));

      await tester.tap(find.byTooltip('选择工具与粗细'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('荧光笔'));
      await tester.pumpAndSettle();
      expect(vm.tool, CanvasTool.highlighter);
      await tester.tapAt(const Offset(5, 600));
      await tester.pumpAndSettle();
      expect(
        vm.canvas.strokes,
        hasLength(2),
        reason: 'Dismissing a menu must leave the page intact',
      );
      await tester.tap(find.byTooltip('墨迹颜色'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('#047857'));
      await tester.pumpAndSettle();
      expect(vm.penColorArgb, 0xFF047857);
      await tester.tap(find.byTooltip('自定义颜色'));
      await tester.pumpAndSettle();
      expect(find.text('R'), findsOneWidget);
      expect(find.text('#047857'), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('色相'));
      expect(vm.penColorArgb, isNot(0xFF047857));
      await tester.tapAt(const Offset(5, 600));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(820, 620);
      await tester.pumpAndSettle();
      expect(find.text('单指跟随工具'), findsNothing);
      expect(vm.fingerAction, FingerAction.useTool);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      vm.setFingerAction(FingerAction.erase);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'The last arrow adds empty sheets, and page actions insert and delete in place',
    (tester) async {
      final vm = await openCanvas(tester, const Size(390, 760));
      expect(find.byTooltip('新建空白页'), findsNothing);
      await tap(tester, find.byTooltip('下一页'));
      await tap(tester, find.byTooltip('下一页'));
      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.byTooltip('下一页'), findsNothing);
      await tap(tester, find.byTooltip('新建空白页'));
      expect(find.text('4 / 4'), findsOneWidget);
      expect(vm.currentPageHasPdf, isFalse);
      final blank = vm.layout.pages.last;
      expect(blank.pdfIndex, isNull);
      expect(blank.sheetWorldRect.w, vm.layout.pages[2].sheetWorldRect.w);
      final pen = await tester.startGesture(
        const Offset(130, 163),
        kind: ui.PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(45, 25));
      await pen.up();
      await tester.pumpAndSettle();
      expect(vm.canvas.strokes.single.pageIndex, 3);
      await tap(tester, find.byTooltip('新建空白页'));
      expect(find.text('5 / 5'), findsOneWidget);
      await tap(tester, find.byTooltip('上一页'));
      await tap(tester, find.text('4 / 5'));
      await tap(tester, find.text('在前面插入空白页'));
      expect(find.text('4 / 6'), findsOneWidget);
      expect(vm.layout.pages[4].id, blank.id);
      expect(vm.canvas.strokes.single.pageIndex, 4);
      await vm.undo();
      await vm.redo();
      expect(vm.canvas.strokes.single.pageIndex, 4);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('页面操作'));
      await tap(tester, find.text('删除当前页'));
      expect(find.text('删除第 4 页？'), findsOneWidget);
      await tap(tester, find.text('取消'));
      expect(find.text('4 / 6'), findsOneWidget);
      await tap(tester, find.byTooltip('页面操作'));
      await tap(tester, find.text('删除当前页'));
      await tap(tester, find.text('删除'));
      expect(find.text('4 / 5'), findsOneWidget);
      expect(vm.layout.pages[3].id, blank.id);
      final saved = await CanvasRepository(ffi: ffi).loadCanvas(item.id);
      expect(saved.pages, hasLength(5));
      expect(saved.pages.last.isBlank, isTrue);
      expect(saved.strokes.single.pageIndex, 3);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Wide page menu targets the correct sheet even when multiple pages fit',
    (tester) async {
      final vm = await openCanvas(tester, const Size(1024, 768));
      final view = tester.getSize(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
        ),
      );
      vm.zoomAt(Offset.zero, .05, view);
      vm.jumpToPage(0, view);
      await tester.pumpAndSettle();
      await tap(tester, find.text('1 / 3'));
      await tap(tester, find.text('在后面插入空白页'));
      expect(find.text('2 / 4'), findsOneWidget);
      expect(vm.layout.pages.map((p) => p.pdfIndex), [0, null, 1, 2]);
      await tap(tester, find.byTooltip('下一页'));
      expect(find.text('3 / 4'), findsOneWidget);
      await tap(tester, find.byTooltip('页面操作'));
      await tap(tester, find.text('删除当前页'));
      expect(find.textContaining('原 PDF 文件不会被修改'), findsOneWidget);
      await tap(tester, find.text('删除'));
      expect(vm.layout.pages.map((p) => p.pdfIndex), [0, null, 2]);
      expect(find.text('3 / 3'), findsOneWidget);
      await tap(tester, find.byTooltip('上一页'));
      await tap(tester, find.byTooltip('适配画布'));
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Fixed toolbar stays outside the canvas on phones and in landscape',
    (tester) async {
      final vm = await openCanvas(tester, const Size(320, 620));
      final toolbar = find.byType(CanvasToolbar);
      final viewport = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
      );
      final pan = vm.pan;
      final barRect = tester.getRect(toolbar);
      expect(barRect.top, 0);
      expect(barRect.width, 320);
      expect(barRect.bottom, tester.getTopLeft(viewport).dy);
      expect(
        tester.getBottomRight(viewport).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byTooltip('上一页')).dy),
      );
      final material = tester.widget<Material>(
        find.descendant(of: toolbar, matching: find.byType(Material)).first,
      );
      expect(material.color, PasteColors.toolbarBg);
      final pen = await tester.startGesture(
        tester.getCenter(toolbar),
        kind: ui.PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(0, 200));
      await pen.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(toolbar), barRect);
      await tap(tester, find.byTooltip('选择工具与粗细'));
      expect(tester.getCenter(find.text('压感')).dy, greaterThan(barRect.bottom));
      await tap(tester, find.text('压感'));
      expect(vm.strokeTool, StrokeTool.marker);
      await tap(tester, find.byTooltip('墨迹颜色'));
      expect(find.byTooltip('预设色板'), findsOneWidget);
      expect(find.text('压感'), findsNothing);
      await tester.tapAt(const Offset(4, 60));
      await tester.pumpAndSettle();
      expect(vm.pan, pan);
      expect(vm.canvas.strokes, isEmpty);

      tester.view.physicalSize = const Size(680, 320);
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(find.byTooltip('下一页')).dy,
        closeTo(tester.getCenter(toolbar).dy, 1),
      );
      await tap(tester, find.byTooltip('更多操作'));
      await tap(tester, find.text('设置'));
      expect(find.text('画布尺寸'), findsNothing);
      await tap(tester, find.text('整笔擦除'));
      expect(vm.eraserMode, EraserMode.wholeStroke);
      await tester.ensureVisible(find.text('自定义宽高'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('自定义宽高'));
      expect(vm.canvas.sheetConfig.sizeMode, CanvasSizeMode.customSize);
      await tester.ensureVisible(find.text('横线'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('横线'));
      await tap(tester, find.text('适配并关闭'));
      final saved = await CanvasRepository(ffi: ffi).loadCanvas(item.id);
      expect(saved.sheetConfig.bgPattern, PaperBackground.ruled);

      // Opening a menu during rotation must not leave the page ignoring ink.
      await tap(tester, find.byTooltip('选择工具与粗细'));
      tester.view.physicalSize = const Size(1024, 720);
      await tester.pumpAndSettle();
      if (find.text('压感').evaluate().isNotEmpty) {
        await tester.tapAt(const Offset(6, 400));
        await tester.pumpAndSettle();
      }
      final ink = await tester.startGesture(
        const Offset(160, 160),
        kind: ui.PointerDeviceKind.stylus,
      );
      await ink.moveBy(const Offset(40, 10));
      await ink.up();
      await tester.pumpAndSettle();
      expect(vm.canvas.strokes.single.tool, StrokeTool.marker);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Phone overflow streams a PDF to the system picker and returns to drawing',
    (tester) async {
      final original = FilePickerPlatform.instance;
      final picker = _ExportPicker();
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = original);
      final vm = await openCanvas(tester, const Size(390, 760));
      await tap(tester, find.byTooltip('更多操作'));
      final exportButton = tester.widget<MenuItemButton>(
        find.widgetWithText(MenuItemButton, '导出 PDF'),
      );
      expect(exportButton.onPressed, isNotNull);
      await tester.tap(find.text('导出 PDF'));
      await tester.pump();
      for (var i = 0; i < 200 && !vm.canExport; i++) {
        // Advance both the widget clock and native file I/O.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(vm.canExport, isTrue);
      await tester.pumpAndSettle();
      expect(picker.name, 'Input test-批注.pdf');
      expect(picker.mime, 'application/pdf');
      expect(String.fromCharCodes(picker.bytes.take(5)), '%PDF-');
      expect(find.text('正在导出 PDF…'), findsNothing);
      await tap(tester, find.byTooltip('选择工具与粗细'));
      expect(find.byTooltip('画笔'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Desktop tooltips show the keys that select each drawing tool', (
    tester,
  ) async {
    final vm = await openCanvas(tester, const Size(1024, 768));
    await tap(tester, find.byTooltip('选择工具与粗细'));
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    for (final hint in [
      '画笔 (P)',
      '套索 (L)',
      '橡皮擦 (E)',
      '形状 (G)',
      '文字 (T)',
      '移动与选择 (V)',
    ]) {
      final tab = find.byTooltip(hint);
      await mouse.moveTo(tester.getCenter(tab));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text(hint), findsOneWidget);
    }
    await mouse.removePointer();
    await tap(tester, find.byTooltip('选择工具与粗细'));
    for (final tool in CanvasTool.values) {
      await tester.sendKeyEvent(tool.shortcut);
      await tester.pumpAndSettle();
      expect(vm.tool, tool);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    expect(vm.tool, CanvasTool.placeNote);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'Desktop toolbar shares the tools and keeps zoom and paste controls',
    (tester) async {
      final vm = await openCanvas(tester, const Size(1200, 860));
      expect(find.byTooltip('粘贴截图'), findsOneWidget);
      final zoom = vm.zoom;
      await tap(tester, find.byTooltip('放大'));
      expect(vm.zoom, greaterThan(zoom));
      await tap(tester, find.byTooltip('选择工具与粗细'));
      await tap(tester, find.byTooltip('画笔 (P)'));
      expect(find.byTooltip('荧光笔 (H)'), findsOneWidget);
      await tap(tester, find.text('压感'));
      expect(vm.pressureEnabled, isFalse);
      await tap(tester, find.byTooltip('形状 (G)'));
      await tap(tester, find.text('椭圆'));
      expect(vm.tool, CanvasTool.shape);
      expect(vm.shape, InkShape.ellipse);
      await tap(tester, find.byTooltip('墨迹颜色'));
      await tap(tester, find.byTooltip('#047857'));
      await tap(tester, find.byTooltip('墨迹颜色'));
      expect(vm.recentInkColors, [0xFF047857]);
      await tap(tester, find.byTooltip('更多操作'));
      expect(find.text('导出 PDF'), findsOneWidget);
      await tap(tester, find.text('设置'));
      expect(find.text('单指功能'), findsOneWidget);
      expect(find.text('纸张大小'), findsOneWidget);
      await tap(tester, find.text('确定'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Shape previews keep their drag origin and can be box-selected after drawing',
    (tester) async {
      final vm = await openCanvas(tester, const Size(820, 620));
      Future<void> choose(String tool, String option) async {
        await tap(tester, find.byTooltip('选择工具与粗细'));
        await tap(tester, find.byTooltip(tool));
        await tap(tester, find.text(option));
        await tester.tapAt(const Offset(5, 400));
        await tester.pumpAndSettle();
      }

      Future<void> draw(Offset start, Offset end) async {
        final pen = await tester.startGesture(
          start,
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveTo((start + end) / 2);
        await pen.moveTo(end);
        await pen.up();
        await tester.pumpAndSettle();
      }

      const start = Offset(165, 220);
      const end = Offset(285, 310);
      await choose('形状', '椭圆');
      await draw(start, start);
      expect(vm.canvas.strokes, isEmpty);
      await draw(start, end);
      final ellipse = vm.canvas.strokes.single;
      final x = ellipse.points.map((p) => p.x);
      final y = ellipse.points.map((p) => p.y);
      double extent(Iterable<double> values) {
        final sorted = values.toList()..sort();
        return (sorted.last - sorted.first) * vm.zoom;
      }

      expect(extent(x), closeTo(120, 0.2));
      expect(extent(y), closeTo(90, 0.2));
      await choose('形状', '矩形');
      await draw(start, end);
      final saved = await CanvasRepository(ffi: ffi).loadCanvas(item.id);
      expect(saved.strokes, hasLength(2));
      expect(saved.strokes.map((s) => s.tool), everyElement(StrokeTool.marker));
      final rectangle = saved.strokes.singleWhere((s) => s.id != ellipse.id);
      expect(rectangle.points, hasLength(5));
      expect(rectangle.points.first.x, rectangle.points.last.x);
      expect(rectangle.points.first.y, rectangle.points.last.y);
      await choose('套索', '矩形框选');
      await draw(start - const Offset(25, 25), end + const Offset(25, 25));
      expect(vm.selectedStrokeIds, containsAll([ellipse.id, rectangle.id]));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
