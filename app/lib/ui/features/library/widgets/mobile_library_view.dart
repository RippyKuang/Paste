import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/licenses.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';
import 'library_selection.dart';
import 'reading_status.dart';
import 'related_graph.dart';
import 'related_items_pane.dart';

/// Compact phone / narrow-pane library workbench:
/// - Navigation Drawer reuses the full Zotero collection tree & tag filter
/// - Integrated FTS5 search bar (title, authors, tags, Typst/Markdown notes)
/// - Quick horizontal status/tag filter chips
/// - High-legibility touch cards with 1-tap reading, starring, and quick-manage sheet
class MobileLibraryView extends StatelessWidget {
  const MobileLibraryView({
    super.key,
    required this.vm,
    required this.searchController,
    required this.drawerContent,
    required this.onOpenCanvas,
    required this.onToggleSelection,
    required this.onContextMenu,
    this.selectionToolbar,
    required this.onImportPdf,
    required this.onAddByIdentifier,
    required this.onCreateBlank,
    required this.onImportBibtex,
    required this.onCreateNote,
    required this.onRenameNote,
    required this.onDelete,
    required this.onAttachPdf,
    this.syncAction,
    this.onOpenSyncSettings,
    this.onOpenConnector,
  });

  final LibraryViewModel vm;
  final TextEditingController searchController;
  final Widget drawerContent;
  final void Function(LiteratureItem item, {int? initialPage}) onOpenCanvas;
  final bool Function(LiteratureItem item) onToggleSelection;
  final void Function(LiteratureItem item, Offset position) onContextMenu;
  final Widget? selectionToolbar;
  final VoidCallback onImportPdf;
  final VoidCallback onAddByIdentifier;
  final VoidCallback onCreateBlank;
  final VoidCallback onImportBibtex;
  final VoidCallback onCreateNote;
  final ValueChanged<LiteratureItem> onRenameNote;
  final ValueChanged<LiteratureItem> onDelete;
  final void Function(LiteratureItem item) onAttachPdf;
  final Widget? syncAction;
  final VoidCallback? onOpenSyncSettings;
  final VoidCallback? onOpenConnector;

  String _scopeTitle() {
    return switch (vm.scope) {
      LibraryScope.all => '我的文库',
      LibraryScope.recent => '最近阅读',
      LibraryScope.notes => '独立笔记',
      LibraryScope.starred => '星标文献',
      LibraryScope.unfiled => '未分类条目',
      LibraryScope.trash => '回收站',
      LibraryScope.status => vm.activeStatus?.label ?? '按状态筛选',
      LibraryScope.smartFilter => vm.activeSmartFilter?.name ?? '智能检索',
      LibraryScope.collection =>
        _findCollectionName(vm.collectionTree, vm.activeCollectionId) ?? '合集',
    };
  }

  static String? _findCollectionName(
    List<CollectionTreeNode> nodes,
    String? id,
  ) {
    if (id == null) return null;
    for (final n in nodes) {
      if (n.collection.id == id) return n.collection.name;
      final sub = _findCollectionName(n.children, id);
      if (sub != null) return sub;
    }
    return null;
  }

