// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'data/repositories/canvas_repository.dart';
import 'data/repositories/library_repository.dart';
import 'data/repositories/sync_repository.dart';
import 'data/services/android_platform_service.dart';
import 'data/services/browser_connector.dart';
import 'data/services/clipboard_image_service.dart';
import 'data/services/paste_ffi_service.dart';
import 'data/services/translation_service.dart';
import 'domain/models/library_models.dart';
import 'domain/models/sync_models.dart';
import 'ui/core/responsive.dart';
import 'ui/core/theme.dart';
import 'ui/features/canvas/view_models/canvas_view_model.dart';
import 'ui/features/canvas/views/spatial_canvas_screen.dart';
import 'ui/features/library/view_models/library_view_model.dart';
import 'ui/features/library/views/library_screen.dart';
import 'ui/features/library/widgets/connector_dialog.dart';
import 'ui/features/sync/view_models/sync_view_model.dart';
import 'ui/features/sync/views/sync_settings_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();

  final supportDir = await getApplicationSupportDirectory();
  final vaultDir = p.join(supportDir.path, 'paste_vault');
  await Directory(vaultDir).create(recursive: true);

  final ffi = PasteFfiService.open(vaultDir);
  await AndroidPlatformService.instance.loadFingerAction();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'ECDICT',
    ], await rootBundle.loadString('assets/dictionary/LICENSE'));
    for (final file in ['LICENSE', 'NOTICE']) {
      yield LicenseEntryWithLineBreaks([
        'typst-assets',
      ], await rootBundle.loadString('assets/licenses/typst-assets/$file'));
    }
  });
  final translator = TranslationService.open(
    File(p.join(supportDir.path, 'translation_mode')),
  );
  runApp(
    PasteApp(
      ffi: ffi,
      translator: translator,
      connectorFile: File(p.join(supportDir.path, 'browser_clients')),
    ),
  );
}

class PasteApp extends StatefulWidget {
  const PasteApp({
    super.key,
    required this.ffi,
    required this.translator,
    this.connectorFile,
  });
  final File? connectorFile;
  final PasteFfiService ffi;
  final TranslationService translator;

  @override
  State<PasteApp> createState() => _PasteAppState();
}

class _PasteAppState extends State<PasteApp> {
  late final LibraryRepository _libraryRepo;
  late final CanvasRepository _canvasRepo;
  late final SyncRepository _syncRepo;
  late final ClipboardImageService _clipboardService;
  late final LibraryViewModel _libraryVm;
  late final SyncViewModel _syncVm;
  BrowserConnector? _connector;

  /// Open paper tabs (Zotero 7 document tabs), kept alive in an IndexedStack.
  final List<CanvasViewModel> _openTabs = [];

  /// 0 = 我的文库, 1..N = _openTabs[index - 1].
  int _activeTabIndex = 0;

  @override
  void initState() {
    super.initState();
    _libraryRepo = LibraryRepository(ffi: widget.ffi);
    _canvasRepo = CanvasRepository(ffi: widget.ffi);
    _syncRepo = SyncRepository(ffi: widget.ffi);
    _clipboardService = ClipboardImageService();
    _libraryVm = LibraryViewModel(
      repository: _libraryRepo,
      onCatalogReloaded: _reconcileOpenTabs,
      onDemandFetchItem: (item) async {
        if (!_syncVm.isConfigured) return null;
        return _fetchItemOnDemand(item);
      },
    )..initialize();
    _syncVm = SyncViewModel(repository: _syncRepo)
      ..onRemoteChangesPulled = _handleRemoteChangesPulled
      ..initialize();
    if (!PasteBreakpoints.isMobileOs && widget.connectorFile != null) {
      _connector = BrowserConnector(
        repository: _libraryRepo,
        clientsFile: widget.connectorFile!,
        onChanged: _libraryVm.reloadSilently,
      )..initialize();
    }
  }

