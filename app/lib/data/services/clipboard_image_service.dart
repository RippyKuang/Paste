import 'dart:io';
import 'dart:typed_data';

import 'windows_clipboard.dart';

/// Reads an image on demand, without changing the clipboard.
class ClipboardImageService {
  Future<({Uint8List bytes, String ext})?> readClipboardImage() async {
    if (Platform.isWindows) {
      final bytes = await readWindowsClipboardPng();
      return bytes == null ? null : (bytes: bytes, ext: 'png');
    }
    if (!Platform.isLinux) return null;

    // 1. Try Wayland wl-paste
    if (Platform.environment['WAYLAND_DISPLAY'] != null) {
      for (final (mime, ext) in const [
        ('image/png', 'png'),
        ('image/jpeg', 'jpg'),
        ('image/webp', 'webp'),
      ]) {
        final bytes = await _tryCommand('wl-paste', ['--no-newline', '-t', mime]);
        if (bytes != null && bytes.isNotEmpty) {
          return (bytes: bytes, ext: ext);
        }
      }
    }

    // 2. Try X11 xclip
    for (final (mime, ext) in const [
      ('image/png', 'png'),
      ('image/jpeg', 'jpg'),
    ]) {
      final bytes = await _tryCommand('xclip', [
        '-selection',
        'clipboard',
        '-t',
        mime,
        '-o',
      ]);
      if (bytes != null && bytes.isNotEmpty) {
        return (bytes: bytes, ext: ext);
      }
    }
    return null;
  }

  Future<Uint8List?> _tryCommand(String exe, List<String> args) async {
    try {
      final res = await Process.run(exe, args, stdoutEncoding: null);
      if (res.exitCode == 0 && res.stdout is List<int>) {
        final data = Uint8List.fromList(res.stdout as List<int>);
        if (data.length > 16) return data;
      }
    } catch (_) {
      // Tool not installed or clipboard does not contain requested MIME type.
    }
    return null;
  }
}
