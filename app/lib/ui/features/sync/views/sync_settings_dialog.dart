import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/sync_models.dart';
import '../../../core/theme.dart';
import '../view_models/sync_view_model.dart';

class SyncSettingsDialog extends StatefulWidget {
  const SyncSettingsDialog({super.key, required this.viewModel});

  final SyncViewModel viewModel;

  @override
  State<SyncSettingsDialog> createState() => _SyncSettingsDialogState();
}

class _SyncSettingsDialogState extends State<SyncSettingsDialog> {
  late SyncMode _mode;
  late bool _autoSync;
  late int _intervalSec;
  late bool _exportOpenMirror;
  late BlobCachePolicy _cachePolicy;
  String? _localDirPath;

  late final TextEditingController _clientIdCtrl;
  late final TextEditingController _clientSecretCtrl;
  late final TextEditingController _rootFolderCtrl;
  final TextEditingController _manualCodeCtrl = TextEditingController();

  bool _showSecret = false;
  bool _showManualCode = false;
  bool _busy = false;
  String? _inlineNotice;

  SyncViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    final cfg = vm.status?.config ?? const SyncConfigModel();
    _mode = cfg.mode;
    _autoSync = cfg.autoSync;
    _intervalSec = cfg.autoSyncIntervalSec;
    _exportOpenMirror = cfg.exportOpenMirror;
    _cachePolicy = cfg.blobCachePolicy;
    _localDirPath = cfg.localDirPath;

    _clientIdCtrl = TextEditingController(text: cfg.gdriveClientId ?? '');
    _clientSecretCtrl = TextEditingController(
      text: cfg.gdriveClientSecret ?? '',
    );
    _rootFolderCtrl = TextEditingController(text: cfg.gdriveRootFolder);