  static List<(CollectionModel, int)> _flattenCollections(
    List<CollectionTreeNode> nodes, [
    int depth = 0,
  ]) {
    final out = <(CollectionModel, int)>[];
    for (final n in nodes) {
      out.add((n.collection, depth));
      out.addAll(_flattenCollections(n.children, depth + 1));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final tagById = {for (final t in vm.tags) t.id: t};

    return Scaffold(
      backgroundColor: PasteColors.surface,
      appBar: AppBar(
        backgroundColor: PasteColors.toolbarBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: PasteColors.border),
        ),
        automaticallyImplyLeading: !vm.touchSelecting,
        title:
            selectionToolbar ??
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _scopeTitle(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: PasteColors.ink,
                  ),
                ),
                Text(
                  vm.selectedCount > 1
                      ? '已选 ${vm.selectedCount} 项'
                      : '${vm.items.length} 个条目',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: PasteColors.inkMuted,
                  ),
                ),
              ],
            ),
        actions: vm.touchSelecting
            ? const []
            : [
                if (syncAction != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: syncAction!,
                  )
                else if (onOpenSyncSettings != null)
                  IconButton(
                    tooltip: '云同步设置',
                    icon: const Icon(Icons.cloud_sync_outlined, size: 22),
                    onPressed: onOpenSyncSettings,
                  ),
              ],
      ),
      drawer: Drawer(
        backgroundColor: PasteColors.sidebar,
        child: SafeArea(child: drawerContent),
      ),
      floatingActionButton: vm.touchSelecting
          ? null
          : FloatingActionButton(
              tooltip: '添加或导入文献',
              backgroundColor: PasteColors.accent,
              foregroundColor: Colors.white,
              onPressed: () => _showQuickAddSheet(context),
              child: const Icon(Icons.add_rounded),
            ),
      body: Column(
        children: [
          // Search Bar (FTS5 full-text across title, authors, tags & Typst/Markdown notes)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: searchController,
              onChanged: vm.setSearchText,
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                hintText: '搜索文献、笔记或阅读状态',
                prefixIcon: ReadingStatusSearchMenu(vm),
                suffixIcon: vm.searchText.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => vm.setSearchText(''),
                      )
                    : null,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
          ),

          // Horizontal Quick Filter Chips
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                _FilterChipBtn(
                  label: '全部',
                  selected:
                      vm.scope == LibraryScope.all && vm.searchStatuses.isEmpty,
                  onTap: () => vm.setScopeStatus(null),
                ),
                const SizedBox(width: 6),
                _FilterChipBtn(
                  label: '独立笔记',
                  selected: vm.scope == LibraryScope.notes,
                  onTap: vm.setScopeNotes,
                ),
                const SizedBox(width: 6),
                _FilterChipBtn(
                  label: '星标',
                  selected: vm.scope == LibraryScope.starred,
                  onTap: vm.setScopeStarred,
                ),
                for (final status in ReadingStatus.values) ...[
                  const SizedBox(width: 6),
                  _FilterChipBtn(
                    label: status.label,
                    selected: vm.searchStatuses.contains(status),
                    onTap: () => vm.setScopeStatus(status),
                  ),
                ],
                const SizedBox(width: 6),
                _FilterChipBtn(
                  label: '回收站',
                  selected: vm.scope == LibraryScope.trash,
                  onTap: vm.setScopeTrash,
                ),
                if (vm.selectedTagIds.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  ActionChip(
                    label: Text(
                      '清除标签 (${vm.selectedTagIds.length})',
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: vm.clearTagFilters,
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          const Divider(height: 1, color: PasteColors.border),

          // Paper Cards List
          Expanded(
            child: vm.isLoading
                ? const Center(child: CircularProgressIndicator())
                : vm.items.isEmpty
                ? _buildEmptyMobileState()
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 88),
                    itemCount: vm.items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final item = vm.items[index];
                      return _buildItemCard(context, item, tagById);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyMobileState() {
    if (vm.emptySearchMessage case final message?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: PasteColors.inkMuted),
          ),
        ),
      );
    }
    if (vm.scope == LibraryScope.trash) {
      return const Center(child: Text('回收站为空'));
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.menu_book_outlined,
              size: 46,
              color: PasteColors.inkMuted,
            ),
            const SizedBox(height: 12),
            const Text(
              '当前视图暂无条目',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: PasteColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '点击右下角「+」新建独立笔记、导入 PDF 或通过 DOI / arXiv 添加文献。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: PasteColors.inkMuted),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: onImportPdf,
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                  label: const Text('导入 PDF'),
                ),
                OutlinedButton.icon(
                  onPressed: onCreateNote,
                  icon: const Icon(Icons.edit_note_rounded, size: 17),
                  label: const Text('新建独立笔记'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItemCard(
    BuildContext context,
    LiteratureItem item,
    Map<String, TagModel> tagById,
  ) {
    final hits = vm.searchHitsByItem[item.id] ?? const [];
    final isTrash = vm.scope == LibraryScope.trash;

    return Card(
      margin: EdgeInsets.zero,
      color: vm.isItemSelected(item.id) ? PasteColors.rowSelected : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          if (onToggleSelection(item)) return;
          if (isTrash) {
            _showQuickManageSheet(context, item);
          } else {
            vm.selectItem(item.id);
            onOpenCanvas(item);
          }
        },
        onLongPress: () => vm.beginTouchSelection(item.id),
        onSecondaryTapUp: (details) =>
            onContextMenu(item, details.globalPosition),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 6, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2, right: 10),
                child: item.isStandaloneNote
                    ? const Icon(
                        Icons.edit_note_rounded,
                        size: 20,
                        color: PasteColors.inkMuted,
                      )
                    : ReadingStatusIcon(item.readingStatus, size: 20),
              ),
              // Main Metadata Column
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: PasteColors.ink,
                        height: 1.32,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (item.isStandaloneNote) '独立笔记',
                        if (item.pdfSha256 != null) 'PDF',
                        if (item.zoteroCreatorDisplay.isNotEmpty)
                          item.zoteroCreatorDisplay,
                        if (item.year != null) '${item.year}',
                        if (item.venue.trim().isNotEmpty) item.venue.trim(),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: PasteColors.inkMuted,
                      ),
                    ),
                    if (item.tagIds.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          for (final tid in item.tagIds.take(4))
                            if (tagById[tid] case final tag?)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: PasteTheme.parseHexColor(tag.color)
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  tag.name,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: PasteTheme.parseHexColor(tag.color),
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ],
                    if (hits.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        '命中笔记：${hits.first.snippet.replaceAll('\n', ' ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: PasteColors.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (vm.touchSelecting)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: SelectionCircle(
                    vm.isItemSelected(item.id),
                    key: ValueKey('select-${item.id}'),
                  ),
                )
              else
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (isTrash)
                      IconButton(
                        tooltip: '还原到文库',
                        icon: const Icon(Icons.restore_rounded, size: 20),
                        onPressed: () => vm.restoreItem(item.id),
                      )
                    else
                      IconButton(
                        tooltip: item.starred ? '取消星标' : '加星标',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          item.starred
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 20,
                          color: item.starred
                              ? PasteColors.warmAmber
                              : PasteColors.inkMuted,
                        ),
                        onPressed: () =>
                            vm.setItemStarred(item.id, !item.starred),
                      ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: isTrash ? '彻底删除' : '移入回收站',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            isTrash
                                ? Icons.delete_forever_outlined
                                : Icons.delete_outline_rounded,
                            size: 20,
                            color: isTrash
                                ? PasteColors.crimson
                                : PasteColors.inkMuted,
                          ),
                          onPressed: () => onDelete(item),
                        ),
                        if (!isTrash)
                          IconButton(
                            tooltip: '分类、标签与详情',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.more_horiz_rounded,
                              size: 20,
                              color: PasteColors.inkMuted,
                            ),
                            onPressed: () =>
                                _showQuickManageSheet(context, item),
                          ),
                      ],
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showQuickAddSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.picture_as_pdf_outlined),
                title: const Text('导入本地 PDF 文件…'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onImportPdf();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_note_rounded),
                title: const Text('新建独立笔记'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onCreateNote();
                },
              ),
              ListTile(
                leading: const Icon(Icons.auto_fix_high_outlined),
                title: const Text('通过 DOI / arXiv ID 添加…'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onAddByIdentifier();
                },
              ),
              ListTile(
                leading: const Icon(Icons.note_add_outlined),
                title: const Text('新建空白文献条目'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onCreateBlank();
                },
              ),
              ListTile(
                leading: const Icon(Icons.code_rounded),
                title: const Text('导入 BibTeX…'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onImportBibtex();
                },
              ),
              if (onOpenConnector != null)
                ListTile(
                  leading: const Icon(Icons.extension_outlined),
                  title: const Text('浏览器扩展…'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onOpenConnector!();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('开源许可…'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  showPasteLicenses(context);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Compact layouts open papers directly and have no right inspector.
  // Reuse the inspector panes from the existing item details menu.
  Future<void> _showRelated(
    BuildContext context,
    LiteratureItem item, {
    required bool graph,
  }) async {
    await vm.selectItem(item.id);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: !graph,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: .85,
        child: SafeArea(
          child: ListenableBuilder(
            listenable: vm,
            builder: (_, _) {
              final current = vm.selectedItem;
              if (current == null) return const Center(child: Text('未选择条目'));
              void open(LiteratureItem target) {
                Navigator.pop(ctx);
                onOpenCanvas(target);
              }

              return Column(
                children: [
                  ListTile(
                    title: Text(
                      current.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: CloseButton(onPressed: () => Navigator.pop(ctx)),
                  ),
                  Expanded(
                    child: graph
                        ? RelatedGraph(vm: vm, item: current, onOpen: open)
                        : RelatedItemsPane(vm: vm, item: current, onOpen: open),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _showQuickManageSheet(
    BuildContext context,
    LiteratureItem initialItem,
  ) async {
    final flatCols = _flattenCollections(vm.collectionTree);
    // The closing sheet can rebuild when the next sheet selects an item.
    // Let the field own its controller until the reverse transition ends.
    final newTag = GlobalKey<FormFieldState<String>>();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => ListenableBuilder(
        listenable: vm,
        builder: (_, _) {
          final current =
              vm.items.where((i) => i.id == initialItem.id).firstOrNull ??
              vm.allItems.where((i) => i.id == initialItem.id).firstOrNull ??
              initialItem;
          final isTrash = vm.scope == LibraryScope.trash;

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                14,
                16,
                MediaQuery.viewInsetsOf(ctx).bottom + 16,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      current.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: PasteColors.ink,
                      ),
                    ),
                    const SizedBox(height: 12),

                    if (!isTrash) ...[
                      if (!current.isStandaloneNote) ...[
                        // Reading Status Quick Switcher
                        const Text(
                          '阅读状态',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final st in ReadingStatus.values)
                              ChoiceChip(
                                avatar: ReadingStatusIcon(st),
                                label: Text(st.label),
                                selected: current.readingStatus == st,
                                onSelected: (_) =>
                                    vm.setItemReadingStatus(current.id, st),
                                visualDensity: VisualDensity.compact,
                              ),
                          ],
                        ),
                      ],
                      // Multi-Belonging Collections
                      if (flatCols.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        const Text(
                          '所属合集（可多选）',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 160),
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final (col, depth) in flatCols)
                                CheckboxListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.only(
                                    left: depth * 14.0,
                                  ),
                                  title: Text(
                                    col.name,
                                    style: const TextStyle(fontSize: 13.5),
                                  ),
                                  value: current.collectionIds.contains(col.id),
                                  onChanged: (checked) {
                                    if (checked != null) {
                                      vm.toggleItemCollection(
                                        current.id,
                                        col.id,
                                        checked,
                                      );
                                    }
                                  },
                                ),
                            ],
                          ),
                        ),
                      ],

                      // Tags Toggle + Quick Add
                      const SizedBox(height: 12),
                      const Text(
                        '标签',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: PasteColors.inkMuted,
                        ),
                      ),
                      const SizedBox(height: 6),
                      LibraryTags(vm: vm, item: current),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              key: newTag,
                              decoration: const InputDecoration(
                                hintText: '输入新标签名…',
                              ),
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            onPressed: () async {
                              final name =
                                  newTag.currentState?.value?.trim() ?? '';
                              if (name.isEmpty) return;
                              newTag.currentState?.reset();
                              await vm.createTag(name, '#2563EB');
                              final created = vm.tags
                                  .where((t) => t.name == name)
                                  .firstOrNull;
                              if (created != null) {
                                await vm.toggleItemTag(
                                  current.id,
                                  created.id,
                                  true,
                                );
                              }
                            },
                            child: const Text('打标'),
                          ),
                        ],
                      ),

                      const SizedBox(height: 14),
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                    ],
                    // Bottom Actions
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (!isTrash)
                          FilledButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              onOpenCanvas(current);
                            },
                            icon: const Icon(
                              Icons.open_in_new_rounded,
                              size: 17,
                            ),
                            label: Text(
                              current.isStandaloneNote ? '打开笔记' : '打开精读',
                            ),
                          ),
                        if (!isTrash)
                          for (final graph in [false, true])
                            OutlinedButton(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                _showRelated(context, current, graph: graph);
                              },
                              child: Text(graph ? '关系图谱' : '相关'),
                            ),
                        if (!isTrash && current.isStandaloneNote)
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              onRenameNote(current);
                            },
                            icon: const Icon(Icons.edit_outlined, size: 17),
                            label: const Text('重命名笔记'),
                          ),
                        if (!isTrash && !current.isStandaloneNote)
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              onAttachPdf(current);
                            },
                            icon: const Icon(
                              Icons.attach_file_rounded,
                              size: 17,
                            ),
                            label: const Text('关联 PDF'),
                          ),
                        if (!isTrash && current.hasPdfAttachment)
                          OutlinedButton(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              vm.showPdfInFolder(current);
                            },
                            child: const Text('打开文件目录'),
                          ),
                        if (!isTrash &&
                            !current.isStandaloneNote &&
                            (current.pdfSha256 != null ||
                                current.arxivId != null ||
                                current.doi != null))
                          OutlinedButton.icon(
                            onPressed: vm.retrieving(current.id)
                                ? null
                                : () {
                                    Navigator.of(ctx).pop();
                                    vm.retrieveMetadata(current.id);
                                  },
                            icon: const Icon(Icons.manage_search, size: 17),
                            label: Text(
                              vm.retrieving(current.id)
                                  ? '正在检索元数据…'
                                  : '重新检索元数据',
                            ),
                          ),
                        if (isTrash)
                          FilledButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              vm.restoreItem(current.id);
                            },
                            icon: const Icon(Icons.restore_rounded, size: 17),
                            label: const Text('还原到文库'),
                          ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: PasteColors.crimson,
                          ),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            onDelete(current);
                          },
                          icon: Icon(
                            isTrash
                                ? Icons.delete_forever_outlined
                                : Icons.delete_outline_rounded,
                            size: 17,
                          ),
                          label: Text(isTrash ? '彻底删除' : '移入回收站'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FilterChipBtn extends StatelessWidget {
  const _FilterChipBtn({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
      selected: selected,
      onSelected: (_) => onTap(),
      visualDensity: VisualDensity.compact,
      showCheckmark: false,
    );
  }
}
