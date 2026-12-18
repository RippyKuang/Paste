import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../../data/repositories/library_repository.dart';
import '../../../../domain/models/library_models.dart';

enum LibraryScope {
  all,
  recent,
  notes,
  starred,
  unfiled,
  trash,
  status,
  collection,
  smartFilter,
}

enum LibrarySortField { title, creator, year, venue, status, dateAdded }

class LibraryViewModel extends ChangeNotifier {
  LibraryViewModel({
    required LibraryRepository repository,
    this.onCatalogReloaded,
  }) : _repo = repository;

  final LibraryRepository _repo;
  final ValueChanged<List<LiteratureItem>>? onCatalogReloaded;

  List<CollectionTreeNode> _collectionTree = const [];
  List<CollectionTreeNode> get collectionTree => _collectionTree;

  List<LiteratureItem> _allItems = const [];
  List<LiteratureItem> get allItems => _allItems;

  List<LiteratureItem> _trashedItems = const [];
  List<LiteratureItem> get trashedItems => _trashedItems;

  List<LiteratureItem> _items = const [];
  List<LiteratureItem> get items => _items;

  List<TagModel> _tags = const [];
  List<TagModel> get tags => _tags;

  List<SmartFilterModel> _smartFilters = const [];
  List<SmartFilterModel> get smartFilters => _smartFilters;

  LibraryScope _scope = LibraryScope.all;
  LibraryScope get scope => _scope;

  String? _activeCollectionId;
  String? get activeCollectionId => _activeCollectionId;

  ReadingStatus? _activeStatus;
  ReadingStatus? get activeStatus => _activeStatus;

  SmartFilterModel? _activeSmartFilter;
  SmartFilterModel? get activeSmartFilter => _activeSmartFilter;

  final Set<String> _selectedTagIds = {};
  Set<String> get selectedTagIds => Set.unmodifiable(_selectedTagIds);

  String _tagFilterQuery = '';
  String get tagFilterQuery => _tagFilterQuery;

  List<TagModel> get filteredTags {
    final q = _tagFilterQuery.trim().toLowerCase();
    if (q.isEmpty) return _tags;
    return _tags.where((t) => t.name.toLowerCase().contains(q)).toList();
  }

  String _searchText = '';
  String get searchText => _searchText;

  LibrarySortField _sortField = LibrarySortField.year;
  LibrarySortField get sortField => _sortField;

  bool _sortAscending = false;
  bool get sortAscending => _sortAscending;

  bool _showInspector = false;
  bool get showInspector => _showInspector;

  Map<String, List<SearchHit>> _searchHitsByItem = const {};
  Map<String, List<SearchHit>> get searchHitsByItem => _searchHitsByItem;

  String? _selectedItemId;
  LiteratureItem? get selectedItem {
    if (_selectedItemId == null) return null;
    for (final i in _items) {
      if (i.id == _selectedItemId) return i;
    }
    return null;
  }

  ItemLinks _selectedItemLinks = const ItemLinks();
  ItemLinks get selectedItemLinks => _selectedItemLinks;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _detectedZoteroDir;
  String? get detectedZoteroDir => _detectedZoteroDir;

  bool _isSyncingZotero = false;
  bool get isSyncingZotero => _isSyncingZotero;

  bool _didInitialZoteroCheck = false;

  String? _statusMessage;
  String? get statusMessage => _statusMessage;

  Timer? _searchDebounce;

  Future<void> initialize() async {
    _isLoading = true;
    notifyListeners();
    try {
      await _reloadAll();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
    if (!_didInitialZoteroCheck) {
      _didInitialZoteroCheck = true;
      if (!Platform.isAndroid && !Platform.isIOS) {
        unawaited(_autoDetectAndSyncZotero());
      }
    }
  }

  Future<void> _autoDetectAndSyncZotero() async {
    // Allow first frame to paint before scanning local Zotero directory.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    try {
      final info = await _repo.detectZotero();
      _detectedZoteroDir = info.found ? info.path : null;
      notifyListeners();
      if (info.found && info.path != null) {
        await syncZotero(customDir: info.path, autoTriggered: true);
      }
    } catch (e) {
      debugPrint('Auto Zotero detection skipped: $e');
    }
  }

  Future<void> _reloadAll() async {
    _collectionTree = await _repo.getCollectionTree();
    _tags = await _repo.listTags();
    _smartFilters = await _repo.listSmartFilters();
    _allItems = await _repo.queryItems(const FilterQuery());
    _trashedItems = await _repo.listTrashedItems();
    await _runCurrentQuery();
    if (_selectedItemId != null) {
      _selectedItemLinks = await _repo.getItemLinks(_selectedItemId!);
    }
    onCatalogReloaded?.call(_allItems);
  }

