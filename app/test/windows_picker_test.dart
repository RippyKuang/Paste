import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/library/view_models/library_view_model.dart';
import 'package:paste_app/ui/features/library/views/library_screen.dart';

class _Picker extends FilePickerPlatform {
  int calls = 0;
  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    expect(type, FileType.custom);
    expect(allowedExtensions, ['pdf']);
    calls++;
    return [];
  }
}

void main() {
  testWidgets(
    'Windows library opens PDF picker with a PDF filter, cancellation is harmless',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('paste_picker_');
      final ffi = PasteFfiService.open(root.path);
      final vm = LibraryViewModel(repository: LibraryRepository(ffi: ffi));
      final old = FilePickerPlatform.instance;
      final mock = _Picker();
      FilePickerPlatform.instance = mock;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      try {
        await vm.reloadSilently();
        await tester.pumpWidget(
          MaterialApp(
            theme: PasteTheme.light(),
            home: Scaffold(
              body: LibraryScreen(
                viewModel: vm,
                onOpenCanvas: (item, {int? initialPage}) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final button = find.text('导入本地 PDF');
        expect(button, findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(mock.calls, 1);
        expect(button, findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        FilePickerPlatform.instance = old;
        vm.dispose();
        ffi.dispose();
        root.deleteSync(recursive: true);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
