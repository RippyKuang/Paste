import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/services/windows_clipboard.dart';
import 'package:paste_app/ui/core/theme.dart';

Uint8List dib(int depth, int height, List<int> pixels, {bool v5 = false}) {
  final header = v5 ? 124 : 40;
  final bytes = Uint8List(header + pixels.length);
  final data = ByteData.sublistView(bytes);
  const le = Endian.little;
  data
    ..setUint32(0, header, le)
    ..setInt32(4, 1, le)
    ..setInt32(8, height, le)
    ..setUint16(12, 1, le)
    ..setUint16(14, depth, le)
    ..setUint32(20, pixels.length, le);
  if (v5) {
    data
      ..setUint32(16, 3, le)
      ..setUint32(40, 0xff0000, le)
      ..setUint32(44, 0xff00, le)
      ..setUint32(48, 0xff, le)
      ..setUint32(52, 0xff000000, le);
  }
  bytes.setAll(header, pixels);
  return bytes;
}

Future<Uint8List> pixelsOf(Uint8List dib) async {
  final png = await encodeClipboardPng(clipboardDibToBmp(dib)!);
  expect(png.take(4), [137, 80, 78, 71]);
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final raw = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  image.dispose();
  codec.dispose();
  return Uint8List.sublistView(raw!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Bottom-up 24-bit screenshots preserve color order and row padding',
    () async {
      final bitmap = dib(24, 2, [255, 0, 0, 0, 0, 0, 255, 0]);
      expect(await pixelsOf(bitmap), [255, 0, 0, 255, 0, 0, 255, 255]);
    },
  );

  test('The unused fourth byte in a 32-bit RGB screenshot is opaque', () async {
    expect(await pixelsOf(dib(32, 1, [0, 255, 0, 0])), [0, 255, 0, 255]);
  });

  test('A top-down DIBV5 keeps the alpha mask', () async {
    final bitmap = dib(32, -2, [0, 0, 255, 128, 255, 0, 0, 255], v5: true);
    expect(await pixelsOf(bitmap), [255, 0, 0, 128, 0, 0, 255, 255]);
  });

  test('Truncated or oversized DIBs are ignored', () {
    expect(clipboardDibToBmp(Uint8List(8)), isNull);
    expect(clipboardDibToBmp(dib(24, 1, [0, 0, 0])), isNull);
    expect(clipboardDibToBmp(dib(32, 0x7fffffff, [])), isNull);
    expect(clipboardDibToBmp(dib(8, 1, [0, 0, 0, 0])), isNull);
  });

  testWidgets('Windows uses the same Chinese UI font for labels and overlays', (
    tester,
  ) async {
    final theme = PasteTheme.light();
    for (final style in [
      theme.textTheme.bodyMedium!,
      theme.textTheme.labelLarge!,
      theme.popupMenuTheme.textStyle!,
      theme.tooltipTheme.textStyle!,
    ]) {
      expect(style.fontFamily, 'Segoe UI');
      expect(style.fontFamilyFallback!.first, 'Microsoft YaHei UI');
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