  /// Refresh library state cleanly after background cloud sync merges remote CRDT ops
  /// without flashing the loading indicator or re-triggering local Zotero detection.
  Future<void> reloadSilently() async {
    try {
      await _reloadAll();
      notifyListeners();
    } catch (e) {
      debugPrint('Silent library reload after sync failed: $e');
    }
  }

  FilterQuery buildActiveFilter() {
    if (_scope == LibraryScope.smartFilter && _activeSmartFilter != null) {
      final base = _activeSmartFilter!.query;
      return FilterQuery(
        text: _searchText.trim().isNotEmpty ? _searchText.trim() : base.text,
        collectionId: base.collectionId,
        includeSubcollections: base.includeSubcollections,
        tagIds: {...base.tagIds, ..._selectedTagIds}.toList(),
        statuses: base.statuses,
        starredOnly: base.starredOnly,
        yearFrom: base.yearFrom,
        yearTo: base.yearTo,
        unfiledOnly: base.unfiledOnly,
      );
    }
    return FilterQuery(
      text: _searchText.trim().isNotEmpty ? _searchText.trim() : null,
      collectionId: _scope == LibraryScope.collection
          ? _activeCollectionId
          : null,
      includeSubcollections: true,
      tagIds: _selectedTagIds.toList(),
      statuses: _scope == LibraryScope.status && _activeStatus != null
          ? [_activeStatus!]
          : const [],
      starredOnly: _scope == LibraryScope.starred ? true : null,
      unfiledOnly: _scope == LibraryScope.unfiled ? true : null,
    );
  }

  Future<void> _runCurrentQuery() async {
    if (_scope == LibraryScope.trash) {
      var list = List<LiteratureItem>.from(_trashedItems);
      final q = _searchText.trim().toLowerCase();
      if (q.isNotEmpty) {
        list = list
            .where(
              (i) =>
                  i.title.toLowerCase().contains(q) ||
                  i.authorsDisplay.toLowerCase().contains(q) ||
                  i.venue.toLowerCase().contains(q),
            )
            .toList();
      }
      _items = _sortItems(list);
      _searchHitsByItem = const {};
    } else if (_scope == LibraryScope.recent) {
      final filter = buildActiveFilter();
      final queried = await _repo.queryItems(filter);
      final list = List<LiteratureItem>.from(queried)
        ..sort((a, b) {
          final aReading =
              a.readingStatus == ReadingStatus.reading ||
                  a.readingStatus == ReadingStatus.reproducing
              ? 1
              : 0;
          final bReading =
              b.readingStatus == ReadingStatus.reading ||
                  b.readingStatus == ReadingStatus.reproducing
              ? 1
              : 0;
          final cmp = bReading.compareTo(aReading);
          if (cmp != 0) return cmp;
          return b.updatedAt.compareTo(a.updatedAt);
        });
      _items = list.take(50).toList();
      await _updateSearchHits();
    } else {
      final filter = buildActiveFilter();
      final queried = await _repo.queryItems(filter);
      _items = _sortItems(switch (_scope) {
        LibraryScope.notes => queried.where((i) => i.isStandaloneNote),
        LibraryScope.status => queried.where((i) => !i.isStandaloneNote),
        _ => queried,
      });
      await _updateSearchHits();
    }

    // A toolbar action must never operate on a hidden row from another view.
    if (_selectedItemId != null &&
        !_items.any((i) => i.id == _selectedItemId)) {
      _selectedItemId = null;
      _selectedItemLinks = const ItemLinks();
    }
  }

  Future<void> _updateSearchHits() async {
    if (_searchText.trim().isNotEmpty) {
      final hits = await _repo.fullTextSearch(_searchText.trim(), limit: 80);
      final map = <String, List<SearchHit>>{};
      for (final h in hits) {
        map.putIfAbsent(h.itemId, () => []).add(h);
      }
      _searchHitsByItem = map;
    } else {
      _searchHitsByItem = const {};
    }
  }