  void _reconcileOpenTabs(List<LiteratureItem> items) {
    if (!mounted || _openTabs.isEmpty) return;
    final byId = {for (final item in items) item.id: item};
    for (var i = _openTabs.length - 1; i >= 0; i--) {
      final tab = _openTabs[i];
      final item = byId[tab.item.id];
      if (item == null) {
        _closeTab(i, refresh: false);
      } else if (tab.item.title != item.title ||
          (tab.item.pdfSha256 == null && item.pdfSha256 != null)) {
        final path = tab.pdfPath ?? _libraryVm.resolvePdfPath(item);
        setState(() => tab.updateLibraryItem(item, path));
      }
    }
  }

  Future<void> _handleRemoteChangesPulled() async {
    await _libraryVm.reloadSilently();
    if (!mounted) return;
    for (final tab in List<CanvasViewModel>.from(_openTabs)) {
      unawaited(tab.reloadFromSync());
    }
  }

  Future<void> _openSyncSettings(BuildContext dialogContext) async {
    await showDialog<void>(
      context: dialogContext,
      builder: (_) => SyncSettingsDialog(viewModel: _syncVm),
    );
  }

  Future<String?> _fetchItemOnDemand(LiteratureItem item) async {
    await _syncRepo.fetchItemOnDemand(item.id);
    if (item.isStandaloneNote) return null;
    final refreshed = await _libraryRepo.getItem(item.id);
    return _libraryRepo.resolvePdfPath(refreshed?.pdfSha256 ?? item.pdfSha256);
  }

  void _openCanvas(LiteratureItem item, {int? initialPage}) {
    if (item.deleted) return;
    _libraryVm.recordRead(item.id);
    final existingIdx = _openTabs.indexWhere((t) => t.item.id == item.id);
    if (existingIdx >= 0) {
      setState(() {
        _activeTabIndex = existingIdx + 1;
      });
      _openTabs[existingIdx].reopenFromLibrary(pageIndex: initialPage);
      return;
    }

    final pdfPath = _libraryVm.resolvePdfPath(item);
    final fetchOnOpen =
        _syncVm.isConfigured &&
        (!item.isStandaloneNote ||
            _syncVm.status?.config.blobCachePolicy == BlobCachePolicy.onDemand);
    final vm = CanvasViewModel(
      item: item,
      pdfPath: pdfPath,
      repository: _canvasRepo,
      clipboardService: _clipboardService,
      translator: widget.translator,
      initialPage: initialPage,
      onDemandFetchItem: fetchOnOpen ? _fetchItemOnDemand : null,
    );
    setState(() {
      _openTabs.add(vm);
      _activeTabIndex = _openTabs.length;
    });
  }

  void _closeTab(int tabListIndex, {bool refresh = true}) {
    if (tabListIndex < 0 || tabListIndex >= _openTabs.length) return;
    final removed = _openTabs[tabListIndex];
    final removedUiIndex = tabListIndex + 1;
    setState(() {
      _openTabs.removeAt(tabListIndex);
      if (_activeTabIndex == removedUiIndex) {
        _activeTabIndex = removedUiIndex - 1;
      } else if (_activeTabIndex > removedUiIndex) {
        _activeTabIndex -= 1;
      }
    });
    removed.dispose();
    if (refresh) _libraryVm.initialize();
  }

  @override
  void dispose() {
    for (final tab in _openTabs) {
      tab.dispose();
    }
    _openTabs.clear();
    _connector?.dispose();
    _syncVm.dispose();
    _libraryVm.dispose();
    widget.translator.dispose();
    widget.ffi.dispose();
    super.dispose();
  }

