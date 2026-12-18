import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

typedef _PageRequest = ({PdfPage page, int width, int height});

/// Only keep the current viewport and its prefetch margin. The most recent
/// viewport replaces queued work, including after a fast scroll or page jump.
class PdfPageCache {
  PdfPageCache(this._onChanged);

  final void Function() _onChanged;
  final _images = <int, ui.Image>{};
  final _queue = <int, _PageRequest>{};
  final _running = <int, ({int width, PdfPageRenderCancellationToken token})>{};

  ui.Image? operator [](int source) => _images[source];

  // A pending full-size replacement also counts when deciding whether the
  // viewport needs a sharper tile.
  int targetWidth(int source) =>
      _queue[source]?.width ??
      _running[source]?.width ??
      _images[source]?.width ??
      0;

  /// Scales are ordered by priority, visible pages before prefetches.
  void update(List<PdfPage?> pages, Map<int, double> scales) {
    _images.removeWhere((source, image) {
      if (scales.containsKey(source)) return false;
      image.dispose();
      return true;
    });
    for (final entry in _running.entries) {
      if (!scales.containsKey(entry.key)) entry.value.token.cancel();
    }
    _queue.clear();
    for (final entry in scales.entries) {
      final source = entry.key;
      final page = pages.elementAtOrNull(source);
      if (page == null) continue;
      final longest = math.max(1.0, math.max(page.width, page.height));
      final scale = math.min(entry.value, 3600 / longest);
      final width = (page.width * scale).round().clamp(1, 3600);
      final height = (page.height * scale).round().clamp(1, 3600);
      final job = _running[source];
      if ((_images[source]?.width ?? 0) >= width) {
        // Scrolling resumed while this preview was being sharpened. Free
        // the render slot for incoming pages, keeping the preview on screen.
        if (job != null && job.width > width && !job.token.isCanceled) {
          job.token.cancel();
        }
        continue;
      }
      if (job != null && !job.token.isCanceled && job.width >= width) continue;
      _queue[source] = (page: page, width: width, height: height);
    }
    _pump();
  }

  void _pump() {
    // Limit simultaneous PDFium buffers and texture uploads. Keep a preview
    // visible until its replacement at reading resolution is ready.
    while (_running.length < 2) {
      final source = _queue.keys
          .where((i) => !_running.containsKey(i))
          .firstOrNull;
      if (source == null) return;
      final request = _queue.remove(source)!;
      final token = request.page.createCancellationToken();
      _running[source] = (width: request.width, token: token);
      _render(source, request, token);
    }
  }

  Future<void> _render(
    int source,
    _PageRequest request,
    PdfPageRenderCancellationToken token,
  ) async {
    try {
      final image = await request.page.renderForDisplay(
        fullWidth: request.width.toDouble(),
        fullHeight: request.height.toDouble(),
        width: request.width,
        height: request.height,
        cancellationToken: token,
      );
      if (image == null) return;
      if (token.isCanceled) {
        image.dispose();
        return;
      }
      _images[source]?.dispose();
      _images[source] = image;
      _onChanged();
    } catch (_) {
      // A failed preview must not block other pages. Retry on the next update.
    } finally {
      _running.remove(source);
      _pump();
    }
  }

  void clear() {
    _queue.clear();
    for (final job in _running.values) {
      job.token.cancel();
    }
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }

  void dispose() => clear();
}
