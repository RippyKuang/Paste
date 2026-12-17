import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/android_platform_service.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/ui/core/responsive.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Window size breakpoints classify phone, tablet and desktop cleanly', () {
    expect(PasteBreakpoints.ofWidth(390), PasteWindowClass.compact);
    expect(PasteBreakpoints.ofWidth(639), PasteWindowClass.compact);
    expect(PasteBreakpoints.ofWidth(640), PasteWindowClass.medium);
    expect(PasteBreakpoints.ofWidth(900), PasteWindowClass.medium);
    expect(PasteBreakpoints.ofWidth(1040), PasteWindowClass.expanded);
    expect(PasteBreakpoints.ofWidth(1440), PasteWindowClass.expanded);
  });

  test(
    'Android native stylus stroke ingestion, undo/redo, pinch-zoom & phone focus mode',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'paste_stage2_canvas_test_',
      );
      final ffi = PasteFfiService.open(tempDir.path);
      try {
        final libRepo = LibraryRepository(ffi: ffi);
        final canvasRepo = CanvasRepository(ffi: ffi);
        final demo = await libRepo.seedDemoWorkspace();

        final vm = CanvasViewModel(
          item: demo,
          pdfPath: null,
          repository: canvasRepo,
          clipboardService: ClipboardImageService(),
        );

        // 1. Initialize on a compact phone viewport (390x844) -> auto Focus Mode
        const phoneViewport = Size(390, 844);
        await vm.initialize(phoneViewport, 2.5);
        expect(vm.focusMode, isTrue);
        expect(vm.notesForPage(0).length, greaterThanOrEqualTo(1));

        // Toggle out of focus mode into full spatial canvas
        vm.setFocusMode(false, phoneViewport);
        expect(vm.focusMode, isFalse);

        // 2. Simultaneous two-finger pinch-zoom + pan
        final zoomBefore = vm.zoom;
        final panBefore = vm.pan;
        vm.zoomAndPanAt(
          const Offset(195, 400),
          1.35,
          const Offset(24, -18),
          phoneViewport,
        );
        expect(vm.zoom, greaterThan(zoomBefore));
        expect(vm.pan, isNot(equals(panBefore)));

        // 3. Cancel active stroke (simulates 2nd finger landing during finger draw)
        vm.setTool(CanvasTool.pen);
        vm.beginStroke(const Offset(100, 200), pressure: 0.6);
        expect(vm.activeStrokePoints.length, 1);
        vm.cancelActiveStroke();
        expect(vm.activeStrokePoints, isEmpty);

        // 4. Commit a native Jetpack Ink stylus stroke & verify Undo / Redo + CRDT persistence
        final initialStrokeCount = vm.canvas.strokes.length;
        const nativeEvent = NativeStylusStrokeEvent(
          tool: 'pen',
          colorArgb: 0xFF2563EB,
          opacity: 1.0,
          samples: [
            NativeStylusSample(
              xLogical: 120,
              yLogical: 240,
              pressure: 0.35,
              tilt: 0.2,
              dtMs: 0,
            ),
            NativeStylusSample(
              xLogical: 165,
              yLogical: 260,
              pressure: 0.78,
              tilt: 0.25,
              dtMs: 8,
            ),
            NativeStylusSample(
              xLogical: 210,
              yLogical: 275,
              pressure: 0.62,
              tilt: 0.22,
              dtMs: 8,
            ),
          ],
        );
        await vm.commitNativeStylusStroke(nativeEvent, const Offset(0, 48));
        expect(vm.canvas.strokes.length, initialStrokeCount + 1);
        expect(vm.canUndo, isTrue);

        // Undo removes it from both memory and Rust vault
        await vm.undo();
        expect(vm.canvas.strokes.length, initialStrokeCount);
        expect(vm.canRedo, isTrue);
        final afterUndo = await canvasRepo.loadCanvas(demo.id);
        expect(afterUndo.strokes.length, initialStrokeCount);

        // Redo restores it cleanly
        await vm.redo();
        expect(vm.canvas.strokes.length, initialStrokeCount + 1);
        final afterRedo = await canvasRepo.loadCanvas(demo.id);
        expect(afterRedo.strokes.length, initialStrokeCount + 1);

        vm.dispose();
      } finally {
        ffi.dispose();
        await tempDir.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'Adaptive LibraryScreen renders cleanly at phone (390px) and tablet (820px) widths without overflow',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync(
        'paste_stage2_widget_test_',
      );
      final ffi = PasteFfiService.open(tempDir.path);
      try {
        final libRepo = LibraryRepository(ffi: ffi);
        await libRepo.seedDemoWorkspace();
        final libVm = LibraryViewModel(repository: libRepo);
        await libVm.reloadSilently();

        // Compact phone viewport (390 x 844)
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: PasteTheme.light(),
            home: LibraryScreen(
              viewModel: libVm,
              onOpenCanvas: (_, {int? initialPage}) {},
            ),
          ),
        );
        await tester.pump();
        expect(find.text('我的文库'), findsOneWidget);
        expect(
          find.textContaining('Score-Based Generative Modeling'),
          findsOneWidget,
        );

        // Medium tablet portrait viewport (820 x 1180)
        tester.view.physicalSize = const Size(820, 1180);
        await tester.pump();
        expect(find.text('我的文库'), findsOneWidget);

        libVm.dispose();
      } finally {
        ffi.dispose();
        tempDir.deleteSync(recursive: true);
      }
    },
  );
}
