import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

typedef _PageRequest = ({PdfPage page, int width, int height});

/// Source page numbers survive blank sheets, copies and page reordering.
/// Only the latest viewport owns the queue. Completed textures stay in an
/// LRU so reversing a scroll or returning from a link needs no new render.
class PdfPageCache {
  PdfPageCache(this._onChanged, {this.maxBytes = 96 << 20, this.maxPages = 12});

  final void Function() _onChanged;
  final int maxBytes;
  final int maxPages;
  int _bytes = 0;
  Set<int> _visible = {};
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

  void _drop(int source) {
    final image = _images.remove(source);
    if (image == null) return;
    _bytes -= image.width * image.height * 4;
    image.dispose();
  }

  void _trim() {
    while (_images.length > maxPages || _bytes > maxBytes) {
      final oldest = _images.keys
          .where((i) => !_visible.contains(i))
          .firstOrNull;
      if (oldest == null) return; // Never evict a page still on screen.
      _drop(oldest);
    }
  }

  void releaseOffscreen() {
    _queue.removeWhere((i, _) => !_visible.contains(i));
    for (final job in _running.entries) {
      if (!_visible.contains(job.key)) job.value.token.cancel();
    }
    for (final source in _images.keys.toList()) {
      if (!_visible.contains(source)) _drop(source);
    }
  }

  void update(
    List<PdfPage?> pages,
    Map<int, double> visible, {
    Map<int, double> prefetch = const {},
  }) {
    _visible = visible.keys.toSet();
    final scales = {
      ...visible,
      for (final entry in prefetch.entries)
        if (!visible.containsKey(entry.key)) entry.key: entry.value,
    };
    // Refresh the least urgent neighbor first, visible pages last.
    for (final i in scales.keys.toList().reversed) {
      final image = _images.remove(i);
      if (image != null) _images[i] = image;
    }
    _trim();
    for (final entry in _running.entries) {
      if (!scales.containsKey(entry.key)) entry.value.token.cancel();
    }
    _queue.clear();
    var remaining = maxBytes;
    var slots = maxPages;
    for (final entry in scales.entries) {
      final source = entry.key;
      final page = pages.elementAtOrNull(source);
      if (page == null) continue;
      final longest = math.max(1.0, math.max(page.width, page.height));
      final scale = math.min(entry.value, 3600 / longest);
      final width = (page.width * scale).round().clamp(1, 3600);
      final height = (page.height * scale).round().clamp(1, 3600);
      final current = _images[source];
      remaining -=
          math.max(
            width * height,
            current == null ? 0 : current.width * current.height,
          ) *
          4;
      slots--;
      final job = _running[source];
      if (!_visible.contains(source) && (remaining < 0 || slots < 0)) {
        job?.token.cancel();
        continue;
      }
      if ((_images[source]?.width ?? 0) >= width) {
        // Scrolling resumed while this preview was being sharpened. Free
        // the render slot for incoming pages, keeping the preview on screen.
        if (job != null && job.width > width && !job.token.isCanceled) {
          job.token.cancel();
        }
        continue;
      }
      if (job != null && !job.token.isCanceled) {
        if (job.width > width && !_visible.contains(source)) {
          job.token.cancel();
        } else if (job.width >= width) {
          continue;
        }
      }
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
      // Leave a slot available for a newly visible page. Don't let
      // speculative work jump ahead of a queued visible upgrade.
      if (!_visible.contains(source) && _running.isNotEmpty) return;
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
        priority: _visible.contains(source)
            ? PdfPageRenderPriority.high
            : PdfPageRenderPriority.low,
      );
      if (image == null) return;
      if (token.isCanceled) {
        image.dispose();
        return;
      }
      _drop(source);
      _images[source] = image;
      _bytes += image.width * image.height * 4;
      _trim();
      if (_visible.contains(source)) _onChanged();
    } catch (_) {
      // A failed preview must not block other pages. Retry on the next update.
    } finally {
      _running.remove(source);
      _pump();
    }
  }

  void clear() {
    _visible.clear();
    releaseOffscreen();
  }

  void dispose() => clear();
}
