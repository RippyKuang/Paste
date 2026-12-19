import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../data/services/android_platform_service.dart';
import '../../../../domain/models/library_models.dart';
import '../../../core/licenses.dart';
import '../../../core/responsive.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';
import '../widgets/library_selection.dart';
import '../widgets/mobile_library_view.dart';
import '../widgets/reading_status.dart';
import '../widgets/related_graph.dart';
import '../widgets/related_items_pane.dart';

typedef _TableColumns = ({double creator, double date, double? venue});

/// Authentic Zotero 7 style 3-pane desktop library workbench:
/// - Resizable Left Pane: `我的文库` hierarchical tree + bottom resizable Tag Selector
/// - Center Pane: Zotero icon toolbar (Add/Import, Magic Wand DOI/arXiv, Attach PDF, right search box)
///   + high-density zebra-striped sortable data table (double-click opens paper tab, right-click context menu)
/// - Collapsible Right Pane: tabbed `信息 | 分类与标签 | 相关 | 关系图谱` item inspector
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.viewModel,
    required this.onOpenCanvas,
    this.onOpenSyncSettings,
    this.onOpenConnector,
    this.mobileSyncAction,
  });

  final LibraryViewModel viewModel;
  final void Function(LiteratureItem item, {int? initialPage}) onOpenCanvas;
  final VoidCallback? onOpenSyncSettings;
  final VoidCallback? onOpenConnector;
  final Widget? mobileSyncAction;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late final _searchCtrl = TextEditingController(text: vm.searchText);
  final _tagFilterCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _listFocus = FocusNode();

  final Set<String> _expandedColIds = {};
  bool _libraryTreeExpanded = true;

  // Resizable pane & column widths
  static const _itemIconsWidth = 40.0;
  static const _attachmentWidth = 34.0;
  static const _minTitleWidth = 88.0;
  static const _minCreatorWidth = 100.0;
  static const _minInspectorWidth = 270.0;
  static const _minListWidth = 380.0;
  double _leftPaneWidth = 256.0;
  double _tagPaneHeight = 185.0;
  double _rightPaneWidth = 340.0;
  double _creatorColWidth = 175.0;
  double _dateColWidth = 92.0;
  double _venueColWidth = 155.0;

  String? _hoveredItemId;
  bool _toggleOnClick = false;
  Timer? _doubleTapTimer;
  ({String id, TapUpDetails tap})? _lastRowTap;

  LibraryViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    vm.addListener(_onVmUpdate);
    _searchFocus.addListener(() => setState(() {}));
  }

  void _onVmUpdate() {
    if (vm.searchText != _searchCtrl.text) {
      _searchCtrl.value = TextEditingValue(
        text: vm.searchText,
        selection: TextSelection.collapsed(offset: vm.searchText.length),
      );
    }
    final msg = vm.statusMessage;
    if (msg != null && mounted) {
      vm.clearStatusMessage();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 13.5)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  @override
  void dispose() {
    vm.removeListener(_onVmUpdate);
    _doubleTapTimer?.cancel();
    _searchCtrl.dispose();
    _tagFilterCtrl.dispose();
    _searchFocus.dispose();
    _listFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final winClass = PasteBreakpoints.ofWidth(width);

        return ListenableBuilder(
          listenable: vm,
          builder: (context, _) {
            // Compact Phone / Narrow Split-Screen: card-based Mobile Library
            if (winClass == PasteWindowClass.compact) {
              return _withListInput(
                MobileLibraryView(
                  vm: vm,
                  onOpenConnector: widget.onOpenConnector,
                  searchController: _searchCtrl,
                  drawerContent: _buildLeftPane(),
                  onOpenCanvas: widget.onOpenCanvas,
                  onToggleSelection: _toggleIfModified,
                  onContextMenu: _onItemSecondaryTap,
                  selectionToolbar: vm.touchSelecting
                      ? _selectionToolbar()
                      : null,
                  onImportPdf: _pickAndImportPdf,
                  onAddByIdentifier: _showAddByIdentifierDialog,
                  onCreateBlank: vm.createBlankItem,
                  onImportBibtex: _showImportBibtexDialog,
                  onCreateNote: _showNoteDialog,
                  onRenameNote: _showNoteDialog,
                  onDelete: (item) => _confirmDelete([item]),
                  onAttachPdf: _pickAndAttachPdf,
                  syncAction: widget.mobileSyncAction,
                  onOpenSyncSettings: widget.onOpenSyncSettings,
                ),
              );
            }

            // Medium Tablet Portrait / Foldable: collapsible Collection Drawer + Table + End Inspector Drawer
            if (winClass == PasteWindowClass.medium) {
              return Scaffold(
                backgroundColor: PasteColors.surface,
                appBar: AppBar(
                  toolbarHeight: 44,
                  backgroundColor: PasteColors.toolbarBg,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  bottom: const PreferredSize(
                    preferredSize: Size.fromHeight(1),
                    child: Divider(height: 1, color: PasteColors.border),
                  ),
                  title: const Text('我的文库', style: TextStyle(fontSize: 15)),
                  actions: [
                    if (vm.selectedItem != null && !vm.touchSelecting)
                      Builder(
                        builder: (ctx) => IconButton(
                          tooltip: '条目详情与标签',
                          icon: const Icon(Icons.info_outline_rounded, size: 20),
                          onPressed: () => Scaffold.of(ctx).openEndDrawer(),
                        ),
                      ),
                  ],
                ),
                drawer: Drawer(
                  width: 280,
                  backgroundColor: PasteColors.sidebar,
                  child: SafeArea(child: _buildLeftPane()),
                ),
                endDrawer: vm.selectedItem == null || vm.touchSelecting
                    ? null
                    : Drawer(
                        width: 340,
                        backgroundColor: PasteColors.sidebar,
                        child: SafeArea(
                          child: _ZoteroItemInspector(
                            vm: vm,
                            onOpenCanvas: widget.onOpenCanvas,
                            onAttachPdf: _pickAndAttachPdf,
                          ),
                        ),
                      ),
                body: _buildCenterPane(width, allowVenue: false),
              );
            }

            // Expanded Desktop & Wide Landscape Tablet: Authentic Zotero 7 3-Pane Workbench
            // Keep the preferred width on window resize. Only an explicit
            // divider drag changes it, starting from the visible edge.
            final available = width - _leftPaneWidth - _VerticalSplitter.width;
            final maxInspector = math.max(
              _minInspectorWidth,
              available - _VerticalSplitter.width - _minListWidth,
            );
            final inspector = math.min(_rightPaneWidth, maxInspector);
            final listWidth = vm.showInspector
                ? available - _VerticalSplitter.width - inspector
                : available;

            return ColoredBox(
              color: PasteColors.surface,
              child: Row(
                children: [
                  // Left Pane (Collections Tree + Bottom Tag Selector)
                  SizedBox(
                    width: _leftPaneWidth,
                    child: ColoredBox(
                      color: PasteColors.sidebar,
                      child: _buildLeftPane(),
                    ),
                  ),
                  _VerticalSplitter(
                    onDrag: (dx) => setState(() {
                      _leftPaneWidth = (_leftPaneWidth + dx).clamp(190.0, 420.0);
                    }),
                  ),
                  // Center Pane (Zotero Toolbar + High-Density Zebra Table)
                  Expanded(child: _buildCenterPane(listWidth)),
                  // Collapsible Right Zotero Item Pane
                  if (vm.showInspector) ...[
                    _VerticalSplitter(
                      onDrag: (dx) => setState(() {
                        final current = math.min(_rightPaneWidth, maxInspector);
                        _rightPaneWidth = (current - dx).clamp(
                          _minInspectorWidth,
                          maxInspector,
                        );
                      }),
                    ),
                    SizedBox(
                      width: inspector,
                      child: ColoredBox(
                        color: PasteColors.sidebar,
                        child: _ZoteroItemInspector(
                          vm: vm,
                          onOpenCanvas: widget.onOpenCanvas,
                          onAttachPdf: _pickAndAttachPdf,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ===========================================================================
  // Left Pane: Zotero Tree + Bottom Resizable Tag Selector
  // ===========================================================================

  Widget _buildLeftPane() {
    return Column(
      children: [
        // Top mini toolbar (just like Zotero screenshot top-left)
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: const BoxDecoration(
            color: PasteColors.sidebar,
            border: Border(bottom: BorderSide(color: PasteColors.border)),
          ),
          child: Row(
            children: [
              _ZoteroIconButton(
                icon: Icons.create_new_folder_outlined,
                tooltip: '新建分类',
                onTap: () => _showCreateCollectionDialog(parentId: null),
              ),
              const Spacer(),
              _ZoteroIconButton(
                icon: Icons.bookmark_add_outlined,
                tooltip: '保存当前检索为智能分类',
                onTap: _showCreateSmartFilterDialog,
              ),
              _ZoteroIconButton(
                icon: Icons.refresh_rounded,
                tooltip: '刷新文库',
                onTap: vm.initialize,
              ),
            ],
          ),
        ),

        // Hierarchical Library Tree
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              // Root: 我的文库
              _ZoteroTreeRow(
                depth: 0,
                hasChildren: true,
                expanded: _libraryTreeExpanded,
                onToggleExpand: () => setState(
                  () => _libraryTreeExpanded = !_libraryTreeExpanded,
                ),
                icon: Icons.account_balance_outlined,
                iconColor: PasteColors.accent,
                label: '我的文库',
                bold: true,
                selected: vm.scope == LibraryScope.all,
                onTap: vm.setScopeAll,
                onContextMenu: _showRootContextMenu,
              ),
              if (_libraryTreeExpanded) ...[
                _ZoteroTreeRow(
                  depth: 1,
                  icon: Icons.schedule_rounded,
                  iconColor: PasteColors.inkMuted,
                  label: '最近阅读',
                  selected: vm.scope == LibraryScope.recent,
                  onTap: vm.setScopeRecent,
                ),
                _ZoteroTreeRow(
                  depth: 1,
                  icon: Icons.edit_note_rounded,
                  iconColor: PasteColors.accent,
                  label: '独立笔记',
                  selected: vm.scope == LibraryScope.notes,
                  onTap: vm.setScopeNotes,
                ),
                for (final node in vm.collectionTree)
                  _buildCollectionTreeBranch(node, 1),
                const SizedBox(height: 2),
                _ZoteroTreeRow(
                  depth: 1,
                  icon: Icons.star_outline_rounded,
                  iconColor: PasteColors.warmAmber,
                  label: '星标条目',
                  selected: vm.scope == LibraryScope.starred,
                  onTap: vm.setScopeStarred,
                ),
                _ZoteroTreeRow(
                  depth: 1,
                  icon: Icons.description_outlined,
                  iconColor: const Color(0xFFEA580C),
                  label: '未分类条目',
                  selected: vm.scope == LibraryScope.unfiled,
                  onTap: vm.setScopeUnfiled,
                ),
                _ZoteroTreeRow(
                  depth: 1,
                  icon: Icons.delete_outline_rounded,
                  iconColor: PasteColors.warmAmber,
                  label: vm.trashedItems.isEmpty
                      ? '回收站'
                      : '回收站 (${vm.trashedItems.length})',
                  selected: vm.scope == LibraryScope.trash,
                  onTap: vm.setScopeTrash,
                ),
                for (final sf in vm.smartFilters)
                  _ZoteroTreeRow(
                    depth: 1,
                    icon: Icons.manage_search_rounded,
                    iconColor: PasteColors.emerald,
                    label: sf.name,
                    selected:
                        vm.scope == LibraryScope.smartFilter &&
                        vm.activeSmartFilter?.id == sf.id,
                    onTap: () => vm.setScopeSmartFilter(sf),
                    onContextMenu: (pos) => _showSmartFilterContextMenu(pos, sf),
                  ),
              ],
            ],
          ),
        ),

        // Horizontal splitter between Collections Tree and Tag Selector
        _HorizontalSplitter(
          onDrag: (dy) => setState(() {
            _tagPaneHeight = (_tagPaneHeight - dy).clamp(90.0, 360.0);
          }),
        ),

        // Bottom Zotero Tag Selector
        SizedBox(
          height: _tagPaneHeight,
          child: Column(
            children: [
              Expanded(
                child: vm.filteredTags.isEmpty
                    ? Center(
                        child: Text(
                          vm.tags.isEmpty
                              ? '暂无标签'
                              : vm.tagFilterQuery.trim().isEmpty
                              ? '暂无使用中的标签'
                              : '无匹配标签',
                          style: const TextStyle(
                            fontSize: 13,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                      )
                    : LibraryTags(
                        vm: vm,
                        filterToken: (tag) => _ZoteroTagToken(
                          tag: tag,
                          selected: vm.selectedTagIds.contains(tag.id),
                          onTap: vm.isTagUsed(tag.id)
                              ? () => vm.toggleTagFilter(tag.id)
                              : null,
                          onSecondaryTap: (pos) =>
                              _showTagContextMenu(pos, tag),
                        ),
                      ),
              ),
              // Tag filter input bar at very bottom-left (just like Zotero screenshot)
              Container(
                height: 36,
                padding: const EdgeInsets.fromLTRB(6, 2, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tagFilterCtrl,
                        onChanged: vm.setTagFilterQuery,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          hintText: '筛选标签',
                          hintStyle: const TextStyle(
                            fontSize: 13,
                            color: PasteColors.inkMuted,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          suffixIcon: vm.selectedTagIds.isNotEmpty
                              ? IconButton(
                                  tooltip: '清除标签筛选',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 24,
                                    minHeight: 24,
                                  ),
                                  icon: const Icon(Icons.close, size: 15),
                                  onPressed: vm.clearTagFilters,
                                )
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    if (vm.hasUnusedTags)
                      _ZoteroIconButton(
                        icon: vm.showUnusedTags
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 17,
                        active: vm.showUnusedTags,
                        tooltip: vm.showUnusedTags ? '隐藏未使用的标签' : '显示未使用的标签',
                        onTap: () => vm.setShowUnusedTags(!vm.showUnusedTags),
                      ),
                    _ZoteroIconButton(
                      icon: Icons.add_rounded,
                      size: 19,
                      tooltip: '新建标签',
                      onTap: _showCreateTagDialog,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCollectionTreeBranch(CollectionTreeNode node, int depth) {
    final col = node.collection;
    final hasChildren = node.children.isNotEmpty;
    final expanded = _expandedColIds.contains(col.id);
    final selected =
        vm.scope == LibraryScope.collection && vm.activeCollectionId == col.id;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragTarget<String>(
          onAcceptWithDetails: (details) {
            final id = details.data;
            vm.setItemsCollection(
              vm.isItemSelected(id) ? vm.selectedItems.map((i) => i.id) : [id],
              col.id,
              true,
            );
          },
          builder: (context, candidates, _) {
            final isHover = candidates.isNotEmpty;
            return _ZoteroTreeRow(
              depth: depth,
              hasChildren: hasChildren,
              expanded: expanded,
              onToggleExpand: hasChildren
                  ? () => setState(() {
                      if (expanded) {
                        _expandedColIds.remove(col.id);
                      } else {
                        _expandedColIds.add(col.id);
                      }
                    })
                  : null,
              icon: Icons.folder_outlined,
              iconColor: PasteTheme.parseHexColor(
                col.color,
                fallback: PasteColors.folderBlue,
              ),
              label: col.name,
              selected: selected,
              dropHighlight: isHover,
              onTap: () => vm.setScopeCollection(col.id),
              onContextMenu: (pos) => _showCollectionContextMenu(pos, col),
            );
          },
        ),
        if (hasChildren && expanded)
          for (final child in node.children)
            _buildCollectionTreeBranch(child, depth + 1),
      ],
    );
  }

  // ===========================================================================
  // Center Pane: Zotero Toolbar + High-Density Zebra Data Table
  // ===========================================================================

  Widget _selectionToolbar() {
    final trash = vm.scope == LibraryScope.trash;
    final selected = vm.selectedItems;
    final starred = selected.every((i) => i.starred);
    return Row(
      children: [
        IconButton(
          tooltip: '退出多选',
          onPressed: () => vm.selectItem(null),
          icon: const Icon(Icons.close_rounded, size: 20),
        ),
        Expanded(
          child: Text(
            '已选 ${selected.length} 项',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, color: PasteColors.accent),
          ),
        ),
        IconButton(
          tooltip: '全选',
          onPressed: vm.selectAllVisible,
          icon: const Icon(Icons.select_all_rounded, size: 21),
        ),
        if (trash)
          IconButton(
            tooltip: '还原到文库',
            onPressed: () => vm.restoreItems(selected.map((i) => i.id)),
            icon: const Icon(Icons.restore_rounded, size: 21),
          )
        else
          PopupMenuButton<String>(
            tooltip: '批量操作',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (choice) {
              final ids = selected.map((i) => i.id);
              if (choice == 'show_pdf_in_folder') {
                vm.showPdfInFolder(selected.single);
              } else if (choice == 'collections') {
                _showAssignCollectionsDialog(selected);
              } else if (choice == 'star') {
                vm.setItemsStarred(ids, !starred);
              } else {
                vm.setItemsReadingStatus(ids, ReadingStatus.fromWire(choice));
              }
            },
            itemBuilder: (_) => [
              if (selected.singleOrNull?.hasPdfAttachment == true)
                const PopupMenuItem(
                  value: 'show_pdf_in_folder',
                  child: Text('打开文件目录'),
                ),
              const PopupMenuItem(value: 'collections', child: Text('归入分类…')),
              PopupMenuItem(
                value: 'star',
                child: Text(starred ? '取消星标' : '添加星标'),
              ),
              if (selected.every((item) => !item.isStandaloneNote))
                for (final status in ReadingStatus.values)
                  PopupMenuItem(
                    value: status.wireValue,
                    child: ReadingStatusLabel(status),
                  ),
            ],
          ),
        IconButton(
          tooltip: trash ? '彻底删除' : '移入回收站',
          onPressed: () => _confirmDelete(selected),
          icon: Icon(
            trash
                ? Icons.delete_forever_outlined
                : Icons.delete_outline_rounded,
            size: 21,
            color: PasteColors.crimson,
          ),
        ),
      ],
    );
  }

  Widget _buildCenterPane(double width, {bool allowVenue = true}) {
    // Reserve title space even when the inspector takes most of the window.
    // Keep user-sized columns intact for when the list grows again.
    final budget = width - _itemIconsWidth - _attachmentWidth -
        2 * _ColumnResizeDivider.width - _minTitleWidth;
    final date = math.min(_dateColWidth, budget - _minCreatorWidth);
    final creator = math.min(_creatorColWidth, budget - date);
    final showVenue = allowVenue &&
        width > 740 &&
        budget >= creator + date + _venueColWidth + _ColumnResizeDivider.width;
    final columns = (
      creator: creator,
      date: date,
      venue: showVenue ? _venueColWidth : null,
    );
    final selected = vm.selectedItem;
    final count = vm.selectedCount;
    final trash = vm.scope == LibraryScope.trash;
    return Column(
      children: [
        // Zotero 42px Toolbar
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: const BoxDecoration(
            color: PasteColors.toolbarBg,
            border: Border(bottom: BorderSide(color: PasteColors.border)),
          ),
          child: vm.touchSelecting ? _selectionToolbar() : Row(
            children: [
              // [📄+ ▾] Add / Import Menu
              PopupMenuButton<String>(
                tooltip: '新建 / 导入条目',
                offset: const Offset(0, 36),
                onSelected: (v) {
                  if (v == 'pdf') _pickAndImportPdf();
                  if (v == 'note') _showNoteDialog();
                  if (v == 'blank') vm.createBlankItem();
                  if (v == 'bib_in') _showImportBibtexDialog();
                  if (v == 'zotero_sync') vm.syncZotero();
                  if (v == 'zotero') _pickAndImportZotero();
                  if (v == 'bib_out') _showExportBibtexDialog();
                  if (v == 'cloud_sync') widget.onOpenSyncSettings?.call();
                  if (v == 'connector') widget.onOpenConnector?.call();
                  if (v == 'licenses') showPasteLicenses(context);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'pdf',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.picture_as_pdf_outlined,
                      label: '导入本地 PDF 文件…',
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'note',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.edit_note_rounded,
                      label: '新建独立笔记',
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'blank',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.note_add_outlined,
                      label: '新建空白文献条目',
                    ),
                  ),
                  const PopupMenuDivider(height: 8),
                  const PopupMenuItem(
                    value: 'bib_in',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.code_rounded,
                      label: '导入 BibTeX…',
                    ),
                  ),
                  if (vm.detectedZoteroDir != null)
                    const PopupMenuItem(
                      value: 'zotero_sync',
                      height: 36,
                      child: _MenuRow(
                        icon: Icons.sync_rounded,
                        label: '同步已检测的 Zotero 文库',
                      ),
                    ),
                  const PopupMenuItem(
                    value: 'zotero',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.move_to_inbox_outlined,
                      label: '选择本地 Zotero 目录导入…',
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'bib_out',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.ios_share_outlined,
                      label: '导出整库 BibTeX…',
                    ),
                  ),
                  if (widget.onOpenConnector != null)
                    const PopupMenuItem(
                      value: 'connector',
                      height: 36,
                      child: _MenuRow(
                        icon: Icons.extension_outlined,
                        label: '浏览器扩展…',
                      ),
                    ),
                  if (widget.onOpenSyncSettings != null) ...[
                    const PopupMenuDivider(height: 8),
                    const PopupMenuItem(
                      value: 'cloud_sync',
                      height: 36,
                      child: _MenuRow(
                        icon: Icons.cloud_sync_outlined,
                        label: '云同步设置…',
                      ),
                    ),
                  ],
                  const PopupMenuItem(
                    value: 'licenses',
                    height: 36,
                    child: _MenuRow(
                      icon: Icons.info_outline_rounded,
                      label: '开源许可…',
                    ),
                  ),
                ],
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.note_add_outlined,
                        size: 20,
                        color: PasteColors.ink,
                      ),
                      Icon(
                        Icons.arrow_drop_down,
                        size: 17,
                        color: PasteColors.inkMuted,
                      ),
                    ],
                  ),
                ),
              ),
              // [🪄] Add Item by Identifier (DOI / arXiv / BibTeX)
              _ZoteroIconButton(
                icon: Icons.auto_fix_high_outlined,
                tooltip: '通过标识符添加条目（DOI / arXiv ID / BibTeX）',
                onTap: _showAddByIdentifierDialog,
              ),
              if (count > 1)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '已选 $count 项',
                    style: const TextStyle(
                      fontSize: 13,
                      color: PasteColors.accent,
                    ),
                  ),
                ),
              if (count <= 1 && !trash && selected?.isStandaloneNote != true)
                _ZoteroIconButton(
                  icon: Icons.attach_file_rounded,
                  tooltip: '为当前选中条目关联本地 PDF',
                  onTap: selected == null
                      ? null
                      : () => _pickAndAttachPdf(selected),
                ),
              if (!trash && selected != null && selected.isStandaloneNote)
                _ZoteroIconButton(
                  icon: Icons.drive_file_rename_outline_rounded,
                  tooltip: '重命名笔记',
                  onTap: () => _showNoteDialog(selected),
                ),
              if (selected != null && !trash)
                _ZoteroIconButton(
                  icon: Icons.open_in_new_rounded,
                  tooltip: selected.isStandaloneNote
                      ? '打开笔记'
                      : '在新标签页打开精读画布（或双击条目）',
                  onTap: () => widget.onOpenCanvas(selected),
                ),
              if (trash)
                _ZoteroIconButton(
                  icon: Icons.restore_rounded,
                  tooltip: '还原到文库',
                  onTap: count == 0
                      ? null
                      : () =>
                            vm.restoreItems(vm.selectedItems.map((i) => i.id)),
                ),
              _ZoteroIconButton(
                icon: trash
                    ? Icons.delete_forever_outlined
                    : Icons.delete_outline_rounded,
                tooltip: trash ? '彻底删除' : '移入回收站',
                onTap: count == 0
                    ? null
                    : () => _confirmDelete(vm.selectedItems),
              ),
              const SizedBox(width: 8),
              // Right-aligned Zotero Search Box (matching orange/blue focus style in screenshot)
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: 300,
                    height: 32,
                    child: TextField(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      onChanged: vm.setSearchText,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: PasteColors.ink,
                      ),
                      decoration: InputDecoration(
                        hintText: '搜索文献、笔记或阅读状态',
                        hintStyle: const TextStyle(
                          fontSize: 13.5,
                          color: PasteColors.inkMuted,
                        ),
                        prefixIcon: ReadingStatusSearchMenu(vm),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 42,
                          maxHeight: 28,
                        ),
                        suffixIcon: vm.searchText.isNotEmpty
                            ? InkWell(
                                onTap: () => vm.setSearchText(''),
                                child: const Icon(Icons.close, size: 16),
                              )
                            : null,
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 28,
                          maxHeight: 28,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 0,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(5),
                          borderSide: const BorderSide(
                            color: PasteColors.border,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(5),
                          borderSide: const BorderSide(
                            color: PasteColors.searchFocus,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // Toggle Right Inspector Pane [◨]
              _ZoteroIconButton(
                icon: vm.showInspector
                    ? Icons.view_sidebar_rounded
                    : Icons.view_sidebar_outlined,
                active: vm.showInspector,
                tooltip: vm.showInspector ? '隐藏右侧条目详情栏' : '显示右侧条目详情栏',
                onTap: vm.toggleInspector,
              ),
            ],
          ),
        ),
        if (vm.isLoading || vm.isSyncingZotero)
          const LinearProgressIndicator(minHeight: 2),

        // Sticky Table Column Header (28px, Zotero-style sortable)
        _buildTableHeader(columns),

        // High-Density Zebra Data Table Body
        Expanded(
          child: _withListInput(
            vm.items.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
                    itemCount: vm.items.length,
                    itemBuilder: (context, index) {
                      final item = vm.items[index];
                      final isSelected = vm.isItemSelected(item.id);
                      final isHovered = _hoveredItemId == item.id;
                      final hits = vm.searchHitsByItem[item.id] ?? const [];
                      return _buildTableRow(
                        item: item,
                        index: index,
                        isSelected: isSelected,
                        isHovered: isHovered,
                        columns: columns,
                        searchHits: hits,
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _withListInput(Widget list) {
    return PopScope(
      canPop: !vm.touchSelecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && vm.touchSelecting) vm.selectItem(null);
      },
      child: Focus(
        focusNode: _listFocus,
        onKeyEvent: (node, event) {
          if (!node.hasPrimaryFocus ||
              vm.selectedCount == 0 ||
              event is! KeyDownEvent) {
            return KeyEventResult.ignored;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape) {
            _lastRowTap = null;
            vm.selectItem(null);
          } else if (event.logicalKey == LogicalKeyboardKey.delete) {
            _confirmDelete(vm.selectedItems);
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: Listener(
          onPointerDown: (event) {
            // The modifier can be released before the tap wins the gesture arena.
            final keyboard = HardwareKeyboard.instance;
            _toggleOnClick =
                event.buttons == kPrimaryButton &&
                (keyboard.isControlPressed || keyboard.isMetaPressed);
            if (_toggleOnClick || event.buttons != kPrimaryButton) {
              _lastRowTap = null;
            }
          },
          child: list,
        ),
      ),
    );
  }

  bool _toggleIfModified(LiteratureItem item) {
    if (!_toggleOnClick && !vm.touchSelecting) return false;
    _toggleOnClick = false;
    _lastRowTap = null;
    _listFocus.requestFocus();
    vm.selectItem(item.id, toggle: true);
    return true;
  }

  // Select on the first click without waiting for Flutter's double-tap timeout.
  void _onRowTap(LiteratureItem item, TapUpDetails tap) {
    if (_toggleIfModified(item)) return;
    _listFocus.requestFocus();
    final last = _lastRowTap;
    _lastRowTap = null;
    _doubleTapTimer?.cancel();
    if (last != null &&
        last.id == item.id &&
        last.tap.kind == tap.kind &&
        (last.tap.globalPosition - tap.globalPosition).distance <=
            kDoubleTapSlop) {
      if (!item.deleted) widget.onOpenCanvas(item);
    } else {
      vm.selectItem(item.id);
      _lastRowTap = (id: item.id, tap: tap);
      _doubleTapTimer = Timer(kDoubleTapTimeout, () => _lastRowTap = null);
    }
  }

  Widget _buildTableHeader(_TableColumns columns) {
    return Container(
      height: 33,
      decoration: const BoxDecoration(
        color: Color(0xFFFAFAFB),
        border: Border(bottom: BorderSide(color: PasteColors.border)),
      ),
      child: Row(
        children: [
          const SizedBox(width: _itemIconsWidth),
          Expanded(
            child: _SortHeaderCell(
              label: '标题',
              field: LibrarySortField.title,
              activeField: vm.sortField,
              ascending: vm.sortAscending,
              onTap: () => vm.setSort(LibrarySortField.title),
            ),
          ),
          _ColumnResizeDivider(
            onDrag: (dx) => setState(() {
              _creatorColWidth = (columns.creator - dx).clamp(_minCreatorWidth, 340.0);
            }),
          ),
          SizedBox(
            width: columns.creator,
            child: _SortHeaderCell(
              label: '创建者',
              field: LibrarySortField.creator,
              activeField: vm.sortField,
              ascending: vm.sortAscending,
              onTap: () => vm.setSort(LibrarySortField.creator),
            ),
          ),
          _ColumnResizeDivider(
            onDrag: (dx) => setState(() {
              _dateColWidth = (columns.date - dx).clamp(68.0, 150.0);
            }),
          ),
          SizedBox(
            width: columns.date,
            child: _SortHeaderCell(
              label: '日期',
              field: LibrarySortField.year,
              activeField: vm.sortField,
              ascending: vm.sortAscending,
              onTap: () => vm.setSort(LibrarySortField.year),
            ),
          ),
          if (columns.venue case final venueWidth?) ...[
            _ColumnResizeDivider(
              onDrag: (dx) => setState(() {
                _venueColWidth = (_venueColWidth - dx).clamp(90.0, 280.0);
              }),
            ),
            SizedBox(
              width: venueWidth,
              child: _SortHeaderCell(
                label: '出版物',
                field: LibrarySortField.venue,
                activeField: vm.sortField,
                ascending: vm.sortAscending,
                onTap: () => vm.setSort(LibrarySortField.venue),
              ),
            ),
          ],
          const SizedBox(
            width: _attachmentWidth,
            child: Center(
              child: Icon(
                Icons.attach_file_rounded,
                size: 15,
                color: PasteColors.inkMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTableRow({
    required LiteratureItem item,
    required int index,
    required bool isSelected,
    required bool isHovered,
    required _TableColumns columns,
    required List<SearchHit> searchHits,
  }) {
    final bgColor = isSelected
        ? PasteColors.rowSelected
        : isHovered
        ? PasteColors.rowHover
        : index.isOdd
        ? PasteColors.zebraOdd
        : PasteColors.surface;

    final rowContent = MouseRegion(
      onEnter: (_) => setState(() => _hoveredItemId = item.id),
      onExit: (_) {
        if (_hoveredItemId == item.id) setState(() => _hoveredItemId = null);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (tap) => _onRowTap(item, tap),
        onLongPress:
            item.deleted && Theme.of(context).platform == TargetPlatform.android
            ? () => vm.beginTouchSelection(item.id)
            : null,
        onSecondaryTapUp: (details) =>
            _onItemSecondaryTap(item, details.globalPosition),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 35,
              color: bgColor,
              child: Row(
                children: [
                  SizedBox(
                    width: _itemIconsWidth,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 18,
                          child: item.starred
                              ? const Icon(
                                  Icons.star_rounded,
                                  size: 14,
                                  color: PasteColors.warmAmber,
                                )
                              : null,
                        ),
                        if (item.isStandaloneNote)
                          const Icon(
                            Icons.edit_note_rounded,
                            size: 17,
                            color: PasteColors.inkMuted,
                          )
                        else
                          ReadingStatusIcon(item.readingStatus, showTooltip: true),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: isSelected
                              ? FontWeight.w500
                              : FontWeight.w400,
                          color: PasteColors.ink,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: columns.creator,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        item.zoteroCreatorDisplay,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: PasteColors.ink,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: columns.date,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        item.year?.toString() ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: PasteColors.ink,
                        ),
                      ),
                    ),
                  ),
                  if (columns.venue case final venueWidth?)
                    SizedBox(
                      width: venueWidth,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          item.venue,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                      ),
                    ),
                  SizedBox(
                    width: _attachmentWidth,
                    child: Center(
                      child: vm.touchSelecting
                          ? SelectionCircle(
                              isSelected,
                              key: ValueKey('select-${item.id}'),
                            )
                          : item.pdfSha256 != null
                          ? InkWell(
                              onTap: () {
                                if (_toggleIfModified(item)) return;
                                if (vm.scope != LibraryScope.trash) {
                                  widget.onOpenCanvas(item);
                                }
                              },
                              child: const Tooltip(
                                message: '双击打开 PDF 与精读画布',
                                child: Icon(
                                  Icons.picture_as_pdf_rounded,
                                  size: 16.5,
                                  color: PasteColors.pdfRed,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
            // Compact FTS5 search hit sub-rows (jump directly to matched note/PDF page)
            for (final hit in searchHits.where((h) => h.source != 'library').take(2))
              InkWell(
                onTap: () {
                  if (_toggleIfModified(item)) return;
                  widget.onOpenCanvas(item, initialPage: hit.pageIndex);
                },
                child: Container(
                  height: 27,
                  color: const Color(0xFFFFFBEB),
                  padding: const EdgeInsets.only(
                    left: _itemIconsWidth + 6,
                    right: 12,
                  ),
                  child: Row(
                    children: [
                      Text(
                        hit.source == 'note'
                            ? '笔记 P.${(hit.pageIndex ?? 0) + 1}'
                            : 'PDF P.${(hit.pageIndex ?? 0) + 1}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: PasteColors.warmAmber,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          hit.snippet,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: PasteColors.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (item.deleted) return rowContent;
    // Drag onto any left-sidebar collection folder to add logical membership
    final feedback = Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(4),
      color: PasteColors.accent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Text(
          isSelected && vm.selectedCount > 1
              ? '${vm.selectedCount} 个条目'
              : item.title.length > 34
              ? '${item.title.substring(0, 34)}…'
              : item.title,
          style: const TextStyle(color: Colors.white, fontSize: 13.5),
        ),
      ),
    );
    if (Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS) {
      return LongPressDraggable<String>(
        data: item.id,
        onDragStarted: () {
          _lastRowTap = null;
          vm.beginTouchSelection(item.id);
        },
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        child: rowContent,
      );
    }
    return Draggable<String>(
      data: item.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      child: rowContent,
    );
  }

  Widget _buildEmptyState() {
    final isTrash = vm.scope == LibraryScope.trash;
    if (vm.emptySearchMessage case final message?) {
      return Center(
        child: Text(
          message,
          style: const TextStyle(color: PasteColors.inkMuted),
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isTrash ? Icons.delete_outline_rounded : Icons.library_books_outlined,
            size: 36,
            color: const Color(0xFFCBD5E1),
          ),
          const SizedBox(height: 10),
          Text(
            isTrash ? '回收站为空' : '当前视图暂无条目',
            style: const TextStyle(fontSize: 15, color: PasteColors.inkMuted),
          ),
          if (!isTrash) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _pickAndImportPdf,
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('导入本地 PDF', style: TextStyle(fontSize: 13.5)),
                ),
                OutlinedButton.icon(
                  onPressed: _showAddByIdentifierDialog,
                  icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                  label: const Text('通过 DOI / arXiv 添加', style: TextStyle(fontSize: 13.5)),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    if (vm.detectedZoteroDir != null) {
                      vm.syncZotero();
                    } else {
                      _pickAndImportZotero();
                    }
                  },
                  icon: const Icon(Icons.sync_rounded, size: 18),
                  label: Text(
                    vm.detectedZoteroDir != null ? '同步本地 Zotero' : '选择 Zotero 目录',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _showNoteDialog,
                  icon: const Icon(Icons.edit_note_rounded, size: 18),
                  label: const Text('新建独立笔记', style: TextStyle(fontSize: 13.5)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ===========================================================================
  // Context Menus & Dialogs
  // ===========================================================================

  Future<String?> _showTreeMenu(
    Offset pos,
    List<(String, String)> actions, {
    String? folderColor,
  }) {
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final android = Theme.of(context).platform == TargetPlatform.android;
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromSize(
        overlay.globalToLocal(pos) & Size.zero,
        overlay.size,
      ),
      items: [
        if (folderColor != null) ...[
          _FolderColors(folderColor, height: android ? 48 : 36),
          const PopupMenuDivider(height: 6),
        ],
        for (final (action, label) in actions) ...[
          if (action == 'delete') const PopupMenuDivider(height: 6),
          PopupMenuItem(
            value: action,
            height: android ? 48 : 34,
            child: Text(
              label,
              style: TextStyle(
                fontSize: android ? 15 : 13.5,
                color: action == 'delete'
                    ? PasteColors.crimson
                    : PasteColors.ink,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _showRootContextMenu(Offset pos) async {
    final action = await _showTreeMenu(pos, const [
      ('new_col', '新建分类…'),
      ('note', '新建独立笔记'),
      ('import_pdf', '导入 PDF…'),
      ('zotero', '选择 Zotero 目录…'),
      ('export_bib', '导出 BibTeX…'),
    ]);
    if (!mounted) return;
    if (action == 'new_col') await _showCreateCollectionDialog(parentId: null);
    if (action == 'note') await _showNoteDialog();
    if (action == 'import_pdf') await _pickAndImportPdf();
    if (action == 'zotero') await _pickAndImportZotero();
    if (action == 'export_bib') await _showExportBibtexDialog();
  }

  Future<void> _showCollectionContextMenu(
    Offset pos,
    CollectionModel col,
  ) async {
    final action = await _showTreeMenu(pos, [
      ('sub', '新建子分类…'),
      ('rename', '重命名分类…'),
      if (col.parentId != null) ('to_root', '移至顶层'),
      ('delete', '删除分类'),
    ], folderColor: col.color);
    if (!mounted) return;
    if (action == 'sub') {
      await _showCreateCollectionDialog(parentId: col.id);
    } else if (action == 'rename') {
      final name = await _promptRename('重命名分类', col.name);
      if (mounted && name != null) await vm.renameCollection(col.id, name);
    } else if (action != null && _FolderColors.choices.containsKey(action)) {
      await vm.setCollectionColor(col.id, action);
    } else if (action == 'to_root') {
      await vm.moveCollection(col.id, null);
    } else if (action == 'delete') {
      final hasChildren = vm.flattenCollections().any(
        (c) => c.parentId == col.id,
      );
      if (await _confirmTreeDeletion(
            '分类',
            col.name,
            hasChildren: hasChildren,
          ) &&
          mounted) {
        await vm.deleteCollection(col.id);
      }
    }
  }

  Future<void> _showSmartFilterContextMenu(
    Offset pos,
    SmartFilterModel sf,
  ) async {
    final action = await _showTreeMenu(pos, const [
      ('rename', '重命名智能检索…'),
      ('delete', '删除智能检索'),
    ]);
    if (!mounted) return;
    if (action == 'rename') {
      final name = await _promptRename('重命名智能检索', sf.name);
      if (mounted && name != null) await vm.renameSmartFilter(sf.id, name);
    } else if (action == 'delete') {
      if (await _confirmTreeDeletion('智能检索', sf.name) && mounted) {
        await vm.deleteSmartFilter(sf.id);
      }
    }
  }

  Future<bool> _confirmTreeDeletion(
    String type,
    String name, {
    bool hasChildren = false,
  }) async {
    if (Theme.of(context).platform != TargetPlatform.android) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('删除$type「$name」？', style: const TextStyle(fontSize: 17)),
        content: Text(
          hasChildren ? '所有子分类也会一起删除，论文和独立笔记都会保留。' : '论文和独立笔记都会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: PasteColors.crimson),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _showTagContextMenu(Offset pos, TagModel tag) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx + 1, pos.dy + 1),
      items: const [
        PopupMenuItem(
          value: 'delete',
          height: 34,
          child: Text('删除标签', style: TextStyle(fontSize: 13.5, color: PasteColors.crimson)),
        ),
      ],
    );
    if (action == 'delete') await vm.deleteTag(tag.id);
  }

  void _onItemSecondaryTap(LiteratureItem item, Offset position) {
    _listFocus.requestFocus();
    if (!vm.isItemSelected(item.id)) vm.selectItem(item.id);
    _showItemContextMenu(position, vm.selectedItems);
  }

  Future<void> _showItemContextMenu(
    Offset pos,
    List<LiteratureItem> items,
  ) async {
    if (items.isEmpty) return;
    final ids = items.map((i) => i.id);
    if (items.first.deleted) {
      final action = await showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx + 1, pos.dy + 1),
        items: const [
          PopupMenuItem(value: 'restore', height: 34, child: Text('还原到文库', style: TextStyle(fontSize: 13.5))),
          PopupMenuItem(
            value: 'purge',
            height: 34,
            child: Text('彻底删除', style: TextStyle(fontSize: 13.5, color: PasteColors.crimson)),
          ),
        ],
      );
      if (action == 'restore') await vm.restoreItems(ids);
      if (action == 'purge' && mounted) await _confirmDelete(items);
      return;
    }

    final allStarred = items.every((item) => item.starred);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx + 1, pos.dy + 1),
      items: [
        if (items.length == 1) ...[
          const PopupMenuItem(
            value: 'open',
            height: 34,
            child: Text('在标签页中打开', style: TextStyle(fontSize: 13.5)),
          ),
          if (items.single.hasPdfAttachment)
            const PopupMenuItem(
              value: 'show_pdf_in_folder',
              height: 34,
              child: Text('打开文件目录', style: TextStyle(fontSize: 13.5)),
            ),
          const PopupMenuItem(
            value: 'inspect',
            height: 34,
            child: Text('查看/编辑条目详情', style: TextStyle(fontSize: 13.5)),
          ),
          if (items.single.isStandaloneNote)
            const PopupMenuItem(
              value: 'rename_note',
              height: 34,
              child: Text('重命名笔记'),
            )
          else ...[
            if (items.single.pdfSha256 != null ||
                items.single.arxivId != null ||
                items.single.doi != null)
              PopupMenuItem(
                value: 'metadata',
                enabled: !vm.retrieving(items.single.id),
                height: 34,
                child: const Text('重新检索元数据', style: TextStyle(fontSize: 13.5)),
              ),
            const PopupMenuItem(
              value: 'attach_pdf',
              height: 34,
              child: Text('关联本地 PDF 附件…', style: TextStyle(fontSize: 13.5)),
            ),
          ],
        ],
        const PopupMenuItem(
          value: 'collections',
          height: 34,
          child: Text('归入分类（多归属）…', style: TextStyle(fontSize: 13.5)),
        ),
        const PopupMenuDivider(height: 6),
        PopupMenuItem(
          value: 'star',
          height: 34,
          child: Text(
            allStarred ? '取消星标' : '添加星标',
            style: const TextStyle(fontSize: 13.5),
          ),
        ),
        if (!items.any((item) => item.isStandaloneNote))
          for (final st in ReadingStatus.values)
            PopupMenuItem(
              value: 'status:${st.name}',
              height: 32,
              child: Row(
                children: [
                  ReadingStatusLabel(st),
                  const Spacer(),
                  if (items.every((i) => i.readingStatus == st))
                    const Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: PasteColors.accent,
                    ),
                ],
              ),
            ),
        const PopupMenuDivider(height: 6),
        const PopupMenuItem(
          value: 'delete',
          height: 34,
          child: Text('移入回收站', style: TextStyle(fontSize: 13.5, color: PasteColors.crimson)),
        ),
      ],
    );
    if (action == null || !mounted) return;
    if (action == 'open') {
      widget.onOpenCanvas(items.single);
    } else if (action == 'show_pdf_in_folder') {
      await vm.showPdfInFolder(items.single);
    } else if (action == 'inspect') {
      vm.toggleInspector(true);
    } else if (action == 'attach_pdf') {
      await _pickAndAttachPdf(items.single);
    } else if (action == 'metadata') {
      await vm.retrieveMetadata(items.single.id);
    } else if (action == 'rename_note') {
      await _showNoteDialog(items.single);
    } else if (action == 'collections') {
      await _showAssignCollectionsDialog(items);
    } else if (action == 'star') {
      await vm.setItemsStarred(ids, !allStarred);
    } else if (action.startsWith('status:')) {
      final st = ReadingStatus.fromWire(action.substring('status:'.length));
      await vm.setItemsReadingStatus(ids, st);
    } else if (action == 'delete') {
      await _confirmDelete(items);
    }
  }

  Future<void> _showAssignCollectionsDialog(List<LiteratureItem> items) async {
    final allCols = vm.flattenCollections();
    final membership = <String, bool?>{};
    for (final c in allCols) {
      final count = items
          .where((item) => item.collectionIds.contains(c.id))
          .length;
      // A mixed checkbox adds the missing memberships on the first click.
      membership[c.id] = count == 0 || count == items.length ? count > 0 : null;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('归入分类（支持一文多归属）', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 340,
            height: 280,
            child: allCols.isEmpty
                ? const Center(child: Text('请先在左侧新建分类'))
                : ListView(
                    children: [
                      for (final c in allCols)
                        CheckboxListTile(
                          dense: true,
                          tristate: membership[c.id] == null,
                          value: membership[c.id],
                          title: Text(c.name, style: const TextStyle(fontSize: 13)),
                          onChanged: (_) async {
                            final member = membership[c.id] != true;
                            setS(() => membership[c.id] = member);
                            await vm.setItemsCollection(
                              items.map((i) => i.id),
                              c.id,
                              member,
                            );
                          },
                        ),
                    ],
                  ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('完成'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAddByIdentifierDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('通过标识符添加条目', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '输入 DOI、arXiv ID（如 2011.13456）或粘贴 BibTeX 片段，按回车自动拉取元数据：',
                style: TextStyle(fontSize: 13.5, color: PasteColors.inkMuted),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLines: 3,
                minLines: 1,
                decoration: const InputDecoration(
                  hintText: '10.48550/arXiv.1706.03762 或 2011.13456',
                ),
                onSubmitted: (_) => Navigator.pop(ctx, true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('抓取并添加'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await vm.createByIdentifier(ctrl.text.trim());
    }
  }

  Future<void> _showNoteDialog([LiteratureItem? existing]) async {
    var title = existing?.title ?? '';
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? '新建独立笔记' : '重命名笔记'),
        content: SizedBox(
          width: 360,
          child: TextFormField(
            initialValue: title,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: '笔记标题',
              hintText: '未命名笔记',
            ),
            onChanged: (text) => title = text,
            onFieldSubmitted: (text) => Navigator.pop(ctx, text.trim()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, title.trim()),
            child: Text(existing == null ? '创建' : '保存'),
          ),
        ],
      ),
    );
    if (!mounted || name == null) return;
    try {
      if (existing != null) {
        if (name.isNotEmpty && name != existing.title) {
          await vm.saveItem(existing.copyWith(title: name));
        }
        return;
      }
      final note = await vm.createStandaloneNote(name);
      if (!mounted) return;
      widget.onOpenCanvas(note);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存笔记失败：$e')));
      }
    }
  }

  Future<void> _confirmDelete(List<LiteratureItem> items) async {
    if (items.isEmpty) return;
    final permanent = items.first.deleted;
    final action = permanent ? '彻底删除' : '移入回收站';
    final title = items.length == 1
        ? (permanent ? '彻底删除此条目？' : '将条目移入回收站？')
        : (permanent
              ? '彻底删除这 ${items.length} 项？'
              : '将这 ${items.length} 项移入回收站？');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              items.take(3).map((i) => i.title).join('\n'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (items.length > 3) Text('另有 ${items.length - 3} 项'),
            const SizedBox(height: 10),
            Text(permanent ? '删除后将无法从回收站还原。' : '画布内容会保留，可在回收站中还原。'),
            if (permanent &&
                items.any((i) => i.extraBibtex.contains('zotero_key:'))) ...[
              const SizedBox(height: 8),
              const Text('Zotero 原库中的文献会保留，后续同步将跳过已删除的文献。'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: PasteColors.crimson),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      final ids = items.map((i) => i.id);
      if (permanent) {
        await vm.permanentDeleteItems(ids);
      } else {
        await vm.deleteItems(ids);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }

  Future<void> _pickAndImportPdf() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    for (final f in files) {
      if (f.path != null) {
        await vm.importPdf(f.path!);
      }
    }
  }

  Future<void> _pickAndAttachPdf(LiteratureItem item) async {
    if (item.deleted || item.isStandaloneNote) return;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (file?.path != null) {
      await vm.attachPdfToItem(item.id, file!.path!);
    }
  }

  Future<void> _pickAndImportZotero() async {
    final dirUri = await FilePicker.pickDirectory(
      dialogTitle: '选择包含 zotero.sqlite 的 Zotero 数据目录',
    );
    if (dirUri != null) {
      await vm.importZoteroDirectory(dirUri.toFilePath());
    }
  }

  Future<void> _showCreateCollectionDialog({String? parentId}) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          parentId == null ? '新建分类' : '新建子分类',
          style: const TextStyle(fontSize: 16),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入分类名称（如：轨迹规划 / 强化学习）'),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await vm.createCollection(parentId: parentId, name: ctrl.text.trim());
      if (parentId != null) {
        setState(() => _expandedColIds.add(parentId));
      }
    }
  }

  Future<String?> _promptRename(String title, String current) async {
    var name = current;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: TextFormField(
          initialValue: current,
          autofocus: true,
          onChanged: (value) => name = value,
          onFieldSubmitted: (value) => Navigator.pop(ctx, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    return result == null || result.isEmpty || result == current
        ? null
        : result;
  }

  Future<void> _showCreateTagDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建标签', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入标签名称'),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await vm.createTag(ctrl.text.trim(), '#2563EB');
      if (mounted) vm.setShowUnusedTags(true);
    }
  }

  Future<void> _showCreateSmartFilterDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存当前检索为智能分类', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入名称'),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await vm.saveCurrentAsSmartFilter(ctrl.text.trim());
    }
  }

  Future<void> _showImportBibtexDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入 BibTeX', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 540,
          child: TextField(
            controller: ctrl,
            maxLines: 12,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
            decoration: const InputDecoration(
              hintText: '@inproceedings{key,\n  title = {...},\n  author = {...}\n}',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await vm.importBibtex(ctrl.text);
    }
  }

  Future<void> _showExportBibtexDialog() async {
    final bib = await vm.exportBibtex();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导出 BibTeX', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 560,
          height: 360,
          child: SingleChildScrollView(
            child: SelectableText(
              bib.isEmpty ? '% 暂无文献条目' : bib,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: bib));
              Navigator.pop(ctx);
            },
            icon: const Icon(Icons.copy_rounded, size: 15),
            label: const Text('复制'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Zotero Tree Row, Tag Token, Toolbar Icon, Splitters & Sortable Header Cells
// =============================================================================

class _FolderColors extends PopupMenuEntry<String> {
  const _FolderColors(this.current, {required this.height});

  static const choices = {
    '#3B82F6': '蓝色',
    '#4338CA': '靛蓝',
    '#047857': '绿色',
    '#D97706': '橙色',
    '#DC2626': '红色',
  };

  final String current;
  @override
  final double height;

  @override
  bool represents(String? value) => choices.containsKey(value);

  @override
  State<_FolderColors> createState() => _FolderColorsState();
}

class _FolderColorsState extends State<_FolderColors> {
  @override
  Widget build(BuildContext context) {
    final current = PasteTheme.parseHexColor(widget.current);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: SizedBox(
        width: widget.height * _FolderColors.choices.length,
        height: widget.height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in _FolderColors.choices.entries)
              Expanded(child: _swatch(entry.key, entry.value, current)),
          ],
        ),
      ),
    );
  }

  Widget _swatch(String hex, String label, Color current) {
    final color = PasteTheme.parseHexColor(hex);
    final selected = color == current;
    return Semantics(
      button: true,
      selected: selected,
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: () => Navigator.pop(context, hex),
          borderRadius: BorderRadius.circular(6),
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(6),
              ),
              child: selected
                  ? const Icon(
                      Icons.check_rounded,
                      size: 18,
                      color: Colors.white,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _ZoteroTreeRow extends StatelessWidget {
  const _ZoteroTreeRow({
    required this.depth,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.selected,
    required this.onTap,
    this.hasChildren = false,
    this.expanded = false,
    this.bold = false,
    this.dropHighlight = false,
    this.onToggleExpand,
    this.onContextMenu,
  });

  final int depth;
  final IconData icon;
  final Color iconColor;
  final String label;
  final bool selected;
  final bool hasChildren;
  final bool expanded;
  final bool bold;
  final bool dropHighlight;
  final VoidCallback onTap;
  final VoidCallback? onToggleExpand;
  final void Function(Offset globalPos)? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    final menu = onContextMenu;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPressStart: android && menu != null
          ? (d) {
              // Keep the folder name visible above the touch menu.
              final row = context.findRenderObject()! as RenderBox;
              menu(
                row.localToGlobal(Offset(d.localPosition.dx, row.size.height)),
              );
            }
          : null,
      onSecondaryTapUp: menu == null ? null : (d) => menu(d.globalPosition),
      child: Container(
        height: android ? 42 : 32,
        margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        padding: EdgeInsets.only(left: 5.0 + depth * 15.0, right: 8),
        decoration: BoxDecoration(
          color: dropHighlight
              ? PasteColors.accentSoft
              : selected
              ? const Color(0xFFDFE2E8)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
          border: dropHighlight
              ? Border.all(color: PasteColors.accent, width: 1.2)
              : null,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 17,
              child: hasChildren
                  ? GestureDetector(
                      onTap: onToggleExpand,
                      child: Icon(
                        expanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 17,
                        color: PasteColors.inkMuted,
                      ),
                    )
                  : null,
            ),
            const SizedBox(width: 2),
            Icon(icon, size: 17.5, color: iconColor),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: bold || selected
                      ? FontWeight.w500
                      : FontWeight.w400,
                  color: PasteColors.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ZoteroTagToken extends StatelessWidget {
  const _ZoteroTagToken({
    required this.tag,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTap,
  });

  final TagModel tag;
  final bool selected;
  final VoidCallback? onTap;
  final void Function(Offset globalPos) onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onSecondaryTapUp: (d) => onSecondaryTap(d.globalPosition),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected ? PasteColors.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          tag.name,
          style: TextStyle(
            fontSize: 13,
            color: selected
                ? Colors.white
                : onTap == null
                ? PasteColors.inkMuted
                : PasteColors.ink,
            fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

class _ZoteroIconButton extends StatelessWidget {
  const _ZoteroIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 20,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: 32,
          height: 30,
          decoration: BoxDecoration(
            color: active ? PasteColors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Icon(
            icon,
            size: size,
            color: onTap == null
                ? const Color(0xFFCBD5E1)
                : active
                ? PasteColors.accent
                : PasteColors.ink,
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: PasteColors.inkMuted),
        const SizedBox(width: 9),
        Flexible(child: Text(label, style: const TextStyle(fontSize: 13.5))),
      ],
    );
  }
}

class _SortHeaderCell extends StatelessWidget {
  const _SortHeaderCell({
    required this.label,
    required this.field,
    required this.activeField,
    required this.ascending,
    required this.onTap,
  });

  final String label;
  final LibrarySortField field;
  final LibrarySortField? activeField;
  final bool ascending;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = field == activeField;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: PasteColors.inkMuted,
                ),
              ),
            ),
            if (active)
              Icon(
                ascending
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 18,
                color: PasteColors.inkMuted,
              ),
          ],
        ),
      ),
    );
  }
}

class _VerticalSplitter extends StatelessWidget {
  const _VerticalSplitter({required this.onDrag});
  static const width = 4.0;
  final void Function(double dx) onDrag;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        child: Container(
          width: width,
          color: Colors.transparent,
          child: Center(
            child: Container(width: 1, color: PasteColors.border),
          ),
        ),
      ),
    );
  }
}

class _HorizontalSplitter extends StatelessWidget {
  const _HorizontalSplitter({required this.onDrag});
  final void Function(double dy) onDrag;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
        child: Container(
          height: 5,
          color: Colors.transparent,
          child: Center(
            child: Container(height: 1, color: PasteColors.border),
          ),
        ),
      ),
    );
  }
}

class _ColumnResizeDivider extends StatelessWidget {
  const _ColumnResizeDivider({required this.onDrag});
  static const width = 5.0;
  final void Function(double dx) onDrag;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        child: Container(
          width: width,
          height: 33,
          alignment: Alignment.center,
          child: Container(width: 1, height: 18, color: PasteColors.border),
        ),
      ),
    );
  }
}

// =============================================================================
// Collapsible Right Zotero Item Pane (`信息 | 分类与标签 | 相关 | 关系图谱`)
// =============================================================================

class _ZoteroItemInspector extends StatefulWidget {
  const _ZoteroItemInspector({
    required this.vm,
    required this.onOpenCanvas,
    required this.onAttachPdf,
  });

  final LibraryViewModel vm;
  final void Function(LiteratureItem item, {int? initialPage}) onOpenCanvas;
  final Future<void> Function(LiteratureItem item) onAttachPdf;

  @override
  State<_ZoteroItemInspector> createState() => _ZoteroItemInspectorState();
}

class _ZoteroItemInspectorState extends State<_ZoteroItemInspector> {
  int _tabIndex = 0;
  String? _boundItemId;
  LiteratureItem? _boundItem;
  final _titleCtrl = TextEditingController();
  final _authorsCtrl = TextEditingController();
  final _citekeyCtrl = TextEditingController();
  final _venueCtrl = TextEditingController();
  final _yearCtrl = TextEditingController();
  final _doiCtrl = TextEditingController();
  final _arxivCtrl = TextEditingController();
  final _abstractCtrl = TextEditingController();

  void _sync(LiteratureItem item) {
    final previous = _boundItem;
    if (identical(item, previous)) return;
    // Refresh fields updated by a background lookup without replacing drafts.
    void sync(
      TextEditingController controller,
      String Function(LiteratureItem) read,
    ) {
      final next = read(item);
      if ((previous == null ||
              previous.id != item.id ||
              controller.text == read(previous)) &&
          controller.text != next) {
        controller.text = next;
      }
    }

    sync(_titleCtrl, (i) => i.title);
    sync(_authorsCtrl, (i) => i.authors.map((a) => a.displayName).join(', '));
    sync(_citekeyCtrl, (i) => i.citekey);
    sync(_venueCtrl, (i) => i.venue);
    sync(_yearCtrl, (i) => i.year?.toString() ?? '');
    sync(_doiCtrl, (i) => i.doi ?? '');
    sync(_arxivCtrl, (i) => i.arxivId ?? '');
    sync(_abstractCtrl, (i) => i.abstractText);
    _boundItemId = item.id;
    _boundItem = item;
  }

  List<Author> _parseAuthors(String raw) {
    return raw
        .split(RegExp(r'[,;，；]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .map((full) {
          final parts = full.split(RegExp(r'\s+'));
          if (parts.length == 1) return Author(given: '', family: parts[0]);
          return Author(
            given: parts.sublist(0, parts.length - 1).join(' '),
            family: parts.last,
          );
        })
        .toList();
  }

  void _autoSave(LiteratureItem item) {
    if (item.deleted || item.id != _boundItemId) return;
    final updated = item.copyWith(
      title: _titleCtrl.text.trim().isEmpty ? item.title : _titleCtrl.text.trim(),
      authors: _parseAuthors(_authorsCtrl.text),
      citekey: _citekeyCtrl.text.trim(),
      venue: _venueCtrl.text.trim(),
      year: int.tryParse(_yearCtrl.text.trim()),
      clearYear: _yearCtrl.text.trim().isEmpty,
      doi: _doiCtrl.text.trim(),
      clearDoi: _doiCtrl.text.trim().isEmpty,
      arxivId: _arxivCtrl.text.trim(),
      clearArxivId: _arxivCtrl.text.trim().isEmpty,
      abstractText: _abstractCtrl.text.trim(),
    );
    _boundItem = null;
    widget.vm.saveItem(updated, silent: true);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _authorsCtrl.dispose();
    _citekeyCtrl.dispose();
    _venueCtrl.dispose();
    _yearCtrl.dispose();
    _doiCtrl.dispose();
    _arxivCtrl.dispose();
    _abstractCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.vm.selectedItem;
    if (item == null) {
      final count = widget.vm.selectedCount;
      return Center(
        child: Text(
          count > 1 ? '已选择 $count 项，单选可查看详情' : '未选择条目',
          style: const TextStyle(fontSize: 12, color: PasteColors.inkMuted),
        ),
      );
    }
    if (item.deleted) {
      return const Center(child: Text('还原条目后可查看和编辑详情'));
    }
    _sync(item);

    return Column(
      children: [
        // Fit the tabs when the inspector is resized to its minimum width.
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: const BoxDecoration(
            color: PasteColors.toolbarBg,
            border: Border(bottom: BorderSide(color: PasteColors.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    children: [
                      for (final (index, label) in
                          const ['信息', '分类与标签', '相关', '关系图谱'].indexed)
                        _InspectorTabBtn(
                          label: label,
                          active: _tabIndex == index,
                          onTap: () => setState(() => _tabIndex = index),
                        ),
                    ],
                  ),
                ),
              ),
              _ZoteroIconButton(
                icon: Icons.open_in_new_rounded,
                size: 18,
                tooltip: item.isStandaloneNote ? '打开笔记' : '打开精读画布',
                onTap: () => widget.onOpenCanvas(item),
              ),
            ],
          ),
        ),
        Expanded(
          child: switch (_tabIndex) {
            0 => _buildInfoTab(item),
            1 => _buildTaxonomyTab(item),
            2 => RelatedItemsPane(
              vm: widget.vm,
              item: item,
              onOpen: widget.onOpenCanvas,
            ),
            _ => RelatedGraph(
              vm: widget.vm,
              item: item,
              onOpen: widget.onOpenCanvas,
            ),
          },
        ),
      ],
    );
  }

  Future<void> _openSource(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty) {
      return;
    }
    try {
      if (Platform.isAndroid) {
        await AndroidPlatformService.instance.openUrl(uri.toString());
      } else if (Platform.isWindows) {
        await Process.start('rundll32.exe', [
          'url.dll,FileProtocolHandler',
          uri.toString(),
        ]);
      } else {
        await Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [
          uri.toString(),
        ]);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开链接，请复制后在浏览器中打开')));
      }
    }
  }

  Widget _buildInfoTab(LiteratureItem item) {
    if (item.isStandaloneNote) {
      return ListView(
        padding: const EdgeInsets.all(10),
        children: [
          const _KvRow(label: '条目类型', child: Text('独立笔记')),
          _KvTextField(
            label: '标题',
            controller: _titleCtrl,
            maxLines: 3,
            onCommit: () => _autoSave(item),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 14),
      children: [
        _KvRow(
          label: '条目类型',
          child: DropdownButtonHideUnderline(
            child: DropdownButton<ItemType>(
              isDense: true,
              value: item.itemType,
              style: const TextStyle(fontSize: 13.5, color: PasteColors.ink),
              items: [
                for (final t in ItemType.values)
                  if (t != ItemType.note)
                    DropdownMenuItem(value: t, child: Text(t.label)),
              ],
              onChanged: (v) {
                if (v != null) {
                  widget.vm.saveItem(item.copyWith(itemType: v), silent: true);
                }
              },
            ),
          ),
        ),
        if (!item.deleted &&
            (item.pdfSha256 != null ||
                item.arxivId != null ||
                item.doi != null))
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.manage_search, size: 18),
              label: Text(
                widget.vm.retrieving(item.id) ? '正在检索元数据…' : '重新检索元数据',
              ),
              onPressed: widget.vm.retrieving(item.id)
                  ? null
                  : () => widget.vm.retrieveMetadata(item.id),
            ),
          ),
        _KvTextField(
          label: '标题',
          controller: _titleCtrl,
          maxLines: 3,
          onCommit: () => _autoSave(item),
        ),
        _KvTextField(
          label: '作者',
          controller: _authorsCtrl,
          hint: '逗号分隔多个作者',
          onCommit: () => _autoSave(item),
        ),
        _KvTextField(
          label: '日期',
          controller: _yearCtrl,
          hint: '年份如 2021',
          onCommit: () => _autoSave(item),
        ),
        _KvTextField(
          label: '出版物',
          controller: _venueCtrl,
          onCommit: () => _autoSave(item),
        ),
        if (item.url case final url? when url.isNotEmpty)
          _KvRow(
            label: '来源',
            child: Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: url,
                    child: InkWell(
                      onTap: () => _openSource(url),
                      child: Text(
                        url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: PasteColors.accent,
                        ),
                      ),
                    ),
                  ),
                ),
                _ZoteroIconButton(
                  icon: Icons.copy_rounded,
                  size: 15,
                  tooltip: '复制原文链接',
                  onTap: () => Clipboard.setData(ClipboardData(text: url)),
                ),
              ],
            ),
          ),
        _KvTextField(
          label: 'Citekey',
          controller: _citekeyCtrl,
          onCommit: () => _autoSave(item),
        ),
        _KvRow(
          label: 'DOI',
          child: Row(
            children: [
              Expanded(
                child: _CompactPlainInput(
                  controller: _doiCtrl,
                  onCommit: () => _autoSave(item),
                ),
              ),
              _ZoteroIconButton(
                icon: Icons.cloud_download_outlined,
                size: 15,
                tooltip: '按 DOI 更新元数据',
                onTap: () {
                  if (_doiCtrl.text.trim().isNotEmpty) {
                    widget.vm.enrichByDoi(item.id, _doiCtrl.text.trim());
                  }
                },
              ),
            ],
          ),
        ),
        _KvRow(
          label: 'arXiv',
          child: Row(
            children: [
              Expanded(
                child: _CompactPlainInput(
                  controller: _arxivCtrl,
                  onCommit: () => _autoSave(item),
                ),
              ),
              _ZoteroIconButton(
                icon: Icons.cloud_download_outlined,
                size: 15,
                tooltip: '按 arXiv 更新元数据',
                onTap: () {
                  if (_arxivCtrl.text.trim().isNotEmpty) {
                    widget.vm.enrichByArxiv(item.id, _arxivCtrl.text.trim());
                  }
                },
              ),
            ],
          ),
        ),
        _KvRow(
          label: '阅读状态',
          child: DropdownButtonHideUnderline(
            child: DropdownButton<ReadingStatus>(
              isDense: true,
              value: item.readingStatus,
              style: const TextStyle(fontSize: 13.5, color: PasteColors.ink),
              items: [
                for (final s in ReadingStatus.values)
                  DropdownMenuItem(value: s, child: ReadingStatusLabel(s)),
              ],
              onChanged: (v) {
                if (v != null) widget.vm.setItemReadingStatus(item.id, v);
              },
            ),
          ),
        ),
        _KvRow(
          label: 'PDF 附件',
          child: Row(
            children: [
              Expanded(
                child: Text(
                  item.pdfSha256 != null
                      ? (item.pageCount > 0
                          ? '已关联 (${item.pageCount} 页)'
                          : '已关联 PDF')
                      : '未关联',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: item.pdfSha256 != null
                        ? PasteColors.emerald
                        : PasteColors.inkMuted,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => widget.onAttachPdf(item),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 26),
                ),
                child: Text(
                  item.pdfSha256 != null ? '替换' : '关联',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        _KvTextField(
          label: '摘要',
          controller: _abstractCtrl,
          maxLines: 6,
          onCommit: () => _autoSave(item),
        ),
      ],
    );
  }

  Widget _buildTaxonomyTab(LiteratureItem item) {
    final allCols = widget.vm.flattenCollections();
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        const Text(
          '所属分类（一文多归属）',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: PasteColors.inkMuted,
          ),
        ),
        const SizedBox(height: 6),
        if (allCols.isEmpty)
          const Text(
            '左侧创建分类后可在此勾选多归属',
            style: TextStyle(fontSize: 13, color: PasteColors.inkMuted),
          )
        else
          for (final c in allCols)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              visualDensity: const VisualDensity(vertical: -3),
              value: item.collectionIds.contains(c.id),
              title: Text(c.name, style: const TextStyle(fontSize: 13.5)),
              onChanged: (v) =>
                  widget.vm.toggleItemCollection(item.id, c.id, v ?? false),
            ),
        const Divider(height: 20),
        const Text(
          '标签',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: PasteColors.inkMuted,
          ),
        ),
        const SizedBox(height: 6),
        LibraryTags(vm: widget.vm, item: item),
      ],
    );
  }
}

class _InspectorTabBtn extends StatelessWidget {
  const _InspectorTabBtn({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          border: active
              ? const Border(
                  bottom: BorderSide(color: PasteColors.accent, width: 2),
                )
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? PasteColors.accent : PasteColors.inkMuted,
          ),
        ),
      ),
    );
  }
}

