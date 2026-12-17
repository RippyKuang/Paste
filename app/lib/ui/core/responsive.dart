import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../domain/models/sync_models.dart';

/// Material-3 inspired adaptive window size classes strictly computed from
/// available window width (never locking orientation or assuming fixed hardware).
enum PasteWindowClass {
  /// Narrow phone or split-screen pane (`width < 640`).
  compact,

  /// Tablet portrait, foldable unfolded, or medium split-screen (`640 <= width < 1040`).
  medium,

  /// Desktop workstation or wide landscape tablet (`width >= 1040`).
  expanded,
}

class PasteBreakpoints {
  static const double compactMax = 640.0;
  static const double mediumMax = 1040.0;

  static PasteWindowClass ofWidth(double width) {
    if (width < compactMax) return PasteWindowClass.compact;
    if (width < mediumMax) return PasteWindowClass.medium;
    return PasteWindowClass.expanded;
  }

  static PasteWindowClass of(BuildContext context) =>
      ofWidth(MediaQuery.sizeOf(context).width);

  static bool get isMobileOs => Platform.isAndroid || Platform.isIOS;

  /// Recommended offline blob caching policy when initializing sync on a device.
  static BlobCachePolicy recommendedCachePolicyForWidth(double width) {
    if (!isMobileOs) return BlobCachePolicy.full;
    if (width < compactMax) return BlobCachePolicy.onDemand;
    return BlobCachePolicy.pinnedAndActive;
  }
}
