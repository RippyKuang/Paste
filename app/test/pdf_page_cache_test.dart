import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/ui/features/canvas/view_models/pdf_page_cache.dart';
import 'package:pdfrx/pdfrx.dart';

import 'text_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PdfDocument doc;
  late Directory dir;
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
    dir = Directory.systemTemp.createTempSync('paste_page_cache_');
    final pdf = textPdf(dir, 'pages', List.generate(5, (i) => ['Page $i']));
    doc = await PdfDocument.openFile(pdf.path);
  });
  tearDownAll(() async {
    await doc.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> until(bool Function() condition) async {
    for (var i = 0; !condition() && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    expect(condition(), isTrue);
  }

  test('Visible pages paint first, returning reuses the LRU and pressure frees neighbors', () async {
    var paints = 0;
    final cache = PdfPageCache(() => paints++, maxPages: 3);
    addTearDown(cache.dispose);
    cache.update(doc.pages, {0: .25}, prefetch: {1: .25, 2: .25});
    await until(() => cache[2] != null);
    expect(paints, 1);
    final first = cache[0]!;
    expect(cache[1], isNotNull);
    cache.update(doc.pages, {1: .25}, prefetch: {0: .25, 3: .25});
    await until(() => cache[3] != null);
    expect(cache[2], isNull);
    cache.update(doc.pages, {0: .25});
    expect(cache[0], same(first));
    cache.releaseOffscreen();
    expect(cache[0], same(first));
    expect(cache[1], isNull);
    expect(cache[3], isNull);
  });

  test(
    'A stale render cannot replace a new document and bytes bound prefetch',
    () async {
      final cache = PdfPageCache(() {}, maxBytes: 150000);
      addTearDown(cache.dispose);
      cache.update(doc.pages, {1: 2, 2: 2});
      cache.clear();
      cache.update(doc.pages, {1: .25}, prefetch: {3: .25});
      await until(() => cache[1] != null);
      expect(cache[1]!.width, 149);
      expect(cache.targetWidth(2), 0);
      expect(cache.targetWidth(3), 0);
      cache.update(doc.pages, {4: .25});
      await until(() => cache[4] != null);
      expect(cache[1], isNull);
    },
  );
}