  List<LiteratureItem> _sortItems(Iterable<LiteratureItem> input) {
    final list = List<LiteratureItem>.from(input);
    list.sort((a, b) {
      final cmp = switch (_sortField) {
        LibrarySortField.title => a.title.toLowerCase().compareTo(
          b.title.toLowerCase(),
        ),
        LibrarySortField.creator =>
          a.zoteroCreatorDisplay.toLowerCase().compareTo(
            b.zoteroCreatorDisplay.toLowerCase(),
          ),
        LibrarySortField.year => (a.year ?? -9999).compareTo(b.year ?? -9999),
        LibrarySortField.venue => a.venue.toLowerCase().compareTo(
          b.venue.toLowerCase(),
        ),
        LibrarySortField.status => a.readingStatus.index.compareTo(
          b.readingStatus.index,
        ),
        LibrarySortField.dateAdded => a.updatedAt.compareTo(b.updatedAt),
      };
      if (cmp != 0) return _sortAscending ? cmp : -cmp;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  void setSort(LibrarySortField field) {
    if (_sortField == field) {
      _sortAscending = !_sortAscending;
    } else {
      _sortField = field;
      _sortAscending =
          field == LibrarySortField.title ||
          field == LibrarySortField.creator ||
          field == LibrarySortField.venue;
    }
    _items = _sortItems(_items);
    notifyListeners();
  }

  void toggleInspector([bool? visible]) {
    _showInspector = visible ?? !_showInspector;
    notifyListeners();
  }

  void setScopeAll() => _setLibraryScope(LibraryScope.all);
  void setScopeRecent() => _setLibraryScope(LibraryScope.recent);
  void setScopeNotes() => _setLibraryScope(LibraryScope.notes);
  void setScopeStarred() => _setLibraryScope(LibraryScope.starred);
  void setScopeUnfiled() => _setLibraryScope(LibraryScope.unfiled);
  void setScopeTrash() => _setLibraryScope(LibraryScope.trash);

  void _setLibraryScope(LibraryScope scope) {
    _scope = scope;
    _activeCollectionId = null;
    _activeStatus = null;
    _activeSmartFilter = null;
    _refreshQuery();
  }

  void setScopeStatus(ReadingStatus status) {
    _scope = LibraryScope.status;
    _activeStatus = status;
    _activeCollectionId = null;
    _activeSmartFilter = null;
    _refreshQuery();
  }

  void setScopeCollection(String collectionId) {
    _scope = LibraryScope.collection;
    _activeCollectionId = collectionId;
    _activeStatus = null;
    _activeSmartFilter = null;
    _refreshQuery();
  }

  void setScopeSmartFilter(SmartFilterModel filter) {
    _scope = LibraryScope.smartFilter;
    _activeSmartFilter = filter;
    _activeCollectionId = null;
    _activeStatus = null;
    _refreshQuery();
  }

  void toggleTagFilter(String tagId) {
    if (_selectedTagIds.contains(tagId)) {
      _selectedTagIds.remove(tagId);
    } else {
      _selectedTagIds.add(tagId);
    }
    _refreshQuery();
  }

  void clearTagFilters() {
    if (_selectedTagIds.isEmpty) return;
    _selectedTagIds.clear();
    _refreshQuery();
  }

  void setTagFilterQuery(String q) {
    _tagFilterQuery = q;
    notifyListeners();
  }

  void setSearchText(String text) {
    _searchText = text;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 120), _refreshQuery);
    notifyListeners();
  }

  Future<void> _refreshQuery() async {
    await _runCurrentQuery();
    notifyListeners();
  }

  Future<void> selectItem(String? itemId) async {
    _selectedItemId = itemId;
    if (itemId != null) {
      _selectedItemLinks = await _repo.getItemLinks(itemId);
    } else {
      _selectedItemLinks = const ItemLinks();
    }
    notifyListeners();
  }

  // ---- Collection CRUD ----

  Future<void> createCollection({
    String? parentId,
    required String name,
    String color = '#3B82F6',
  }) async {
    await _repo.createCollection(parentId: parentId, name: name, color: color);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> renameCollection(String id, String name) async {
    await _repo.renameCollection(id, name);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> moveCollection(String id, String? newParentId) async {
    await _repo.moveCollection(id, newParentId);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> deleteCollection(String id) async {
    await _repo.deleteCollection(id);
    if (_activeCollectionId == id) {
      _scope = LibraryScope.all;
      _activeCollectionId = null;
    }
    await _reloadAll();
    notifyListeners();
  }

  // ---- Item Mutations & Many-to-Many ----

  Future<void> toggleItemCollection(
    String itemId,
    String collectionId,
    bool member,
  ) async {
    await _repo.setItemCollection(itemId, collectionId, member: member);
    await _reloadAll();
    _flash(member ? '已归入分类（逻辑引用，未复制 PDF）' : '已从该分类移除');
  }

  Future<void> setItemReadingStatus(String itemId, ReadingStatus status) async {
    await _repo.setItemReadingStatus(itemId, status);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> setItemStarred(String itemId, bool starred) async {
    await _repo.setItemStarred(itemId, starred);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> saveItem(LiteratureItem item, {bool silent = false}) async {
    if (item.deleted || !_allItems.any((i) => i.id == item.id)) return;
    await _repo.upsertItem(item);
    await _reloadAll();
    if (!silent) {
      _flash('已保存条目信息');
    } else {
      notifyListeners();
    }
  }

  void _selectCreatedItem(LiteratureItem item) {
    _selectedItemId = item.id;
    if (!item.isStandaloneNote &&
        _scope != LibraryScope.notes &&
        _scope != LibraryScope.trash) {
      return;
    }
    // Keep the collection or notes list when it includes the new item.
    if (!item.isStandaloneNote || _scope != LibraryScope.notes) {
      _scope = _activeCollectionId == null
          ? LibraryScope.all
          : LibraryScope.collection;
    }
    _activeStatus = null;
    _activeSmartFilter = null;
    _selectedTagIds.clear();
    _searchDebounce?.cancel();
    _searchText = '';
  }

  Future<LiteratureItem> createBlankItem({
    String title = '未命名文献',
    ItemType itemType = ItemType.article,
  }) async {
    final cols = _activeCollectionId != null
        ? [_activeCollectionId!]
        : <String>[];
    final created = await _repo.upsertItem(
      LiteratureItem(
        id: '',
        title: title,
        itemType: itemType,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        collectionIds: cols,
      ),
    );
    _selectCreatedItem(created);
    if (!created.isStandaloneNote) _showInspector = true;
    await _reloadAll();
    if (created.isStandaloneNote) {
      notifyListeners();
    } else {
      _flash('已新建条目');
    }
    return created;
  }

  Future<LiteratureItem> createStandaloneNote(String title) {
    var name = title.trim();
    if (name.isEmpty) {
      final used = _allItems.map((item) => item.title).toSet();
      name = '未命名笔记';
      for (var n = 2; used.contains(name); n++) {
        name = '未命名笔记 $n';
      }
    }
    return createBlankItem(title: name, itemType: ItemType.note);
  }

  Future<void> deleteItem(String itemId) async {
    await _repo.deleteItem(itemId);
    if (_selectedItemId == itemId) _selectedItemId = null;
    await _reloadAll();
    _flash('已移入回收站');
  }

  Future<void> restoreItem(String itemId) async {
    await _repo.restoreItem(itemId);
    await _reloadAll();
    _flash('已从回收站还原');
  }

  Future<void> permanentDeleteItem(String itemId) async {
    await _repo.permanentDeleteItem(itemId);
    if (_selectedItemId == itemId) _selectedItemId = null;
    await _reloadAll();
    _flash('已彻底删除条目');
  }

  Future<void> attachPdfToItem(String itemId, String pdfPath) async {
    _isLoading = true;
    notifyListeners();
    try {
      await _repo.attachPdf(itemId, pdfPath);
      await _reloadAll();
      _flash('已关联 PDF 附件');
    } catch (e) {
      _flash('关联 PDF 失败：$e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> createByIdentifier(String identifier) async {
    _isLoading = true;
    notifyListeners();
    try {
      final cols = _activeCollectionId != null
          ? [_activeCollectionId!]
          : <String>[];
      final added = await _repo.createByIdentifier(
        identifier,
        collectionIds: cols,
      );
      if (added.isNotEmpty) {
        _selectCreatedItem(added.first);
      }
      await _reloadAll();
      _flash('已通过标识符导入 ${added.length} 条文献');
    } catch (e) {
      _flash('标识符解析失败：$e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ---- Tags & Smart Filters & Links ----

  Future<void> createTag(String name, String color) async {
    await _repo.upsertTag(TagModel(id: '', name: name, color: color));
    await _reloadAll();
    notifyListeners();
  }

  Future<void> deleteTag(String tagId) async {
    _selectedTagIds.remove(tagId);
    await _repo.deleteTag(tagId);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> toggleItemTag(String itemId, String tagId, bool attached) async {
    await _repo.setItemTag(itemId, tagId, attached: attached);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> saveCurrentAsSmartFilter(String name) async {
    final query = buildActiveFilter();
    await _repo.upsertSmartFilter(
      SmartFilterModel(id: '', name: name, query: query),
    );
    await _reloadAll();
    _flash('已保存智能检索「$name」');
  }

  Future<void> deleteSmartFilter(String id) async {
    await _repo.deleteSmartFilter(id);
    if (_activeSmartFilter?.id == id) {
      _scope = LibraryScope.all;
      _activeSmartFilter = null;
    }
    await _reloadAll();
    notifyListeners();
  }

  Future<void> addLink({
    required String srcItemId,
    required String dstItemId,
    required String label,
  }) async {
    await _repo.addDocLink(
      DocLinkModel(
        id: '',
        srcItemId: srcItemId,
        dstItemId: dstItemId,
        label: label,
      ),
    );
    await _reloadAll();
    _flash('已建立跨文献关联');
  }

  Future<void> deleteLink(String linkId) async {
    await _repo.deleteDocLink(linkId);
    await _reloadAll();
    notifyListeners();
  }

  // ---- Importers & Enrichment ----

  Future<LiteratureItem?> importPdf(
    String path, {
    bool fetchOnline = true,
  }) async {
    _isLoading = true;
    notifyListeners();
    try {
      final cols = _activeCollectionId != null
          ? [_activeCollectionId!]
          : <String>[];
      final item = await _repo.importPdf(
        path,
        collectionIds: cols,
        fetchOnline: fetchOnline,
      );
      _selectCreatedItem(item);
      await _reloadAll();
      _flash('已导入：${item.title}');
      return item;
    } catch (e) {
      _flash('导入 PDF 失败：$e');
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> enrichByDoi(String itemId, String doi) async {
    _isLoading = true;
    notifyListeners();
    try {
      await _repo.enrichByDoi(itemId, doi);
      await _reloadAll();
      _flash('已通过 Crossref DOI 更新元数据');
    } catch (e) {
      _flash('DOI 抓取失败：$e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> enrichByArxiv(String itemId, String arxivId) async {
    _isLoading = true;
    notifyListeners();
    try {
      await _repo.enrichByArxiv(itemId, arxivId);
      await _reloadAll();
      _flash('已通过 arXiv API 更新元数据');
    } catch (e) {
      _flash('arXiv 抓取失败：$e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> importBibtex(String bibtex) async {
    _isLoading = true;
    notifyListeners();
    try {
      final cols = _activeCollectionId != null
          ? [_activeCollectionId!]
          : <String>[];
      final imported = await _repo.importBibtex(bibtex, collectionIds: cols);
      if (imported.isNotEmpty) _selectCreatedItem(imported.first);
      await _reloadAll();
      _flash('已导入 ${imported.length} 条 BibTeX 文献');
    } catch (e) {
      _flash('BibTeX 解析失败：$e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<String> exportBibtex() => _repo.exportBibtex();

  Future<void> syncZotero({
    String? customDir,
    bool autoTriggered = false,
  }) async {
    if (_isSyncingZotero) return;
    _isSyncingZotero = true;
    notifyListeners();
    try {
      final summary = await _repo.syncZotero(
        zoteroDir: customDir ?? _detectedZoteroDir,
      );
      if (summary.zoteroDir.isNotEmpty) {
        _detectedZoteroDir = summary.zoteroDir;
      }
      final changed =
          summary.collectionsImported > 0 ||
          summary.itemsImported > 0 ||
          summary.itemsUpdated > 0 ||
          summary.tagsImported > 0 ||
          summary.pdfsAttached > 0;
      if (changed) {
        await _reloadAll();
        final prefix = autoTriggered ? '已自动同步 Zotero' : 'Zotero 同步完成';
        final updatePart = summary.itemsUpdated > 0
            ? '，更新 ${summary.itemsUpdated} 篇'
            : '';
        _flash(
          '$prefix：新增 ${summary.collectionsImported} 个分类、'
          '${summary.itemsImported} 篇文献、${summary.pdfsAttached} 份 PDF$updatePart',
        );
      } else if (!autoTriggered) {
        _flash('Zotero 文库已是最新（${summary.zoteroDir}）');
      }
    } catch (e) {
      if (!autoTriggered) {
        _flash('Zotero 同步失败：$e');
      } else {
        debugPrint('Auto Zotero sync error: $e');
      }
    } finally {
      _isSyncingZotero = false;
      notifyListeners();
    }
  }

  Future<void> importZoteroDirectory(String dirPath) =>
      syncZotero(customDir: dirPath, autoTriggered: false);

  String? resolvePdfPath(LiteratureItem item) =>
      _repo.resolvePdfPath(item.pdfSha256);

  List<CollectionModel> flattenCollections() {
    final out = <CollectionModel>[];
    void walk(List<CollectionTreeNode> nodes) {
      for (final n in nodes) {
        out.add(n.collection);
        walk(n.children);
      }
    }

    walk(_collectionTree);
    return out;
  }

  LiteratureItem? findItemById(String id) {
    for (final i in _allItems) {
      if (i.id == id) return i;
    }
    return null;
  }

  void _flash(String msg) {
    _statusMessage = msg;
    notifyListeners();
  }

  void clearStatusMessage() {
    _statusMessage = null;
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    super.dispose();
  }
}
