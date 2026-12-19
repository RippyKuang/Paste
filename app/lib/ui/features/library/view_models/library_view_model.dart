import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../../data/repositories/library_repository.dart';
import '../../../../data/services/file_manager.dart';
import '../../../../domain/models/library_models.dart';
import '../../../../domain/models/library_search.dart';
import 'library_citations.dart';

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
    this.onDemandFetchItem,
    this.revealFile = revealFileInFolder,
  }) : _repo = repository,
       citations = LibraryCitations(repository);

  final LibraryRepository _repo;
  final LibraryCitations citations;
  // Share one manual edge list across graph roots. getItemLinks scans that
  // same list, so requesting it separately for every neighbor is quadratic.
  Future<List<DocLinkModel>>? _graphLinks;
  Future<List<DocLinkModel>> graphLinks({bool refresh = false}) {
    if (refresh) _graphLinks = null;
    return _graphLinks ??= _repo.listDocLinks();
  }
  final ValueChanged<List<LiteratureItem>>? onCatalogReloaded;
  final Future<String?> Function(LiteratureItem item)? onDemandFetchItem;
  final Future<bool> Function(String path, String title) revealFile;

  List<CollectionTreeNode> _collectionTree = const [];
  List<CollectionTreeNode> get collectionTree => _collectionTree;

  List<LiteratureItem> _allItems = const [];
  List<LiteratureItem> get allItems => _allItems;
  Map<String, LiteratureItem> _byId = const {};
  LiteratureItem? findItemById(String id) => _byId[id];

  List<LiteratureItem> _trashedItems = const [];
  List<LiteratureItem> get trashedItems => _trashedItems;

  List<LiteratureItem> _items = const [];
  List<LiteratureItem> get items => _items;

  List<TagModel> _tags = const [];
  List<TagModel> get tags => _tags;
  Set<String> _usedTagIds = const {};
  bool isTagUsed(String id) => _usedTagIds.contains(id);
  bool get hasUnusedTags => _tags.any((t) => !isTagUsed(t.id));
  bool _showUnusedTags = false;
  bool get showUnusedTags => _showUnusedTags;

  void setShowUnusedTags(bool value) {
    _showUnusedTags = value && hasUnusedTags;
    notifyListeners();
  }

  List<SmartFilterModel> _smartFilters = const [];
  List<SmartFilterModel> get smartFilters => _smartFilters;

  LibraryScope _scope = LibraryScope.all;
  LibraryScope get scope => _scope;

  String? get emptySearchMessage {
    if (_scope == LibraryScope.recent) {
      return searchText.trim().isEmpty && _selectedTagIds.isEmpty
          ? '打开过的文献和独立笔记会按阅读顺序显示在这里'
          : '最近阅读中没有匹配的条目';
    }
    if (searchStatuses.isNotEmpty) return '没有符合筛选条件的文献';
    if (_search.keywords.isNotEmpty) return '没有匹配的条目';
    return null;
  }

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
    return _tags.where((t) {
      if (!_showUnusedTags && !isTagUsed(t.id)) return false;
      return q.isEmpty || t.name.toLowerCase().contains(q);
    }).toList();
  }

  LibrarySearch _search = LibrarySearch.empty;
  String get searchText => _search.raw;
  List<ReadingStatus> get searchStatuses =>
      _scope == LibraryScope.status && _activeStatus != null
      ? [_activeStatus!]
      : _search.statuses;

  LibrarySortField _sortField = LibrarySortField.year;
  bool _recentColumnSort = false;
  LibrarySortField? get sortField =>
      _scope == LibraryScope.recent && !_recentColumnSort ? null : _sortField;

  bool _sortAscending = false;
  bool get sortAscending => _sortAscending;

  bool _showInspector = false;
  bool get showInspector => _showInspector;

  Map<String, List<SearchHit>> _searchHitsByItem = const {};
  Map<String, List<SearchHit>> get searchHitsByItem => _searchHitsByItem;

  final Set<String> _selectedItemIds = {};
  bool _touchSelection = false;
  bool get touchSelecting => _touchSelection && selectedCount > 0;
  int get selectedCount => _selectedItemIds.length;
  bool isItemSelected(String id) => _selectedItemIds.contains(id);
  List<LiteratureItem> get selectedItems =>
      _items.where((item) => isItemSelected(item.id)).toList(growable: false);

  // Only single-item actions and the inspector have an unambiguous target.
  LiteratureItem? get selectedItem {
    if (selectedCount != 1) return null;
    for (final i in _items) {
      if (isItemSelected(i.id)) return i;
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
  bool _disposed = false;
  final _retrieving = <String>{};
  bool retrieving(String id) => _retrieving.contains(id);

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
    // A parent deletion or sync can remove the open folder indirectly.
    if (_scope == LibraryScope.collection &&
        !flattenCollections().any((c) => c.id == _activeCollectionId)) {
      _scope = LibraryScope.all;
      _activeCollectionId = null;
    } else if (_scope == LibraryScope.smartFilter) {
      _activeSmartFilter = _smartFilters
          .where((f) => f.id == _activeSmartFilter?.id)
          .firstOrNull;
      if (_activeSmartFilter == null) _scope = LibraryScope.all;
    }
    _allItems = await _repo.queryItems(const FilterQuery());
    _graphLinks = null;
    _byId = {for (final item in _allItems) item.id: item};
    // Use the whole live library, independent of search and folder filters.
    // A remote deletion must also release a now invisible selection.
    _usedTagIds = _allItems.expand((item) => item.tagIds).toSet();
    _selectedTagIds.retainAll(_usedTagIds);
    if (!hasUnusedTags) _showUnusedTags = false;
    _trashedItems = await _repo.listTrashedItems();
    await _runCurrentQuery(refreshLinks: true);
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
    final keywords = _search.keywords;
    if (_scope == LibraryScope.smartFilter && _activeSmartFilter != null) {
      final base = _activeSmartFilter!.query;
      return FilterQuery(
        text: keywords.isNotEmpty ? keywords : base.text,
        collectionId: base.collectionId,
        includeSubcollections: base.includeSubcollections,
        tagIds: {...base.tagIds, ..._selectedTagIds}.toList(),
        statuses: searchStatuses.isEmpty ? base.statuses : searchStatuses,
        starredOnly: base.starredOnly,
        yearFrom: base.yearFrom,
        yearTo: base.yearTo,
        unfiledOnly: base.unfiledOnly,
      );
    }
    return FilterQuery(
      text: keywords.isNotEmpty ? keywords : null,
      collectionId: _scope == LibraryScope.collection
          ? _activeCollectionId
          : null,
      includeSubcollections: true,
      tagIds: _selectedTagIds.toList(),
      statuses: searchStatuses,
      starredOnly: _scope == LibraryScope.starred ? true : null,
      unfiledOnly: _scope == LibraryScope.unfiled ? true : null,
    );
  }

  Future<void> _runCurrentQuery({bool refreshLinks = false}) async {
    if (_scope == LibraryScope.trash) {
      var list = List<LiteratureItem>.from(_trashedItems);
      final q = _search.keywords.toLowerCase();
      final statuses = searchStatuses;
      if (statuses.isNotEmpty) {
        list.removeWhere(
          (i) => i.isStandaloneNote || !statuses.contains(i.readingStatus),
        );
      }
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
      final matches = searchText.trim().isEmpty && _selectedTagIds.isEmpty
          ? _allItems
          : await _repo.queryItems(buildActiveFilter());
      final byId = {for (final item in matches) item.id: item};
      final recent = [for (final id in _repo.recentItemIds()) ?byId[id]];
      _items = _recentColumnSort ? _sortItems(recent) : recent;
      await _updateSearchHits();
    } else {
      final filter = buildActiveFilter();
      final queried = await _repo.queryItems(filter);
      _items = _sortItems(switch (_scope) {
        LibraryScope.notes => queried.where((i) => i.isStandaloneNote),
        _ => queried,
      });
      await _updateSearchHits();
    }

    // A toolbar action must never operate on a hidden row from another view.
    if (_selectedItemIds.isNotEmpty) {
      final previousCount = selectedCount;
      _selectedItemIds.retainAll(_items.map((i) => i.id));
      if (selectedCount == 0) _touchSelection = false;
      if (refreshLinks || selectedCount != previousCount) {
        await _refreshSelectedItemLinks();
      }
    }
  }

  Future<void> _updateSearchHits() async {
    if (_search.keywords.isNotEmpty) {
      final hits = await _repo.fullTextSearch(_search.keywords, limit: 80);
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
    if (sortField == field) {
      _sortAscending = !_sortAscending;
    } else {
      _sortField = field;
      _sortAscending =
          field == LibrarySortField.title ||
          field == LibrarySortField.creator ||
          field == LibrarySortField.venue;
    }
    if (_scope == LibraryScope.recent) _recentColumnSort = true;
    _items = _sortItems(_items);
    notifyListeners();
  }

  void toggleInspector([bool? visible]) {
    _showInspector = visible ?? !_showInspector;
    notifyListeners();
  }

  void setScopeAll() => _setLibraryScope(LibraryScope.all);
  void setScopeRecent() {
    _recentColumnSort = false;
    _setLibraryScope(LibraryScope.recent);
  }

  void recordRead(String id) {
    try {
      _repo.recordRead(id);
    } catch (error) {
      // A local history write should never prevent opening the paper.
      debugPrint('Could not record recent read: $error');
      return;
    }
    if (_scope == LibraryScope.recent) {
      _recentColumnSort = false;
      unawaited(_refreshQuery());
    }
  }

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

  void setScopeStatus(ReadingStatus? status) {
    // Mobile shortcuts, including “全部”, replace any typed status.
    if (_search.statuses.isNotEmpty) {
      _search = LibrarySearch.parse(_search.keywords);
    }
    _scope = status == null ? LibraryScope.all : LibraryScope.status;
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

  void setSearchStatus(ReadingStatus? status) {
    if (_scope == LibraryScope.status && status == null) {
      setScopeAll();
      return;
    }
    final keywords = _search.keywords;
    setSearchText(status == null ? keywords : '${status.label} $keywords');
  }

  void setSearchText(String text) {
    _search = LibrarySearch.parse(text);
    if (_scope == LibraryScope.status && _search.statuses.isNotEmpty) {
      _scope = LibraryScope.all;
      _activeStatus = null;
    }
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 120), _refreshQuery);
    notifyListeners();
  }

  Future<void> _refreshQuery() async {
    await _runCurrentQuery();
    notifyListeners();
  }

  void beginTouchSelection(String id) {
    if (!touchSelecting) {
      _selectedItemIds.clear();
    }
    _touchSelection = true;
    _selectedItemIds.add(id);
    _selectedItemLinks = const ItemLinks();
    notifyListeners();
  }

  void selectAllVisible() {
    _selectedItemIds.addAll(_items.map((i) => i.id));
    _selectedItemLinks = const ItemLinks();
    notifyListeners();
  }

  Future<void> selectItem(String? itemId, {bool toggle = false}) async {
    if (!toggle || itemId == null) _touchSelection = false;
    if (!toggle || itemId == null) _selectedItemIds.clear();
    if (itemId != null && !_selectedItemIds.add(itemId)) {
      _selectedItemIds.remove(itemId);
    }
    if (selectedCount == 0) _touchSelection = false;
    await _refreshSelectedItemLinks();
    notifyListeners();
  }

  Future<void> _refreshSelectedItemLinks() async {
    _selectedItemLinks = const ItemLinks();
    if (selectedCount != 1) return;
    final id = _selectedItemIds.single;
    final links = await _repo.getItemLinks(id);
    if (selectedCount == 1 && isItemSelected(id)) _selectedItemLinks = links;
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

  Future<void> setCollectionColor(String id, String color) async {
    final col = flattenCollections().where((c) => c.id == id).firstOrNull;
    if (col == null || col.color.toUpperCase() == color) return;
    await _repo.renameCollection(id, col.name, color: color);
    _collectionTree = await _repo.getCollectionTree();
    notifyListeners();
  }

  Future<void> moveCollection(String id, String? newParentId) async {
    await _repo.moveCollection(id, newParentId);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> deleteCollection(String id) async {
    await _repo.deleteCollection(id);
    await _reloadAll();
    notifyListeners();
  }

  // ---- Item Mutations & Many-to-Many ----

  // Refresh just once per action, including after a partially completed batch.
  Future<void> _updateItems(
    Iterable<String> itemIds,
    Future<void> Function(String) update, {
    String? message,
  }) async {
    final ids = itemIds.toSet();
    if (ids.isEmpty) return;
    try {
      for (final id in ids) {
        await update(id);
      }
      if (message != null) _statusMessage = message;
    } finally {
      await _reloadAll();
      notifyListeners();
    }
  }

  Future<void> toggleItemCollection(
    String itemId,
    String collectionId,
    bool member,
  ) => setItemsCollection([itemId], collectionId, member);

  Future<void> setItemsCollection(
    Iterable<String> itemIds,
    String collectionId,
    bool member,
  ) => _updateItems(
    itemIds,
    (id) => _repo.setItemCollection(id, collectionId, member: member),
    message: member ? '已归入分类（逻辑引用，未复制 PDF）' : '已从该分类移除',
  );

  Future<void> setItemReadingStatus(String itemId, ReadingStatus status) =>
      setItemsReadingStatus([itemId], status);

  Future<void> setItemsReadingStatus(
    Iterable<String> ids,
    ReadingStatus status,
  ) => _updateItems(ids, (id) => _repo.setItemReadingStatus(id, status));

  Future<void> setItemStarred(String itemId, bool starred) =>
      setItemsStarred([itemId], starred);

  Future<void> setItemsStarred(Iterable<String> ids, bool starred) =>
      _updateItems(ids, (id) => _repo.setItemStarred(id, starred));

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
    _touchSelection = false;
    _selectedItemIds
      ..clear()
      ..add(item.id);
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
    _search = LibrarySearch.empty;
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

  Future<void> deleteItem(String itemId) => deleteItems([itemId]);

  Future<void> deleteItems(Iterable<String> ids) =>
      _updateItems(ids, _repo.deleteItem, message: '已移入回收站');

  Future<void> restoreItem(String itemId) => restoreItems([itemId]);

  Future<void> restoreItems(Iterable<String> ids) =>
      _updateItems(ids, _repo.restoreItem, message: '已从回收站还原');

  Future<void> permanentDeleteItem(String itemId) =>
      permanentDeleteItems([itemId]);

  Future<void> permanentDeleteItems(Iterable<String> ids) {
    // A sync may have restored some items while the dialog was open.
    final trashed = _trashedItems.map((item) => item.id).toSet();
    return _updateItems(
      ids.where(trashed.contains),
      _repo.permanentDeleteItem,
      message: '已彻底删除条目',
    );
  }

  Future<void> attachPdfToItem(String itemId, String pdfPath) async {
    _isLoading = true;
    notifyListeners();
    try {
      final linked = await _repo.attachPdf(itemId, pdfPath);
      await _reloadAll();
      if (linked.authors.isEmpty &&
          (linked.arxivId != null || linked.doi != null)) {
        unawaited(retrieveMetadata(itemId, automatic: true));
      }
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

  Future<void> deleteTag(String tagId) => deleteTags([tagId]);

  Future<void> deleteTags(Iterable<String> ids) =>
      _updateItems(ids, (id) async {
        await _repo.deleteTag(id);
        _selectedTagIds.remove(id);
      });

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

  Future<void> renameSmartFilter(String id, String name) async {
    final current = _smartFilters.where((f) => f.id == id).firstOrNull;
    if (current == null || current.name == name) return;
    await _repo.upsertSmartFilter(
      SmartFilterModel(
        id: current.id,
        name: name,
        icon: current.icon,
        query: current.query,
        sortOrder: current.sortOrder,
      ),
    );
    await _reloadAll();
    notifyListeners();
  }

  Future<void> deleteSmartFilter(String id) async {
    await _repo.deleteSmartFilter(id);
    await _reloadAll();
    notifyListeners();
  }

  Future<void> addLink({
    required String srcItemId,
    required String dstItemId,
    required String label,
  }) async {
    if (srcItemId == dstItemId ||
        !_byId.containsKey(srcItemId) ||
        !_byId.containsKey(dstItemId)) {
      return;
    }
    await _repo.addDocLink(
      DocLinkModel(
        id: '',
        srcItemId: srcItemId,
        dstItemId: dstItemId,
        label: label,
      ),
    );
    _graphLinks = null;
    await _refreshSelectedItemLinks();
    _flash('已建立跨文献关联');
  }

  Future<void> deleteLink(String linkId) async {
    await _repo.deleteDocLink(linkId);
    _graphLinks = null;
    await _refreshSelectedItemLinks();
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
        fetchOnline: false,
      );
      _selectCreatedItem(item);
      await _reloadAll();
      _flash('已导入：${item.title}');
      if (fetchOnline && (item.arxivId != null || item.doi != null)) {
        unawaited(retrieveMetadata(item.id, automatic: true));
      }
      return item;
    } catch (e) {
      _flash('导入 PDF 失败：$e');
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> retrieveMetadata(String itemId, {bool automatic = false}) async {
    if (_disposed || !_retrieving.add(itemId)) return;
    notifyListeners();
    try {
      await _repo.retrieveMetadata(itemId, automatic: automatic);
      if (_disposed) return;
      await _reloadAll();
      if (!automatic && !_disposed) _flash('已更新论文元数据');
    } catch (e) {
      if (!automatic && !_disposed) _flash('未能检索元数据，请检查 DOI、arXiv 编号或网络连接');
    } finally {
      _retrieving.remove(itemId);
      if (!_disposed) notifyListeners();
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

  Future<void> showPdfInFolder(LiteratureItem item) async {
    if (item.deleted || !item.hasPdfAttachment) return;
    String? path;
    try {
      path = resolvePdfPath(item) ?? await onDemandFetchItem?.call(item);
    } catch (_) {
      if (!_disposed) _flash('无法获取 PDF，请检查网络和同步设置');
      return;
    }
    if (_disposed) return;
    if (path == null) {
      _flash('本机没有这篇论文的 PDF，请检查同步设置');
      return;
    }
    try {
      if (await revealFile(path, item.title)) return;
    } catch (_) {
      // The system may have no file manager capable of opening this folder.
    }
    if (!_disposed) _flash('无法打开文件目录，请检查系统文件管理器');
  }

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

  void _flash(String msg) {
    _statusMessage = msg;
    notifyListeners();
  }

  void clearStatusMessage() {
    _statusMessage = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    citations.dispose();
    super.dispose();
  }
}
