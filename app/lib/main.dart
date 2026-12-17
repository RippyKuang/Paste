import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'data/repositories/canvas_repository.dart';
import 'data/repositories/library_repository.dart';
import 'data/services/clipboard_image_service.dart';
import 'data/services/paste_ffi_service.dart';
import 'domain/models/library_models.dart';
import 'ui/core/theme.dart';
import 'ui/features/canvas/view_models/canvas_view_model.dart';
import 'ui/features/canvas/views/spatial_canvas_screen.dart';
import 'ui/features/library/view_models/library_view_model.dart';
import 'ui/features/library/views/library_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();

  final supportDir = await getApplicationSupportDirectory();
  final vaultDir = p.join(supportDir.path, 'paste_vault');
  await Directory(vaultDir).create(recursive: true);

  final ffi = PasteFfiService.open(vaultDir);
  runApp(PasteApp(ffi: ffi));
}

class PasteApp extends StatefulWidget {
  const PasteApp({super.key, required this.ffi});

  final PasteFfiService ffi;

  @override
  State<PasteApp> createState() => _PasteAppState();
}

class _PasteAppState extends State<PasteApp> {
  late final LibraryRepository _libraryRepo;
  late final CanvasRepository _canvasRepo;
  late final ClipboardImageService _clipboardService;
  late final LibraryViewModel _libraryVm;

  /// Open paper tabs (Zotero 7 document tabs), kept alive in an IndexedStack.
  final List<CanvasViewModel> _openTabs = [];

  /// 0 = 我的文库, 1..N = _openTabs[index - 1].
  int _activeTabIndex = 0;

  @override
  void initState() {
    super.initState();
    _libraryRepo = LibraryRepository(ffi: widget.ffi);
    _canvasRepo = CanvasRepository(ffi: widget.ffi);
    _clipboardService = ClipboardImageService();
    _libraryVm = LibraryViewModel(repository: _libraryRepo)..initialize();
  }

  void _openCanvas(LiteratureItem item, {int? initialPage}) {
    final existingIdx = _openTabs.indexWhere((t) => t.item.id == item.id);
    if (existingIdx >= 0) {
      setState(() {
        _activeTabIndex = existingIdx + 1;
      });
      if (initialPage != null) {
        _openTabs[existingIdx].requestJumpToPage(initialPage);
      }
      return;
    }

    final pdfPath = _libraryVm.resolvePdfPath(item);
    final vm = CanvasViewModel(
      item: item,
      pdfPath: pdfPath,
      repository: _canvasRepo,
      clipboardService: _clipboardService,
      initialPage: initialPage,
    );
    setState(() {
      _openTabs.add(vm);
      _activeTabIndex = _openTabs.length;
    });
  }

  void _closeTab(int tabListIndex) {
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
    _libraryVm.initialize();
  }

  @override
  void dispose() {
    for (final tab in _openTabs) {
      tab.dispose();
    }
    _openTabs.clear();
    _libraryVm.dispose();
    widget.ffi.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Paste',
      debugShowCheckedModeBanner: false,
      theme: PasteTheme.light(),
      home: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
            if (_activeTabIndex > 0) {
              _closeTab(_activeTabIndex - 1);
            }
          },
        },
        child: Scaffold(
          backgroundColor: PasteColors.surface,
          body: Column(
            children: [
              _buildZoteroTabBar(),
              Expanded(
                child: IndexedStack(
                  index: _activeTabIndex,
                  children: [
                    LibraryScreen(
                      viewModel: _libraryVm,
                      onOpenCanvas: _openCanvas,
                    ),
                    for (var i = 0; i < _openTabs.length; i++)
                      SpatialCanvasScreen(
                        key: ValueKey(_openTabs[i].item.id),
                        viewModel: _openTabs[i],
                        onBackToLibrary: () =>
                            setState(() => _activeTabIndex = 0),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildZoteroTabBar() {
    return Container(
      height: 40,
      decoration: const BoxDecoration(
        color: PasteColors.tabBarBg,
        border: Border(bottom: BorderSide(color: PasteColors.border)),
      ),
      child: Row(
        children: [
          // Pinned Library Tab
          _ZoteroTopTab(
            icon: Icons.library_books_outlined,
            iconColor: PasteColors.accent,
            label: '我的文库',
            active: _activeTabIndex == 0,
            onTap: () => setState(() => _activeTabIndex = 0),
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
                  icon: tab.item.pdfSha256 != null
                      ? Icons.picture_as_pdf_rounded
                      : Icons.description_outlined,
                  iconColor: tab.item.pdfSha256 != null
                      ? PasteColors.pdfRed
                      : PasteColors.inkMuted,
                  label: tab.item.title,
                  maxWidth: 260,
                  active: _activeTabIndex == uiIdx,
                  onTap: () => setState(() => _activeTabIndex = uiIdx),
                  onClose: () => _closeTab(idx),
                );
              },
            ),
          ),
        ],
      ),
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
