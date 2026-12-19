enum SyncMode {
  disabled,
  localDir,
  googleDrive;

  String get wireValue => switch (this) {
    SyncMode.disabled => 'disabled',
    SyncMode.localDir => 'localDir',
    SyncMode.googleDrive => 'googleDrive',
  };

  static SyncMode fromWire(String? v) => switch (v) {
    'localDir' => SyncMode.localDir,
    'googleDrive' => SyncMode.googleDrive,
    _ => SyncMode.disabled,
  };
}

enum BlobCachePolicy {
  full,
  pinnedAndActive,
  onDemand;

  String get wireValue => switch (this) {
    BlobCachePolicy.full => 'full',
    BlobCachePolicy.pinnedAndActive => 'pinnedAndActive',
    BlobCachePolicy.onDemand => 'onDemand',
  };

  static BlobCachePolicy fromWire(String? v) => switch (v) {
    'pinnedAndActive' => BlobCachePolicy.pinnedAndActive,
    'onDemand' => BlobCachePolicy.onDemand,
    _ => BlobCachePolicy.full,
  };
}

class SyncConfigModel {
  const SyncConfigModel({
    this.mode = SyncMode.disabled,
    this.localDirPath,
    this.gdriveRootFolder = 'PasteLibrary',
    this.gdriveClientId,
    this.gdriveClientSecret,
    this.autoSync = true,
    this.autoSyncIntervalSec = 60,
    this.exportOpenMirror = true,
    this.autoCleanup = false,
    this.blobCachePolicy = BlobCachePolicy.full,
    this.compactionThreshold = 30,
  });

  final SyncMode mode;
  final String? localDirPath;
  final String gdriveRootFolder;
  final String? gdriveClientId;
  final String? gdriveClientSecret;
  final bool autoSync;
  final int autoSyncIntervalSec;
  final bool exportOpenMirror;
  final bool autoCleanup;
  final BlobCachePolicy blobCachePolicy;
  final int compactionThreshold;

  factory SyncConfigModel.fromJson(Map<String, dynamic> j) => SyncConfigModel(
    mode: SyncMode.fromWire(j['mode'] as String?),
    localDirPath: j['localDirPath'] as String?,
    gdriveRootFolder: (j['gdriveRootFolder'] as String?) ?? 'PasteLibrary',
    gdriveClientId: j['gdriveClientId'] as String?,
    gdriveClientSecret: j['gdriveClientSecret'] as String?,
    autoSync: (j['autoSync'] as bool?) ?? true,
    autoSyncIntervalSec: (j['autoSyncIntervalSec'] as num?)?.toInt() ?? 60,
    exportOpenMirror: (j['exportOpenMirror'] as bool?) ?? true,
    autoCleanup: (j['autoCleanup'] as bool?) ?? false,
    blobCachePolicy: BlobCachePolicy.fromWire(j['blobCachePolicy'] as String?),
    compactionThreshold: (j['compactionThreshold'] as num?)?.toInt() ?? 30,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.wireValue,
    'localDirPath': localDirPath,
    'gdriveRootFolder': gdriveRootFolder.trim().isEmpty
        ? 'PasteLibrary'
        : gdriveRootFolder.trim(),
    'gdriveClientId': gdriveClientId,
    'gdriveClientSecret': gdriveClientSecret,
    'autoSync': autoSync,
    'autoSyncIntervalSec': autoSyncIntervalSec,
    'exportOpenMirror': exportOpenMirror,
    'autoCleanup': autoCleanup,
    'blobCachePolicy': blobCachePolicy.wireValue,
    'compactionThreshold': compactionThreshold,
  };

