import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

const _maxBytes = 128 * 1024 * 1024;

/// Delayed clipboard rendering can block while another app supplies its image.
Future<Uint8List?> readWindowsClipboardPng() async {
  final bytes = await Isolate.run(_snapshot);
  if (bytes == null || _isPng(bytes)) return bytes;
  return encodeClipboardPng(bytes);
}

bool _isPng(Uint8List bytes) =>
    bytes.length >= 8 &&
    ByteData.sublistView(bytes).getUint64(0) == 0x89504e470d0a1a0a;

Uint8List? _snapshot() {
  for (var attempt = 0; !win.OpenClipboard(null).value; attempt++) {
    if (attempt == 5) throw const FileSystemException('Clipboard busy');
    sleep(const Duration(milliseconds: 25));
  }
  String? path;
  try {
    // Prefer the original PNG so transparent screenshots keep their alpha.
    for (final name in const ['PNG', 'image/png', 'JFIF', 'image/jpeg']) {
      final id = using(
        (arena) => win.RegisterClipboardFormat(arena.pcwstr(name)).value,
      );
      if (id == 0) continue;
      final bytes = _copyImage(id);
      if (bytes != null) return bytes;
    }
    // Windows also synthesizes CF_DIB for a clipboard containing CF_BITMAP.
    for (final id in const [win.CF_DIBV5, win.CF_DIB]) {
      final bytes = _copyImage(id);
      if (bytes != null) return bytes;
    }
    final drop = win.GetClipboardData(win.CF_HDROP).value;
    if (drop != nullptr) {
      path = _firstImageFile(win.HDROP(drop));
    }
  } finally {
    win.CloseClipboard();
  }
  // Reading a file copied in Explorer must not hold the clipboard open.
  if (path == null) return null;
  final file = File(path);
  if (file.lengthSync() > _maxBytes) {
    throw const FormatException('Image too large');
  }
  return file.readAsBytesSync();
}

String? _firstImageFile(win.HDROP drop) {
  final count = win.DragQueryFile(drop, 0xffffffff, null, 0);
  for (var i = 0; i < count; i++) {
    final length = win.DragQueryFile(drop, i, null, 0);
    if (length == 0 || length > 32767) continue;
    final path = using((arena) {
      final buffer = arena.pwstrBuffer(length + 1);
      final copied = win.DragQueryFile(drop, i, buffer, length + 1);
      return buffer.toDartString(length: copied);
    });
    if (RegExp(
      r'\.(png|jpe?g|webp|bmp|gif)$',
      caseSensitive: false,
    ).hasMatch(path)) {
      return path;
    }
  }
  return null;
}

Uint8List? _copyImage(int format) {
  final handle = win.HGLOBAL(win.GetClipboardData(format).value);
  if (handle == nullptr) return null;
  final size = win.GlobalSize(handle).value;
  if (size < 8 || size > _maxBytes) return null;
  final memory = win.GlobalLock(handle).value;
  if (memory == nullptr) return null;
  try {
    final bytes = memory.cast<Uint8>().asTypedList(size);
    if (format == win.CF_DIB || format == win.CF_DIBV5) {
      return clipboardDibToBmp(bytes);
    }
    if (_isPng(bytes) || (bytes[0] == 0xff && bytes[1] == 0xd8)) {
      return Uint8List.fromList(bytes);
    }
    return null;
  } finally {
    win.GlobalUnlock(handle);
  }
}

/// A packed clipboard DIB is a BMP without its 14-byte file header.
/// Keep the palette, bit masks, row padding and signed height for the decoder.
Uint8List? clipboardDibToBmp(Uint8List dib) {
  if (dib.length < 40 || dib.length > _maxBytes) return null;
  final data = ByteData.sublistView(dib);
  const le = Endian.little;
  final header = data.getUint32(0, le);
  final width = data.getInt32(4, le);
  final height = data.getInt32(8, le).abs();
  final depth = data.getUint16(14, le);
  final compression = data.getUint32(16, le);
  if (!const [40, 52, 56, 108, 124].contains(header) ||
      width <= 0 ||
      height == 0 ||
      width * height > _maxBytes ~/ 4 ||
      data.getUint16(12, le) != 1 ||
      !const [1, 4, 8, 16, 24, 32].contains(depth) ||
      (compression != 0 && compression != 3)) {
    return null;
  }

  final used = data.getUint32(32, le);
  final colors = used == 0 && depth <= 8 ? 1 << depth : used;
  final masks = header == 40 && compression == 3 ? 12 : 0;
  final offset = header + masks + colors * 4;
  final stride = (width * depth + 31) ~/ 32 * 4;
  if (offset + stride * height > dib.length) return null;

  final bmp = Uint8List(14 + dib.length);
  ByteData.sublistView(bmp)
    ..setUint16(0, 0x4d42, le)
    ..setUint32(2, bmp.length, le)
    ..setUint32(10, offset + 14, le);
  bmp.setRange(14, bmp.length, dib);
  return bmp;
}

Future<Uint8List> encodeClipboardPng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw const FormatException('Invalid image');
      return Uint8List.sublistView(png);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
