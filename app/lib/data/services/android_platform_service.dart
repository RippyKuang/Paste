import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/models/canvas_models.dart';

class NativeStylusSample {
  const NativeStylusSample({
    required this.xLogical,
    required this.yLogical,
    required this.pressure,
    required this.tilt,
    required this.dtMs,
  });

  final double xLogical;
  final double yLogical;
  final double pressure;
  final double tilt;
  final int dtMs;
}

class NativeStylusStrokeEvent {
  const NativeStylusStrokeEvent({
    required this.tool,
    required this.colorArgb,
    required this.opacity,
    required this.samples,
    this.widthPt,
  });

  final String tool;
  final int colorArgb;
  final double opacity;
  final List<NativeStylusSample> samples;
  final double? widthPt;
}

class AndroidDeviceProfile {
  const AndroidDeviceProfile({
    this.isAndroid = false,
    this.sdkInt = 0,
    this.hasStylusHardware = false,
    this.hasCamera = false,
    this.refreshRate = 60.0,
    this.model = '',
  });

  final bool isAndroid;
  final int sdkInt;
  final bool hasStylusHardware;
  final bool hasCamera;
  final double refreshRate;
  final String model;
}

/// Bridge to Android native capabilities:
/// - Jetpack Ink (`InProgressStrokesView`) front-buffered low-latency stylus overlay
/// - Native system camera photo capture (`ACTION_IMAGE_CAPTURE` + `FileProvider`)
/// - System browser OAuth URL launch (`ACTION_VIEW`)
///
/// Gracefully no-ops on Linux / macOS / Windows desktop builds.
class AndroidPlatformService {
  AndroidPlatformService._() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  static final AndroidPlatformService instance = AndroidPlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'dev.paste.paste_app/platform',
  );

  final _strokeListeners =
      <String, Future<void> Function(NativeStylusStrokeEvent)>{};
  AndroidDeviceProfile? _cachedProfile;
  FingerAction? _savedFingerAction;

  FingerAction get fingerAction =>
      _savedFingerAction ??
      (defaultTargetPlatform == TargetPlatform.android
          ? FingerAction.erase
          : FingerAction.useTool);

  Future<void> loadFingerAction() async {
    if (!Platform.isAndroid) return;
    final name = await _channel.invokeMethod<String>('getFingerAction');
    _savedFingerAction = FingerAction.values
        .where((v) => v.name == name)
        .firstOrNull;
  }

  Future<void> saveFingerAction(FingerAction action) async {
    _savedFingerAction = action;
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('setFingerAction', action.name);
    }
  }

  bool get isAndroid => Platform.isAndroid;

  void setNativeStrokeListener(
    String itemId,
    Future<void> Function(NativeStylusStrokeEvent stroke)? listener,
  ) {
    if (listener == null) {
      _strokeListeners.remove(itemId);
    } else {
      _strokeListeners[itemId] = listener;
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onNativeStrokeCompleted') {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final listener = _strokeListeners[args['itemId']];
      if (listener == null) return true;
      final rawPts = (args['points'] as List<dynamic>? ?? const []);
      final samples = <NativeStylusSample>[];
      for (final raw in rawPts) {
        final m = Map<String, dynamic>.from(raw as Map);
        samples.add(
          NativeStylusSample(
            xLogical: (m['x'] as num).toDouble(),
            yLogical: (m['y'] as num).toDouble(),
            pressure: (m['p'] as num?)?.toDouble() ?? 0.55,
            tilt: (m['t'] as num?)?.toDouble() ?? 0.0,
            dtMs: (m['dt'] as num?)?.toInt() ?? 0,
          ),
        );
      }
      if (samples.isNotEmpty) {
        await listener(
          NativeStylusStrokeEvent(
            tool: (args['tool'] as String?) ?? 'pen',
            colorArgb: (args['colorArgb'] as num?)?.toInt() ?? 0xFF1D4ED8,
            opacity: (args['opacity'] as num?)?.toDouble() ?? 1.0,
            widthPt: (args['widthPt'] as num?)?.toDouble(),
            samples: samples,
          ),
        );
      }
      return true;
    }
    return null;
  }

  Future<AndroidDeviceProfile> getDeviceProfile() async {
    if (!Platform.isAndroid) return const AndroidDeviceProfile();
    if (_cachedProfile != null) return _cachedProfile!;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceProfile',
      );
      if (raw != null) {
        _cachedProfile = AndroidDeviceProfile(
          isAndroid: (raw['isAndroid'] as bool?) ?? true,
          sdkInt: (raw['sdkInt'] as num?)?.toInt() ?? 0,
          hasStylusHardware: (raw['hasStylusHardware'] as bool?) ?? false,
          hasCamera: (raw['hasCamera'] as bool?) ?? false,
          refreshRate: (raw['refreshRate'] as num?)?.toDouble() ?? 60.0,
          model: (raw['model'] as String?) ?? 'Android',
        );
        return _cachedProfile!;
      }
    } catch (_) {}
    return const AndroidDeviceProfile(isAndroid: true);
  }

  Future<bool> showPdfFolder(String path, String title) async {
    if (!Platform.isAndroid) return false;
    return await _channel.invokeMethod<bool>('showPdfFolder', {
          'path': path,
          'title': title,
        }) ??
        false;
  }

  Future<bool> openUrl(String url) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openUrl', {'url': url});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Launches the Android system camera and returns the captured JPEG file path,
  /// or `null` if cancelled or unavailable.
  Future<String?> captureCameraPhoto() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('captureCameraPhoto');
    } catch (_) {
      return null;
    }
  }

  /// Syncs the native Jetpack Ink front-buffered wet-ink overlay with Flutter's
  /// active canvas tool, brush styling and drawable bounds (in physical pixels).
  Future<void> configureStylusOverlay({
    required bool enabled,
    String? itemId,
    String tool = 'pen',
    int colorArgb = 0xFF1D4ED8,
    double strokeWidthPx = 4.0,
    double widthPt = 2.0,
    double opacity = 1.0,
    Rect? canvasBoundsPx,
  }) async {
    if (!Platform.isAndroid) return;
    Map<String, double> bounds(Rect rect) => {
      'l': rect.left,
      't': rect.top,
      'r': rect.right,
      'b': rect.bottom,
    };

    try {
      await _channel.invokeMethod<bool>('configureStylusOverlay', {
        'enabled': enabled,
        'itemId': itemId,
        'tool': tool,
        'colorArgb': colorArgb,
        'strokeWidthPx': strokeWidthPx,
        'widthPt': widthPt,
        'opacity': opacity,
        if (canvasBoundsPx != null) 'canvasBoundsPx': bounds(canvasBoundsPx),
      });
    } catch (_) {
      // Fall back silently to Flutter's own vector ink overlay
    }
  }
}