  SyncConfigModel copyWith({
    SyncMode? mode,
    String? localDirPath,
    bool clearLocalDirPath = false,
    String? gdriveRootFolder,
    String? gdriveClientId,
    bool clearGdriveClientId = false,
    String? gdriveClientSecret,
    bool clearGdriveClientSecret = false,
    bool? autoSync,
    int? autoSyncIntervalSec,
    bool? exportOpenMirror,
    bool? autoCleanup,
    BlobCachePolicy? blobCachePolicy,
    int? compactionThreshold,
  }) => SyncConfigModel(
    mode: mode ?? this.mode,
    localDirPath: clearLocalDirPath
        ? null
        : (localDirPath ?? this.localDirPath),
    gdriveRootFolder: gdriveRootFolder ?? this.gdriveRootFolder,
    gdriveClientId: clearGdriveClientId
        ? null
        : (gdriveClientId ?? this.gdriveClientId),
    gdriveClientSecret: clearGdriveClientSecret
        ? null
        : (gdriveClientSecret ?? this.gdriveClientSecret),
    autoSync: autoSync ?? this.autoSync,
    autoSyncIntervalSec: autoSyncIntervalSec ?? this.autoSyncIntervalSec,
    exportOpenMirror: exportOpenMirror ?? this.exportOpenMirror,
    autoCleanup: autoCleanup ?? this.autoCleanup,
    blobCachePolicy: blobCachePolicy ?? this.blobCachePolicy,
    compactionThreshold: compactionThreshold ?? this.compactionThreshold,
  );
}

class SyncReportModel {
  const SyncReportModel({
    required this.startedAtMs,
    required this.finishedAtMs,
    required this.catalogOpsPushed,
    required this.catalogOpsPulled,
    required this.canvasOpsPushed,
    required this.canvasOpsPulled,
    required this.snapshotsCompacted,
    required this.blobsUploaded,
    required this.blobsDownloaded,
    required this.exportsWritten,
    required this.pulledAnyChanges,
    this.uploadedBytes,
    this.downloadedBytes,
    this.filesUploaded = 0,
    this.filesDownloaded = 0,
    this.attachmentsTrashed = 0,
    this.cleanupSkipped = false,
  });

  final int startedAtMs;
  final int finishedAtMs;
  final int catalogOpsPushed;
  final int catalogOpsPulled;
  final int canvasOpsPushed;
  final int canvasOpsPulled;
  final int snapshotsCompacted;
  final int blobsUploaded;
  final int blobsDownloaded;
  final int exportsWritten;
  final bool pulledAnyChanges;
  final int? uploadedBytes;
  final int? downloadedBytes;
  final int filesUploaded;
  final int filesDownloaded;
  final int attachmentsTrashed;
  final bool cleanupSkipped;

  int get totalPushed => catalogOpsPushed + canvasOpsPushed + blobsUploaded;
  int get totalPulled => catalogOpsPulled + canvasOpsPulled + blobsDownloaded;

  factory SyncReportModel.fromJson(Map<String, dynamic> j) => SyncReportModel(
    startedAtMs: (j['startedAtMs'] as num?)?.toInt() ?? 0,
    finishedAtMs: (j['finishedAtMs'] as num?)?.toInt() ?? 0,
    catalogOpsPushed: (j['catalogOpsPushed'] as num?)?.toInt() ?? 0,
    catalogOpsPulled: (j['catalogOpsPulled'] as num?)?.toInt() ?? 0,
    canvasOpsPushed: (j['canvasOpsPushed'] as num?)?.toInt() ?? 0,
    canvasOpsPulled: (j['canvasOpsPulled'] as num?)?.toInt() ?? 0,
    snapshotsCompacted: (j['snapshotsCompacted'] as num?)?.toInt() ?? 0,
    blobsUploaded: (j['blobsUploaded'] as num?)?.toInt() ?? 0,
    blobsDownloaded: (j['blobsDownloaded'] as num?)?.toInt() ?? 0,
    exportsWritten: (j['exportsWritten'] as num?)?.toInt() ?? 0,
    pulledAnyChanges: (j['pulledAnyChanges'] as bool?) ?? false,
    uploadedBytes: (j['uploadedBytes'] as num?)?.toInt(),
    downloadedBytes: (j['downloadedBytes'] as num?)?.toInt(),
    filesUploaded: (j['filesUploaded'] as num?)?.toInt() ?? 0,
    filesDownloaded: (j['filesDownloaded'] as num?)?.toInt() ?? 0,
    attachmentsTrashed: (j['attachmentsTrashed'] as num?)?.toInt() ?? 0,
    cleanupSkipped: (j['cleanupSkipped'] as bool?) ?? false,
  );
}