class _KvRow extends StatelessWidget {
  const _KvRow({required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 74,
            child: Padding(
              padding: const EdgeInsets.only(top: 5, right: 8),
              child: Text(
                label,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 13,
                  color: PasteColors.inkMuted,
                ),
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _KvTextField extends StatelessWidget {
  const _KvTextField({
    required this.label,
    required this.controller,
    required this.onCommit,
    this.maxLines = 1,
    this.hint,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onCommit;
  final int maxLines;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    return _KvRow(
      label: label,
      child: _CompactPlainInput(
        controller: controller,
        maxLines: maxLines,
        hint: hint,
        onCommit: onCommit,
      ),
    );
  }
}

class _CompactPlainInput extends StatelessWidget {
  const _CompactPlainInput({
    required this.controller,
    required this.onCommit,
    this.maxLines = 1,
    this.hint,
  });

  final TextEditingController controller;
  final VoidCallback onCommit;
  final int maxLines;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onFocusChange: (focused) {
        if (!focused) onCommit();
      },
      child: TextField(
        controller: controller,
        maxLines: maxLines,
        minLines: 1,
        style: const TextStyle(fontSize: 13.5, color: PasteColors.ink),
        onSubmitted: (_) => onCommit(),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(fontSize: 13, color: PasteColors.inkMuted),
          filled: true,
          fillColor: Colors.white,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 7,
            vertical: 6,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(4),
            borderSide: BorderSide(color: Colors.transparent),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(4),
            borderSide: const BorderSide(color: Color(0xFFE8EAEE)),
          ),
        ),
      ),
    );
  }
}
