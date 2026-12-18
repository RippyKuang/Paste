import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/widgets/reader_thumbnails.dart';
import 'package:pdfrx/pdfrx.dart';

class _Token implements PdfPageRenderCancellationToken {
  @override
  bool isCanceled = false;
  @override
  void cancel() => isCanceled = true;
}

class _Page extends Fake implements PdfPage {
  _Page(this.size);
  final Size size;
  int renderedHeight = 0;
  @override
  double get width => size.width;
  @override
  double get height => size.height;
  @override
  PdfPageRenderCancellationToken createCancellationToken() => _Token();

  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode =
        PdfAnnotationRenderingMode.annotationAndForms,
    int flags = 0,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async {
    renderedHeight = height!;
    return null;
  }
}

class _Canvas extends Fake implements CanvasViewModel {
  _Canvas([Size size = const Size(612, 792)])
    : sourcePages = List.generate(100, (_) => _Page(size));

  @override
  final List<_Page> sourcePages;
  @override
  CanvasStateModel get canvas => const CanvasStateModel(itemId: 'paper');
  @override
  bool get canExport => true;
  @override
  late final layout = DocumentLayout.compute([
    for (final (i, p) in sourcePages.indexed)
      PdfPageMetrics(pageIndex: i, widthPt: p.width, heightPt: p.height),
  ], canvas.sheetConfig);
}

Finder _key(String name) => find.byKey(ValueKey(name));
Finder _preview(int page) => find.descendant(
  of: _key('thumbnail-source:$page'),
  matching: find.byType(AspectRatio),
);

Future<void> _show(
  WidgetTester tester,
  _Canvas vm,
  double width, {
  double height = 580,
  int current = 0,
  double dpr = 1,
  ValueChanged<String?>? onPaste,
  ValueChanged<String>? onToggle,
  ValueChanged<int>? onNavigate,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Material(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: MediaQuery(
              data: MediaQueryData(devicePixelRatio: dpr),
              child: ReaderThumbnails(
                vm: vm,
                active: true,
                current: current,
                selected: const {},
                onToggle: onToggle ?? (_) {},
                onNavigate: onNavigate ?? (_) {},
                onMove: (_, _) {},
                onPaste: onPaste,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Four complete previews fit the sidebar at different sizes and densities',
    (tester) async {
      final vm = _Canvas();
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      void checkFour() {
        final list = tester.getRect(find.byType(ReaderThumbnails));
        for (var i = 0; i < 4; i++) {
          final preview = tester.getRect(_preview(i));
          expect(list.contains(preview.topLeft), isTrue);
          expect(list.contains(preview.bottomRight), isTrue);
          expect(
            preview.center.dy,
            closeTo(list.top + list.height * (i + .5) / 4, .01),
          );
        }
        expect(_preview(4).hitTestable(), findsNothing);
      }

      String? selected;
      int? target;
      await _show(
        tester,
        vm,
        203,
        onToggle: (id) => selected = id,
        onNavigate: (page) => target = page,
      );
      final narrow = tester.getSize(_preview(0));
      checkFour();
      await tester.tap(_key('select-page-source:0'));
      expect(selected, 'source:0');
      await tester.tap(_preview(1));
      expect(target, 1);

      await _show(tester, vm, 497);
      checkFour();
      expect(tester.getSize(_preview(0)), narrow);
      await _show(tester, vm, 497, height: 1280);
      checkFour();
      final wide = tester.getSize(_preview(0));
      expect(wide.width, greaterThan(narrow.width));
      expect(wide.aspectRatio, closeTo(narrow.aspectRatio, .001));
      expect(find.text('1').hitTestable(), findsOneWidget);
      final pixels = vm.sourcePages.first.renderedHeight;
      expect(pixels, greaterThanOrEqualTo(wide.height));
      await _show(tester, vm, 497, height: 1280, dpr: 2);
      expect(tester.getSize(_preview(0)), wide);
      expect(
        vm.sourcePages.first.renderedHeight,
        greaterThanOrEqualTo(2 * wide.height),
      );
      expect(vm.sourcePages.last.renderedHeight, 0);
    },
  );

  testWidgets('Changing window height keeps the same four pages in view', (
    tester,
  ) async {
    final vm = _Canvas();
    for (final height in [580.0, 420.0, 550.0]) {
      await _show(tester, vm, 400, current: 4, height: height);
      // Page 5 was brought into view at the bottom of the list.
      for (var page = 1; page <= 4; page++) {
        expect(
          tester.getCenter(_preview(page)).dy,
          closeTo((page - .5) * height / 4, .01),
        );
      }
    }
  });

  testWidgets(
    'Resize and paste keep the current page and its controls reachable',
    (tester) async {
      final vm = _Canvas(const Size(595, 842));
      for (final width in [230.0, 497.0, 275.0]) {
        await _show(tester, vm, width, current: 80);
        final preview = tester.getRect(_preview(80));
        expect(preview.top, greaterThanOrEqualTo(0));
        expect(preview.bottom, lessThanOrEqualTo(580));
        expect(_key('select-page-source:80').hitTestable(), findsOneWidget);
        expect(find.text('81').hitTestable(), findsOneWidget);
      }
      final pasted = <String?>[];
      await _show(tester, vm, 497, current: 99, onPaste: pasted.add);
      expect(_preview(99).hitTestable(), findsOneWidget);
      await tester.tap(_key('paste-before-source:99'));
      await tester.drag(_preview(99), const Offset(0, -150));
      await tester.pumpAndSettle();
      await tester.tap(_key('paste-before-end'));
      expect(pasted, ['source:99', null]);
    },
  );
}