class SyncStorageReport {
  SyncStorageReport.fromJson(Map<String, dynamic> json)
    : totalFiles = json['totalFiles'] as int,
      totalBytes = json['totalBytes'] as int,
      unusedPdfs = json['unusedPdfs'] as int,
      unusedImages = json['unusedImages'] as int,
      unusedBytes = json['unusedBytes'] as int,
      preview = json['preview'] as String,
      trashed = json['trashed'] as int;

  final int totalFiles;
  final int totalBytes;
  final int unusedPdfs;
  final int unusedImages;
  final int unusedBytes;
  final String preview;
  final int trashed;
}

class OAuthFlowStatusModel {
  const OAuthFlowStatusModel({
    required this.state,
    this.authUrl,
    this.redirectUri,
    this.email,
    this.error,
  });

  /// One of: `idle`, `waitingBrowser`, `succeeded`, `failed`.
  final String state;
  final String? authUrl;
  final String? redirectUri;
  final String? email;
  final String? error;

  bool get isWaitingBrowser => state == 'waitingBrowser';
  bool get isSucceeded => state == 'succeeded';
  bool get isFailed => state == 'failed';

  factory OAuthFlowStatusModel.fromJson(Map<String, dynamic> j) =>
      OAuthFlowStatusModel(
        state: (j['state'] as String?) ?? 'idle',
        authUrl: j['authUrl'] as String?,
        redirectUri: j['redirectUri'] as String?,
        email: j['email'] as String?,
        error: j['error'] as String?,
      );
}

class SyncDeviceInfo {
  const SyncDeviceInfo({
    required this.deviceId,
    required this.peerId,
    required this.deviceName,
  });

  final String deviceId;
  final int peerId;
  final String deviceName;

  factory SyncDeviceInfo.fromJson(Map<String, dynamic> j) => SyncDeviceInfo(
    deviceId: (j['deviceId'] as String?) ?? '',
    peerId: (j['peerId'] as num?)?.toInt() ?? 0,
    deviceName: (j['deviceName'] as String?) ?? '',
  );
}

class SyncStatusModel {
  const SyncStatusModel({
    required this.config,
    required this.isSyncing,
    required this.gdriveConnected,
    this.gdriveEmail,
    required this.oauthStatus,
    this.lastSyncAtMs,
    this.lastReport,
    this.lastError,
    required this.device,
  });

  final SyncConfigModel config;
  final bool isSyncing;
  final bool gdriveConnected;
  final String? gdriveEmail;
  final OAuthFlowStatusModel oauthStatus;
  final int? lastSyncAtMs;
  final SyncReportModel? lastReport;
  final String? lastError;
  final SyncDeviceInfo device;

  bool get isConfigured => switch (config.mode) {
    SyncMode.disabled => false,
    SyncMode.localDir =>
      config.localDirPath != null && config.localDirPath!.trim().isNotEmpty,
    SyncMode.googleDrive => gdriveConnected,
  };

  factory SyncStatusModel.fromJson(Map<String, dynamic> j) => SyncStatusModel(
    config: SyncConfigModel.fromJson(
      (j['config'] as Map<String, dynamic>?) ?? const {},
    ),
    isSyncing: (j['isSyncing'] as bool?) ?? false,
    gdriveConnected: (j['gdriveConnected'] as bool?) ?? false,
    gdriveEmail: j['gdriveEmail'] as String?,
    oauthStatus: OAuthFlowStatusModel.fromJson(
      (j['oauthStatus'] as Map<String, dynamic>?) ?? const {},
    ),
    lastSyncAtMs: (j['lastSyncAtMs'] as num?)?.toInt(),
    lastReport: j['lastReport'] != null
        ? SyncReportModel.fromJson(j['lastReport'] as Map<String, dynamic>)
        : null,
    lastError: j['lastError'] as String?,
    device: SyncDeviceInfo.fromJson(
      (j['device'] as Map<String, dynamic>?) ?? const {},
    ),
  );
}