    vm.addListener(_onVmChanged);
    vm.refreshStatus();
  }

  void _onVmChanged() {
    if (!mounted) return;
    final st = vm.status;
    if (st != null && st.gdriveConnected && st.config.mode == SyncMode.googleDrive) {
      // Automatically switch segmented tab to Google Drive when OAuth succeeds
      if (_mode == SyncMode.disabled) {
        _mode = SyncMode.googleDrive;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    vm.removeListener(_onVmChanged);
    _clientIdCtrl.dispose();
    _clientSecretCtrl.dispose();
    _rootFolderCtrl.dispose();
    _manualCodeCtrl.dispose();
    super.dispose();
  }

  SyncConfigModel _buildConfig() {
    final base = vm.status?.config ?? const SyncConfigModel();
    final cid = _clientIdCtrl.text.trim();
    final csec = _clientSecretCtrl.text.trim();
    final folder = _rootFolderCtrl.text.trim();
    return base.copyWith(
      mode: _mode,
      localDirPath: _localDirPath,
      clearLocalDirPath: _localDirPath == null || _localDirPath!.trim().isEmpty,
      gdriveRootFolder: folder.isEmpty ? 'PasteLibrary' : folder,
      gdriveClientId: cid.isEmpty ? null : cid,
      clearGdriveClientId: cid.isEmpty,
      gdriveClientSecret: csec.isEmpty ? null : csec,
      clearGdriveClientSecret: csec.isEmpty,
      autoSync: _autoSync,
      autoSyncIntervalSec: _intervalSec,
      exportOpenMirror: _exportOpenMirror,
      blobCachePolicy: _cachePolicy,
    );
  }

  Future<void> _pickLocalDir() async {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: '选择本地云盘同步目录（Google Drive / rclone / NAS）',
    );
    if (uri != null && mounted) {
      setState(() {
        _localDirPath = uri.toFilePath();
        _inlineNotice = null;
      });
    }
  }

  Future<void> _startOAuth() async {
    final cid = _clientIdCtrl.text.trim();
    if (cid.isEmpty) {
      setState(() => _inlineNotice = '请先填写 Google OAuth Client ID');
      return;
    }
    setState(() {
      _busy = true;
      _inlineNotice = null;
    });
    final res = await vm.startGoogleDriveOAuth(
      clientId: cid,
      clientSecret: _clientSecretCtrl.text.trim(),
      rootFolder: _rootFolderCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res != null) {
        _inlineNotice = '已在浏览器打开 Google 授权页，完成授权后将自动回传连接。';
      }
    });
  }

  Future<void> _submitManualCode() async {
    final code = _manualCodeCtrl.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _inlineNotice = null;
    });
    final ok = await vm.completeGoogleDriveCode(code);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _mode = SyncMode.googleDrive;
        _manualCodeCtrl.clear();
        _showManualCode = false;
        _inlineNotice = 'Google Drive 已授权并启动首次增量同步。';
      }
    });
  }

  Future<void> _save({bool andSync = false}) async {
    if (_mode == SyncMode.localDir &&
        (_localDirPath == null || _localDirPath!.trim().isEmpty)) {
      setState(() => _inlineNotice = '请先选择本地云盘同步目录');
      return;
    }
    if (_mode == SyncMode.googleDrive && !(vm.status?.gdriveConnected ?? false)) {
      setState(() => _inlineNotice = '请先点击「浏览器授权连接 Google Drive」完成登录');
      return;
    }
    setState(() {
      _busy = true;
      _inlineNotice = null;
    });
    final ok = await vm.saveConfig(_buildConfig());
    if (!mounted) return;
    if (ok && andSync) {
      await vm.triggerSync();
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok && !andSync) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = vm.status;
    final connected = st?.gdriveConnected ?? false;
    final oauth = st?.oauthStatus;
    final waiting = oauth?.isWaitingBrowser ?? false;
    final errorMsg = vm.uiError ??
        (oauth?.isFailed == true ? oauth?.error : null) ??
        (vm.isSyncing ? null : st?.lastError);

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.cloud_sync_outlined, size: 20, color: PasteColors.accent),
          SizedBox(width: 8),
          Text(
            '多端云同步设置',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Mode Selector
              SegmentedButton<SyncMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: SyncMode.disabled,
                    label: Text('关闭', style: TextStyle(fontSize: 13)),
                    icon: Icon(Icons.cloud_off_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: SyncMode.googleDrive,
                    label: Text('Google Drive', style: TextStyle(fontSize: 13)),
                    icon: Icon(Icons.add_to_drive_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: SyncMode.localDir,
                    label: Text('本地云盘目录', style: TextStyle(fontSize: 13)),
                    icon: Icon(Icons.folder_shared_outlined, size: 16),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (s) {
                  setState(() {
                    _mode = s.first;
                    _inlineNotice = null;
                  });
                },
              ),
              const SizedBox(height: 14),

              // Mode-specific section
              if (_mode == SyncMode.disabled)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: PasteColors.sidebar,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: PasteColors.border),
                  ),
                  child: const Text(
                    '当前仅本地离线运行。启用 Google Drive 或本地云盘目录后，将在后台以增量 CRDT 日志 + SHA-256 去重文件的方式与电脑、平板、手机无缝合并。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: PasteColors.inkMuted,
                      height: 1.45,
                    ),
                  ),
                ),

              if (_mode == SyncMode.googleDrive)
                _buildGoogleDriveSection(connected, st?.gdriveEmail, oauth, waiting),

              if (_mode == SyncMode.localDir) _buildLocalDirSection(),

              if (_mode != SyncMode.disabled) ...[
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 10),
                // Common options
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '后台自动增量同步',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: PasteColors.ink,
                            ),
                          ),
                          const Text(
                            '周期拉取其它设备批注与分类变更，不阻塞阅读与书写',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_autoSync) ...[
                      DropdownButton<int>(
                        value: [30, 60, 300].contains(_intervalSec)
                            ? _intervalSec
                            : 60,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: PasteColors.ink,
                        ),
                        items: const [
                          DropdownMenuItem(value: 30, child: Text('30 秒')),
                          DropdownMenuItem(value: 60, child: Text('1 分钟')),
                          DropdownMenuItem(value: 300, child: Text('5 分钟')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _intervalSec = v);
                        },
                      ),
                      const SizedBox(width: 8),
                    ],
                    Switch(
                      value: _autoSync,
                      onChanged: (v) => setState(() => _autoSync = v),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '导出开放可读镜像 (BibTeX & Typst)',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: PasteColors.ink,
                            ),
                          ),
                          Text(
                            '在远端 exports/ 自动生成 library.bib 与纯文本笔记源码',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _exportOpenMirror,
                      onChanged: (v) => setState(() => _exportOpenMirror = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '离线 PDF 缓存策略',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: PasteColors.ink,
                            ),
                          ),
                          Text(
                            '桌面推荐全量缓存，平板推荐精读/星标固定，手机推荐按需拉取',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<BlobCachePolicy>(
                      value: _cachePolicy,
                      isDense: true,
                      underline: const SizedBox.shrink(),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: PasteColors.ink,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: BlobCachePolicy.full,
                          child: Text('全量离线'),
                        ),
                        DropdownMenuItem(
                          value: BlobCachePolicy.pinnedAndActive,
                          child: Text('精读与星标'),
                        ),
                        DropdownMenuItem(
                          value: BlobCachePolicy.onDemand,
                          child: Text('按需拉取'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _cachePolicy = v);
                      },
                    ),
                  ],
                ),
              ],

              // Inline Notice
              if (_inlineNotice != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: PasteColors.accentSoft,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _inlineNotice!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: PasteColors.accent,
                    ),
                  ),
                ),
              ],

              // Error Banner
              if (errorMsg != null && errorMsg.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: PasteColors.crimson,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          errorMsg,
                          style: const TextStyle(
                            fontSize: 12,
                            color: PasteColors.crimson,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // Last sync summary footer
              if (st != null &&
                  st.lastReport != null &&
                  !st.isSyncing &&
                  errorMsg == null) ...[
                const SizedBox(height: 12),
                _buildLastReportBar(st),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (_mode != SyncMode.disabled &&
            (_mode == SyncMode.localDir || connected))
          OutlinedButton.icon(
            onPressed: (_busy || vm.isSyncing)
                ? null
                : () => _save(andSync: true),
            icon: vm.isSyncing
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                : const Icon(Icons.sync_rounded, size: 16),
            label: Text(vm.isSyncing ? '同步中…' : '立即同步'),
          ),
        FilledButton(
          onPressed: _busy ? null : () => _save(andSync: false),
          child: const Text('保存'),
        ),
      ],
    );
  }

  Widget _buildGoogleDriveSection(
    bool connected,
    String? email,
    OAuthFlowStatusModel? oauth,
    bool waiting,
  ) {
    if (connected) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFFBBF7D0)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: PasteColors.emerald,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '已连接 Google Drive',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: PasteColors.ink,
                        ),
                      ),
                      if (email != null && email.isNotEmpty)
                        Text(
                          email,
                          style: const TextStyle(
                            fontSize: 12,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => vm.disconnectGoogleDrive(),
                  style: TextButton.styleFrom(
                    foregroundColor: PasteColors.crimson,
                  ),
                  child: const Text('断开账号'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _rootFolderCtrl,
              decoration: const InputDecoration(
                labelText: '网盘同步目录名',
                hintText: 'PasteLibrary',
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PasteColors.sidebar,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: PasteColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _clientIdCtrl,
            decoration: const InputDecoration(
              labelText: 'Google OAuth Client ID',
              hintText: 'xxxxxxxx.apps.googleusercontent.com',
            ),
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _clientSecretCtrl,
                  obscureText: !_showSecret,
                  decoration: InputDecoration(
                    labelText: 'Client Secret（桌面端凭据可选）',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _showSecret
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 16,
                      ),
                      onPressed: () =>
                          setState(() => _showSecret = !_showSecret),
                    ),
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _rootFolderCtrl,
                  decoration: const InputDecoration(
                    labelText: '网盘目录名',
                    hintText: 'PasteLibrary',
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _startOAuth,
                icon: waiting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.open_in_browser_rounded, size: 17),
                label: Text(
                  waiting ? '等待浏览器授权完成…' : '浏览器授权连接 Google Drive',
                ),
              ),
              if (waiting && oauth?.authUrl != null) ...[
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: oauth!.authUrl!));
                    setState(() => _inlineNotice = '已复制授权链接，可粘贴到任意浏览器打开。');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  label: const Text('复制链接'),
                ),
              ],
            ],
          ),
          if (waiting) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    setState(() => _showManualCode = !_showManualCode),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 26),
                ),
                child: Text(
                  _showManualCode ? '收起手动粘贴授权码' : '无法自动回调？手动粘贴授权码',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
            if (_showManualCode) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualCodeCtrl,
                      decoration: const InputDecoration(
                        hintText: '粘贴 Google 返回的 code 参数',
                      ),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _busy ? null : _submitManualCode,
                    child: const Text('完成授权'),
                  ),
                ],
              ),
            ],
          ],
          const SizedBox(height: 8),
          const Text(
            '提示：在 Google Cloud Console 创建 Desktop App 类型 OAuth 客户端并启用 Google Drive API；Paste 仅申请 drive.file 最小权限，不会访问网盘中其它文件。',
            style: TextStyle(
              fontSize: 11.5,
              color: PasteColors.inkMuted,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalDirSection() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PasteColors.sidebar,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: PasteColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '同步目录（与 Google Drive 采用完全一致的 PasteLibrary 增量结构）',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: PasteColors.ink,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: PasteColors.border),
                  ),
                  child: Text(
                    _localDirPath?.isNotEmpty == true
                        ? _localDirPath!
                        : '尚未选择目录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: _localDirPath?.isNotEmpty == true
                          ? PasteColors.ink
                          : PasteColors.inkMuted,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _pickLocalDir,
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: const Text('选择目录…'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '可直接指向 Google Drive Desktop 挂载盘、rclone 挂载目录、Syncthing 或局域网 NAS，无需配置 OAuth 即可在多设备间无损同步。',
            style: TextStyle(
              fontSize: 11.5,
              color: PasteColors.inkMuted,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLastReportBar(SyncStatusModel st) {
    final rep = st.lastReport!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: PasteColors.toolbarBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: PasteColors.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.history_rounded,
            size: 15,
            color: PasteColors.inkMuted,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${vm.formatLastSyncSummary()} · 上传 ${rep.totalPushed} 项 / 拉取 ${rep.totalPulled} 项'
              '${rep.snapshotsCompacted > 0 ? ' · 压缩快照 ${rep.snapshotsCompacted}' : ''}',
              style: const TextStyle(fontSize: 12, color: PasteColors.inkMuted),
            ),
          ),
        ],
      ),
    );
  }
}
