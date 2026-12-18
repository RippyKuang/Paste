import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Launcher icons only use transparency along and outside the rounded edge',
    () async {
      const sizes = {
        'mdpi': 48,
        'hdpi': 72,
        'xhdpi': 96,
        'xxhdpi': 144,
        'xxxhdpi': 192,
      };
      final icons = {
        'branding/drawable-nodpi/paste_icon.png': 512,
        for (final entry in sizes.entries)
          'android/app/src/main/res/mipmap-${entry.key}/ic_launcher.png':
              entry.value,
      };
      for (final entry in icons.entries) {
        final codec = await ui.instantiateImageCodec(
          await File(entry.key).readAsBytes(),
        );
        final image = (await codec.getNextFrame()).image;
        codec.dispose();
        final n = entry.value;
        expect(image.width, n);
        expect(image.height, n);
        final pixels = (await image.toByteData())!;
        image.dispose();

        final scale = n / 512;
        final tile = ui.RRect.fromRectAndRadius(
          ui.Rect.fromLTWH(24 * scale, 24 * scale, 464 * scale, 464 * scale),
          ui.Radius.circular(112 * scale),
        );
        // Allow one pixel for antialiasing at any resolution.
        final inside = tile.deflate(1);
        final outside = tile.inflate(1);
        for (var y = 0; y < n; y++) {
          for (var x = 0; x < n; x++) {
            final alpha = pixels.getUint8(4 * (y * n + x) + 3);
            final point = ui.Offset(x + .5, y + .5);
            if ((alpha < 255 && inside.contains(point)) ||
                (alpha > 0 && !outside.contains(point))) {
              fail('${entry.key} has unexpected alpha $alpha at ($x, $y)');
            }
          }
        }
      }
    },
  );
}
