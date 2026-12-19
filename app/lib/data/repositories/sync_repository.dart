import '../../domain/models/sync_models.dart';
import '../services/paste_ffi_service.dart';

class SyncRepository {
  SyncRepository({required this._ffi});

  final PasteFfiService _ffi;

  // Only an atomic read, without opening the config or waiting for SQLite.
  bool get isRunning => _ffi.invoke('sync_is_running') as bool;

  Future<SyncStatusModel> getStatus() async {
    final raw = _ffi.invoke('sync_get_status') as Map<String, dynamic>;
    return SyncStatusModel.fromJson(raw);
  }

  Future<SyncStatusModel> saveConfig(SyncConfigModel config) async {
    final raw =
        _ffi.invoke('sync_save_config', {'config': config.toJson()})
            as Map<String, dynamic>;
    return SyncStatusModel.fromJson(raw);
  }

  Future<({String authUrl, String redirectUri})> startGoogleDriveOAuth({
    required String clientId,
    String? clientSecret,
    String? rootFolder,
  }) async {
    final raw =
        _ffi.invoke('sync_start_gdrive_oauth', {
              'clientId': clientId,
              if (clientSecret != null && clientSecret.trim().isNotEmpty)
                'clientSecret': clientSecret.trim(),
              if (rootFolder != null && rootFolder.trim().isNotEmpty)
                'rootFolder': rootFolder.trim(),
            })
            as Map<String, dynamic>;
    return (
      authUrl: raw['authUrl'] as String,
      redirectUri: raw['redirectUri'] as String,
    );
  }

  Future<SyncStatusModel> completeGoogleDriveCode(String code) async {
    final raw = await _ffi.invokeInBackground('sync_complete_gdrive_code', {
      'code': code,
    }) as Map<String, dynamic>;
    return SyncStatusModel.fromJson(raw);
  }

  Future<SyncStatusModel> disconnectGoogleDrive() async {
    final raw = _ffi.invoke('sync_disconnect_gdrive') as Map<String, dynamic>;
    return SyncStatusModel.fromJson(raw);
  }

  Future<SyncStorageReport> manageStorage({String? preview}) async {
    final result = await _ffi.invokeInBackground(
      preview == null ? 'sync_storage_scan' : 'sync_storage_trash',
      {'preview': ?preview},
    );
    return SyncStorageReport.fromJson(result as Map<String, dynamic>);
  }

  Future<bool> triggerSync() async {
    final raw = _ffi.invoke('sync_trigger') as Map<String, dynamic>;
    return (raw['started'] as bool?) ?? false;
  }

  Future<SyncReportModel> runSyncBlocking() async {
    final raw = _ffi.invoke('sync_run_blocking') as Map<String, dynamic>;
    return SyncReportModel.fromJson(raw);
  }

  Future<SyncReportModel> fetchItemOnDemand(String itemId) async {
    final raw = await _ffi.invokeInBackground('sync_fetch_item', {
      'itemId': itemId,
    }) as Map<String, dynamic>;
    return SyncReportModel.fromJson(raw);
  }
}
