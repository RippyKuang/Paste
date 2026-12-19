import 'dart:io';

/// PDFium closes document handles asynchronously after the reader is disposed.
/// Windows keeps the file locked until that close finishes. Don't hide leaks
/// or unrelated filesystem failures.
Future<void> deletePdfFixture(Directory dir) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException catch (error) {
      if (!Platform.isWindows ||
          error.osError?.errorCode != 32 ||
          attempt >= 40) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }
}