  void _switchToLibraryTab() {
    if (Platform.isAndroid) {
      unawaited(
        AndroidPlatformService.instance.configureStylusOverlay(enabled: false),
      );
    }
    setState(() => _activeTabIndex = 0);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Paste',
      debugShowCheckedModeBanner: false,
      theme: PasteTheme.light(),
      home: Builder(
        builder: (innerContext) => PopScope(
          canPop: _activeTabIndex == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _activeTabIndex > 0) {
              final reader = _openTabs[_activeTabIndex - 1];
              if (reader.sidebarOpen) {
                reader.setSidebarOpen(false);
              } else {
                _switchToLibraryTab();
              }
            }
          },
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.keyW,
                control: true,
              ): () {
                if (_activeTabIndex > 0) {
                  _closeTab(_activeTabIndex - 1);
                }
              },
            },
            child: Scaffold(
              backgroundColor: PasteColors.surface,
              body: LayoutBuilder(
                builder: (context, constraints) {
                  final isCompact =
                      constraints.maxWidth < PasteBreakpoints.compactMax;
                  return Column(
                    children: [
                      if (!isCompact &&
                          (!Platform.isAndroid || _activeTabIndex == 0))
                        _buildZoteroTabBar(innerContext),
                      Expanded(
                        child: IndexedStack(
                          index: _activeTabIndex,
                          children: [
                            LibraryScreen(
                              viewModel: _libraryVm,
                              onOpenCanvas: _openCanvas,
                              onOpenConnector: _connector == null
                                  ? null
                                  : () => showConnectorDialog(
                                      innerContext,
                                      _connector!,
                                    ),
                              onOpenSyncSettings: () =>
                                  _openSyncSettings(innerContext),
                              mobileSyncAction: isCompact
                                  ? _CloudSyncTabButton(
                                      viewModel: _syncVm,
                                      onOpenSettings: () =>
                                          _openSyncSettings(innerContext),
                                    )
                                  : null,
                            ),
                            for (var i = 0; i < _openTabs.length; i++)
                              SpatialCanvasScreen(
                                key: ValueKey(_openTabs[i].item.id),
                                viewModel: _openTabs[i],
                                isActiveTab: _activeTabIndex == i + 1,
                                onBackToLibrary: _switchToLibraryTab,
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildZoteroTabBar(BuildContext innerContext) {
    return Container(
      decoration: const BoxDecoration(
        color: PasteColors.tabBarBg,
        border: Border(bottom: BorderSide(color: PasteColors.border)),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 40,
          child: Row(
            children: [
              // Pinned Library Tab
              _ZoteroTopTab(
                icon: Icons.library_books_outlined,
                iconColor: PasteColors.accent,
                label: '我的文库',
                active: _activeTabIndex == 0,
                onTap: _switchToLibraryTab,
              ),
              // Scrollable Opened Paper Tabs
              Expanded(
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _openTabs.length,
                  itemBuilder: (context, idx) {
                    final tab = _openTabs[idx];
                    final uiIdx = idx + 1;
                    return _ZoteroTopTab(
                      icon: tab.item.isStandaloneNote
                          ? Icons.edit_note_rounded
                          : tab.item.pdfSha256 != null
                          ? Icons.picture_as_pdf_rounded
                          : Icons.description_outlined,
                      iconColor: tab.item.pdfSha256 != null
                          ? PasteColors.pdfRed
                          : PasteColors.inkMuted,
                      label: tab.item.title,
                      maxWidth: 260,
                      active: _activeTabIndex == uiIdx,
                      onTap: () {
                        if (_activeTabIndex == uiIdx) return;
                        _libraryVm.recordRead(tab.item.id);
                        setState(() => _activeTabIndex = uiIdx);
                      },
                      onClose: () => _closeTab(idx),
                    );
                  },
                ),
              ),
              // Compact icon-only Cloud Sync trigger (top-right of tab bar)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _CloudSyncTabButton(
                  viewModel: _syncVm,
                  onOpenSettings: () => _openSyncSettings(innerContext),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CloudSyncTabButton extends StatelessWidget {
  const _CloudSyncTabButton({
    required this.viewModel,
    required this.onOpenSettings,
  });

  final SyncViewModel viewModel;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final st = viewModel.status;
        final configured = st?.isConfigured ?? false;
        final syncing = st?.isSyncing ?? false;
        final hasError =
            (st?.lastError != null && st!.lastError!.isNotEmpty) ||
            (viewModel.uiError != null && viewModel.uiError!.isNotEmpty);

        final Widget iconWidget;
        if (syncing) {
          iconWidget = const SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(
              strokeWidth: 1.9,
              color: PasteColors.accent,
            ),
          );
        } else if (hasError) {
          iconWidget = const Icon(
            Icons.cloud_sync_outlined,
            size: 18,
            color: PasteColors.crimson,
          );
        } else if (configured) {
          iconWidget = const Icon(
            Icons.cloud_done_outlined,
            size: 18,
            color: PasteColors.emerald,
          );
        } else {
          iconWidget = const Icon(
            Icons.cloud_off_outlined,
            size: 18,
            color: PasteColors.inkMuted,
          );
        }

        if (!configured) {
          return Tooltip(
            message: '云端同步（未配置）',
            child: SizedBox(
              width: 32,
              height: 32,
              child: IconButton(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                icon: iconWidget,
                onPressed: onOpenSettings,
              ),
            ),
          );
        }

        final modeLabel = st!.config.mode == SyncMode.googleDrive
            ? (st.gdriveEmail ?? 'Google Drive')
            : '本地云盘目录';

        return PopupMenuButton<String>(
          tooltip: '云端同步 · ${viewModel.formatLastSyncSummary()}',
          offset: const Offset(0, 34),
          onSelected: (v) {
            if (v == 'sync_now') viewModel.triggerSync();
            if (v == 'settings') onOpenSettings();
          },
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              enabled: false,
              height: 44,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    modeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: PasteColors.ink,
                    ),
                  ),
                  Text(
                    viewModel.formatLastSyncSummary(),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: hasError
                          ? PasteColors.crimson
                          : PasteColors.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
            const PopupMenuDivider(height: 6),
            PopupMenuItem<String>(
              value: 'sync_now',
              enabled: !syncing,
              height: 34,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sync_rounded, size: 16, color: PasteColors.ink),
                  SizedBox(width: 8),
                  Text('立即同步', style: TextStyle(fontSize: 13)),
                ],
              ),
            ),
            const PopupMenuItem<String>(
              value: 'settings',
              height: 34,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tune_rounded, size: 16, color: PasteColors.ink),
                  SizedBox(width: 8),
                  Text('云同步设置…', style: TextStyle(fontSize: 13)),
                ],
              ),
            ),
          ],
          child: SizedBox(
            width: 32,
            height: 32,
            child: Center(child: iconWidget),
          ),
        );
      },
    );
  }
}

class _ZoteroTopTab extends StatelessWidget {
  const _ZoteroTopTab({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.active,
    required this.onTap,
    this.onClose,
    this.maxWidth = 165,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onClose;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        if (onClose != null && (e.buttons & kMiddleMouseButton) != 0) {
          onClose!();
        }
      },
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          constraints: BoxConstraints(minWidth: 112, maxWidth: maxWidth),
          height: 37,
          margin: const EdgeInsets.only(top: 3, left: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? PasteColors.toolbarBg : PasteColors.tabInactive,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
            border: Border(
              top: BorderSide(
                color: active ? PasteColors.border : Colors.transparent,
              ),
              left: BorderSide(
                color: active ? PasteColors.border : Colors.transparent,
              ),
              right: BorderSide(
                color: active ? PasteColors.border : Colors.transparent,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: iconColor),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: PasteColors.ink,
                  ),
                ),
              ),
              if (onClose != null) ...[
                const SizedBox(width: 7),
                InkWell(
                  onTap: onClose,
                  borderRadius: BorderRadius.circular(10),
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(
                      Icons.close_rounded,
                      size: 15,
                      color: PasteColors.inkMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
