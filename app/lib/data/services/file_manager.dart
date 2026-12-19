import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:win32/win32.dart' as win;

import 'android_platform_service.dart';

/// Reveal a local file without passing its path through a command shell.
Future<bool> revealFileInFolder(String path, String title) async {
  final file = File(path).absolute;
  if (!await file.exists()) return false;
  if (Platform.isAndroid) {
    return AndroidPlatformService.instance.showPdfFolder(file.path, title);
  }
  try {
    if (Platform.isWindows) {
      if (await Isolate.run(() => _selectInExplorer(file.path))) return true;
    } else if (Platform.isLinux) {
      // ShowItems takes a GVariant array of file URIs, not raw paths.
      final result = await Process.run('gdbus', [
        'call',
        '--session',
        '--timeout',
        '4',
        '--dest',
        'org.freedesktop.FileManager1',
        '--object-path',
        '/org/freedesktop/FileManager1',
        '--method',
        'org.freedesktop.FileManager1.ShowItems',
        jsonEncode([file.uri.toString()]),
        '',
      ]);
      if (result.exitCode == 0) return true;
    } else if (Platform.isMacOS) {
      final result = await Process.run('open', ['-R', file.path]);
      if (result.exitCode == 0) return true;
    } else {
      return false;
    }
  } on ProcessException {
    // Some desktop environments can open directories but not select a file.
  }
  return launchUrl(file.parent.uri, mode: LaunchMode.externalApplication);
}

// Keep COM initialization, shell calls and cleanup on the same thread. Passing
// a full item ID list avoids parsing Explorer arguments or quoting user paths.
bool _selectInExplorer(String path) {
  final shell = DynamicLibrary.open('shell32.dll');
  final parse = shell
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf16>),
        Pointer<Void> Function(Pointer<Utf16>)
      >('ILCreateFromPathW');
  final select = shell
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Void>>, Uint32),
        int Function(Pointer<Void>, int, Pointer<Pointer<Void>>, int)
      >('SHOpenFolderAndSelectItems');
  final hr = win.CoInitializeEx(win.COINIT_APARTMENTTHREADED);
  if (hr < 0 && hr != win.RPC_E_CHANGED_MODE) return false;
  try {
    return using((arena) {
      final id = parse(path.toNativeUtf16(allocator: arena));
      if (id == nullptr) return false;
      arena.onReleaseAll(() => win.CoTaskMemFree(id));
      // With count zero the first argument identifies the file itself.
      return select(id, 0, nullptr, 0) >= 0;
    });
  } finally {
    if (hr >= 0) win.CoUninitialize();
  }
}
