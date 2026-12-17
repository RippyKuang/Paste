import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Partial vs whole-stroke eraser, ink lasso drag/delete & transparent notes',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'paste_canvas_tools_test_',
      );
      final ffi = PasteFfiService.open(tempDir.path);
      try {
        final libRepo = LibraryRepository(ffi: ffi);
        final canvasRepo = CanvasRepository(ffi: ffi);

        // Create a 2-page blank item (no PDF file path -> uses clean 2-page layout without PDFium)
        final item = await libRepo.upsertItem(
          (await libRepo.seedDemoWorkspace()).copyWith(
            id: 'canvas_tools_item',
            title: 'Canvas Tools Verification',
            pdfSha256: null,
            pageCount: 2,
          ),
        );

        final vm = CanvasViewModel(
          item: item,
          pdfPath: null,
          repository: canvasRepo,
          clipboardService: ClipboardImageService(),
        );
        const viewport = ui.Size(1280, 800);
        await vm.initialize(viewport, 2.0);

        // 1. Verify transparent note geometry defaults
        expect(CanvasViewModel.noteHeaderHeightPt, 0.0);
        expect(const NoteStyle().bgColorArgb, 0x00000000);

        // Helper to convert page-0 local pt -> screen offset
        ui.Offset page0LocalToScreen(double lx, double ly) {
          final w = vm.layout.pageLocalToWorld(0, lx, ly)!;
          return vm.worldToScreen(w.dx, w.dy);
        }

        // 2. Draw a 2-point horizontal stroke from (20, 100) to (220, 100) using unified pen
        vm.setTool(CanvasTool.pen);
        vm.setPenWidth(2.0);
        vm.beginStroke(page0LocalToScreen(20, 100), pressure: 0.4);
        vm.appendStrokePoint(page0LocalToScreen(220, 100), pressure: 0.9);
        await vm.endStroke();
        expect(vm.canvas.strokes.length, 1);

        // 3. Partial Eraser sweeps across the middle (120, 100) -> splits 2-point line into 2 pieces!
        vm.setTool(CanvasTool.eraser);
        vm.setEraserMode(EraserMode.partial);
        vm.setEraserRadiusPt(10.0);
        vm.beginEraseGesture(page0LocalToScreen(120, 95));
        vm.continueEraseGesture(page0LocalToScreen(120, 105));
        await vm.finishEraseGesture();

        expect(vm.canvas.strokes.length, 2);
        final sortedByX = List<StrokeModel>.from(vm.canvas.strokes)
          ..sort((a, b) => a.points.first.x.compareTo(b.points.first.x));
        expect(sortedByX[0].points.last.x, lessThan(112.0));
        expect(sortedByX[1].points.first.x, greaterThan(128.0));

        // Verify CRDT persistence of split strokes
        final afterPartial = await canvasRepo.loadCanvas(item.id);
        expect(afterPartial.strokes.length, 2);

        // 4. Whole-Stroke Eraser deletes the left split piece completely
        vm.setEraserMode(EraserMode.wholeStroke);
        vm.beginEraseGesture(page0LocalToScreen(50, 100));
        await vm.finishEraseGesture();
        expect(vm.canvas.strokes.length, 1);
        expect(vm.canvas.strokes.first.points.first.x, greaterThan(120.0));

        // Add a second stroke far away at y = 300 so lasso can select only the first one
        vm.setTool(CanvasTool.pen);
        vm.beginStroke(page0LocalToScreen(40, 300), pressure: 0.6);
        vm.appendStrokePoint(page0LocalToScreen(140, 300), pressure: 0.6);
        await vm.endStroke();
        expect(vm.canvas.strokes.length, 2);

        // 5. Ink Lasso: circle around the top stroke (x: 120..230, y: 80..120)
        vm.setTool(CanvasTool.lasso);
        vm.beginLasso(page0LocalToScreen(115, 80));
        vm.appendLassoPoint(page0LocalToScreen(235, 80));
        vm.appendLassoPoint(page0LocalToScreen(235, 120));
        vm.appendLassoPoint(page0LocalToScreen(115, 120));
        vm.endLasso();

        expect(vm.selectedStrokeIds.length, 1);
        final selectedId = vm.selectedStrokeIds.first;
        final origY = vm.canvas.strokes
            .firstWhere((s) => s.id == selectedId)
            .points
            .first
            .y;

        // Drag selected stroke by (+30, +40) in world coordinates and commit
        vm.moveSelectedStrokesLocally(const ui.Offset(30.0, 40.0));
        await vm.commitSelectedStrokes();

        final reloadedMoved = await canvasRepo.loadCanvas(item.id);
        final movedStroke = reloadedMoved.strokes.firstWhere(
          (s) => s.id == selectedId,
        );
        expect(movedStroke.points.first.y, closeTo(origY + 40.0, 0.2));

        // Delete lasso-selected stroke -> leaves only the y = 300 stroke
        await vm.deleteSelectedStrokes();
        expect(vm.canvas.strokes.length, 1);
        expect(vm.canvas.strokes.first.points.first.y, closeTo(300.0, 0.5));

        vm.dispose();
      } finally {
        ffi.dispose();
        await tempDir.delete(recursive: true);
      }
    },
  );
}
