import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../../data/repositories/sync_repository.dart';
import '../../../../data/services/android_platform_service.dart';
import '../../../../domain/models/sync_models.dart';

class SyncViewModel extends ChangeNotifier {
  SyncViewModel({required SyncRepository repository}) : _repo = repository;

  final SyncRepository _repo;

  SyncStatusModel? _status;
  String? _uiError;
  bool _disposed = false;
  int? _lastNotifiedFinishMs;
  bool _wasOAuthWaiting = false;

  Timer? _pollTimer;
  Timer? _autoSyncTimer;
  Timer? _startupSyncTimer;

  /// Fired whenever a background sync cycle finishes with remote changes merged
  /// into the local vault so open library / canvas views can refresh silently.
  VoidCallback? onRemoteChangesPulled;

  SyncStatusModel? get status => _status;
  String? get uiError => _uiError;
  bool get isPolling => _pollTimer != null;
  bool get isSyncing => _status?.isSyncing ?? false;
  bool get isConfigured => _status?.isConfigured ?? false;

  Future<void> initialize() async {
    await refreshStatus();
    if (_disposed) return;

    final st = _status;
    if (st != null && st.isConfigured && st.config.autoSync) {
      _startupSyncTimer?.cancel();
      _startupSyncTimer = Timer(const Duration(seconds: 2), () {
        if (!_disposed) {
          unawaited(triggerSync());
        }
      });
    }
  }

  Future<void> refreshStatus({bool polling = false}) async {
    try {
      // Avoid disk I/O and rebuilding the reader's sync controls every 600 ms.
      if (polling &&
          isSyncing &&
          !_status!.oauthStatus.isWaitingBrowser &&
          _repo.isRunning) {
        return;
      }
      final st = await _repo.getStatus();
      if (_disposed) return;
      _applyStatus(st);
    } catch (e) {
      if (_disposed) return;
      _uiError = '$e';
      notifyListeners();
    }
  }

  void _applyStatus(SyncStatusModel next) {
    final prevWaiting = _wasOAuthWaiting;
    // A saved report is already reflected in the vault at startup.
    if (_status == null) _lastNotifiedFinishMs = next.lastReport?.finishedAtMs;
    _status = next;
    _uiError = null;

    // Detect completion of a sync cycle that pulled remote updates
    final rep = next.lastReport;
    if (!next.isSyncing &&
        rep != null &&
        rep.finishedAtMs > 0 &&
        rep.finishedAtMs != _lastNotifiedFinishMs) {
      _lastNotifiedFinishMs = rep.finishedAtMs;
      if (rep.pulledAnyChanges) {
        onRemoteChangesPulled?.call();
      }
    }

    // If OAuth loopback just succeeded in the background, kick off an initial sync
    final nowWaiting = next.oauthStatus.isWaitingBrowser;
    _wasOAuthWaiting = nowWaiting;
    if (prevWaiting && !nowWaiting && next.oauthStatus.isSucceeded) {
      unawaited(triggerSync());
    }

    _reconcilePollTimer();
    _reconcileAutoSyncTimer();
    notifyListeners();
  }

  void _reconcilePollTimer() {
    final st = _status;
    final needPoll =
        st != null && (st.isSyncing || st.oauthStatus.isWaitingBrowser);
    if (needPoll && _pollTimer == null) {
      _pollTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
        if (!_disposed) {
          unawaited(refreshStatus(polling: true));
        }
      });
    } else if (!needPoll && _pollTimer != null) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  void _reconcileAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;

    final st = _status;
    if (st == null || !st.isConfigured || !st.config.autoSync) {
      return;
    }
    final sec = st.config.autoSyncIntervalSec.clamp(15, 3600);
    _autoSyncTimer = Timer.periodic(Duration(seconds: sec), (_) {
      if (!_disposed && !isSyncing) {
        unawaited(triggerSync());
      }
    });
  }

  Future<bool> saveConfig(SyncConfigModel config) async {
    try {
      final st = await _repo.saveConfig(config);
      if (_disposed) return false;
      _applyStatus(st);
      return true;
    } catch (e) {
      if (_disposed) return false;
      _uiError = '$e';
      notifyListeners();
      return false;
    }
  }

  Future<SyncStorageReport> manageStorage({String? preview}) =>
      _repo.manageStorage(preview: preview);

  Future<bool> triggerSync() async {
    try {
      final started = await _repo.triggerSync();
      if (_disposed) return false;
      await refreshStatus();
      return started;
    } catch (e) {
      if (_disposed) return false;
      _uiError = '$e';
      notifyListeners();
      return false;
    }
  }

  Future<({String authUrl, String redirectUri})?> startGoogleDriveOAuth({
    required String clientId,
    String? clientSecret,
    String? rootFolder,
  }) async {
    try {
      final res = await _repo.startGoogleDriveOAuth(
        clientId: clientId,
        clientSecret: clientSecret,
        rootFolder: rootFolder,
      );
      if (_disposed) return null;
      await refreshStatus();
      unawaited(launchBrowser(res.authUrl));
      return res;
    } catch (e) {
      if (_disposed) return null;
      _uiError = '$e';
      notifyListeners();
      return null;
    }
  }

  Future<bool> completeGoogleDriveCode(String code) async {
    try {
      final st = await _repo.completeGoogleDriveCode(code);
      if (_disposed) return false;
      _applyStatus(st);
      if (st.isConfigured) {
        unawaited(triggerSync());
      }
      return true;
    } catch (e) {
      if (_disposed) return false;
      _uiError = '$e';
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnectGoogleDrive() async {
    try {
      final st = await _repo.disconnectGoogleDrive();
      if (_disposed) return;
      _applyStatus(st);
    } catch (e) {
      if (_disposed) return;
      _uiError = '$e';
      notifyListeners();
    }
  }

  Future<void> launchBrowser(String url) async {
    try {
      if (Platform.isAndroid) {
        await AndroidPlatformService.instance.openUrl(url);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      } else if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url]);
      }
    } catch (e) {
      debugPrint('Failed to launch system browser for OAuth: $e');
    }
  }

  String formatLastSyncSummary() {
    final st = _status;
    if (st == null || st.config.mode == SyncMode.disabled) {
      return '未开启云端同步';
    }
    if (st.isSyncing) {
      return '正在增量同步…';
    }
    if (st.lastError != null && st.lastError!.isNotEmpty) {
      return '上次同步失败';
    }
    final ts = st.lastSyncAtMs;
    if (ts == null) {
      return st.isConfigured ? '已配置，尚未同步' : '等待完成配置';
    }
    final dt = DateTime.fromMillisecondsSinceEpoch(ts).toLocal();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '上次同步 $hh:$mm:$ss';
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _autoSyncTimer?.cancel();
    _startupSyncTimer?.cancel();
    super.dispose();
  }
}
