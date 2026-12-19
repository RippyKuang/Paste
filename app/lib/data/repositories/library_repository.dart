import '../../domain/models/library_models.dart';
import '../services/paste_ffi_service.dart';

class LibraryRepository {
  LibraryRepository({required this._ffi});

  final PasteFfiService _ffi;

  void recordRead(String id) => _ffi.invoke('record_read', {'id': id});

  List<String> recentItemIds() =>
      (_ffi.invoke('recent_item_ids') as List<dynamic>).cast<String>();

  Future<List<CollectionTreeNode>> getCollectionTree() async {
    final raw = _ffi.invoke('get_collection_tree') as List<dynamic>;
    return raw
        .map((e) => CollectionTreeNode.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<CollectionModel> createCollection({
    String? parentId,
    required String name,
    String icon = 'folder',
    String color = '#4338CA',
    int sortOrder = 0,
  }) async {
    final raw =
        _ffi.invoke('create_collection', {
              'parentId': ?parentId,
              'name': name,
              'icon': icon,
              'color': color,
              'sortOrder': sortOrder,
            })
            as Map<String, dynamic>;
    return CollectionModel.fromJson(raw);
  }

  Future<void> renameCollection(
    String id,
    String name, {
    String? color,
  }) async {
    _ffi.invoke('rename_collection', {
      'id': id,
      'name': name,
      'color': ?color,
    });
  }

  Future<void> moveCollection(String id, String? newParentId) async {
    _ffi.invoke('move_collection', {'id': id, 'newParentId': newParentId});
  }

  Future<void> deleteCollection(String id) async {
    _ffi.invoke('delete_collection', {'id': id});
  }

  Future<List<LiteratureItem>> queryItems(FilterQuery filter) async {
    final raw = _ffi.invoke('query_items', filter.toJson()) as List<dynamic>;
    return raw
        .map((e) => LiteratureItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<LiteratureItem?> getItem(String id) async {
    final raw = _ffi.invoke('get_item', {'id': id});
    if (raw == null) return null;
    return LiteratureItem.fromJson(raw as Map<String, dynamic>);
  }

  Future<LiteratureItem> upsertItem(LiteratureItem item) async {
    final raw = _ffi.invoke('upsert_item', item.toJson()) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  Future<void> deleteItem(String id) async {
    _ffi.invoke('delete_item', {'id': id});
  }

  Future<List<LiteratureItem>> listTrashedItems() async {
    final raw = _ffi.invoke('list_trashed_items') as List<dynamic>;
    return raw
        .map((e) => LiteratureItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> restoreItem(String id) async {
    _ffi.invoke('restore_item', {'id': id});
  }

  Future<void> permanentDeleteItem(String id) async {
    _ffi.invoke('permanent_delete_item', {'id': id});
  }

  Future<LiteratureItem> attachPdf(String itemId, String path) async {
    final raw = await _ffi.invokeInBackground('attach_pdf', {
      'itemId': itemId,
      'path': path,
    }) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  Future<List<LiteratureItem>> createByIdentifier(
    String identifier, {
    List<String> collectionIds = const [],
  }) async {
    final raw = await _ffi.invokeInBackground('create_by_identifier', {
      'identifier': identifier,
      'collectionIds': collectionIds,
    }) as List<dynamic>;
    return raw
        .map((e) => LiteratureItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> setItemCollection(
    String itemId,
    String collectionId, {
    required bool member,
  }) async {
    _ffi.invoke('set_item_collection', {
      'itemId': itemId,
      'collectionId': collectionId,
      'member': member,
    });
  }

  Future<void> setItemReadingStatus(String itemId, ReadingStatus status) async {
    _ffi.invoke('set_item_reading_status', {
      'itemId': itemId,
      'status': status.wireValue,
    });
  }

  Future<void> setItemStarred(String itemId, bool starred) async {
    _ffi.invoke('set_item_starred', {'itemId': itemId, 'starred': starred});
  }

  Future<List<TagModel>> listTags() async {
    final raw = _ffi.invoke('list_tags') as List<dynamic>;
    return raw.map((e) => TagModel.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<TagModel> upsertTag(TagModel tag) async {
    final raw = _ffi.invoke('upsert_tag', tag.toJson()) as Map<String, dynamic>;
    return TagModel.fromJson(raw);
  }

  Future<void> deleteTag(String id) async {
    _ffi.invoke('delete_tag', {'id': id});
  }

  Future<void> setItemTag(
    String itemId,
    String tagId, {
    required bool attached,
  }) async {
    _ffi.invoke('set_item_tag', {
      'itemId': itemId,
      'tagId': tagId,
      'attached': attached,
    });
  }

  Future<List<SmartFilterModel>> listSmartFilters() async {
    final raw = _ffi.invoke('list_smart_filters') as List<dynamic>;
    return raw
        .map((e) => SmartFilterModel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<SmartFilterModel> upsertSmartFilter(SmartFilterModel filter) async {
    final raw =
        _ffi.invoke('upsert_smart_filter', filter.toJson())
            as Map<String, dynamic>;
    return SmartFilterModel.fromJson(raw);
  }

  Future<void> deleteSmartFilter(String id) async {
    _ffi.invoke('delete_smart_filter', {'id': id});
  }

  Future<List<SearchHit>> fullTextSearch(String query, {int limit = 50}) async {
    final raw =
        _ffi.invoke('full_text_search', {'query': query, 'limit': limit})
            as List<dynamic>;
    return raw
        .map((e) => SearchHit.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<CitationBatch> libraryCitations({Map<String, String>? texts}) async {
    final raw = await _ffi.invokeInBackground('library_citations', {
      'texts': ?texts,
    });
    return CitationBatch.fromJson(raw as Map<String, dynamic>);
  }

  Future<List<DocLinkModel>> listDocLinks() async {
    final raw = await _ffi.invokeInBackground('list_doc_links', {});
    return (raw as List)
        .cast<Map<String, dynamic>>()
        .map(DocLinkModel.fromJson)
        .toList();
  }

  Future<ItemLinks> getItemLinks(String itemId) async {
    final raw =
        _ffi.invoke('get_item_links', {'itemId': itemId})
            as Map<String, dynamic>;
    return ItemLinks.fromJson(raw);
  }

  Future<DocLinkModel> addDocLink(DocLinkModel link) async {
    final raw = _ffi.invoke('add_doc_link', link.toJson()) as Map<String, dynamic>;
    return DocLinkModel.fromJson(raw);
  }

  Future<void> deleteDocLink(String id) async {
    _ffi.invoke('delete_doc_link', {'id': id});
  }

  Future<LiteratureItem> importPdf(
    String path, {
    List<String> collectionIds = const [],
    bool fetchOnline = true,
  }) async {
    final raw = await _ffi.invokeInBackground('import_pdf', {
      'path': path,
      'collectionIds': collectionIds,
      'fetchOnline': fetchOnline,
    }) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw['item'] as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> saveBrowserCapture(
    Map<String, dynamic> article, {
    String? pdfPath,
  }) async {
    return await _ffi.invokeInBackground('save_browser_capture', {
      'article': article,
      'pdfPath': ?pdfPath,
    }) as Map<String, dynamic>;
  }

  Future<LiteratureItem> retrieveMetadata(
    String itemId, {
    bool automatic = false,
  }) async {
    final raw = await _ffi.invokeInBackground('retrieve_metadata', {
      'itemId': itemId,
      'automatic': automatic,
    }) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  Future<LiteratureItem> enrichByDoi(String itemId, String doi) async {
    final raw = await _ffi.invokeInBackground('enrich_by_doi', {
      'itemId': itemId,
      'doi': doi,
    }) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  Future<LiteratureItem> enrichByArxiv(String itemId, String arxivId) async {
    final raw = await _ffi.invokeInBackground('enrich_by_arxiv', {
      'itemId': itemId,
      'arxivId': arxivId,
    }) as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  Future<List<LiteratureItem>> importBibtex(
    String bibtex, {
    List<String> collectionIds = const [],
  }) async {
    final raw =
        _ffi.invoke('import_bibtex', {
              'bibtex': bibtex,
              'collectionIds': collectionIds,
            })
            as List<dynamic>;
    return raw
        .map((e) => LiteratureItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<String> exportBibtex() async {
    final raw = _ffi.invoke('export_bibtex') as Map<String, dynamic>;
    return (raw['bibtex'] as String?) ?? '';
  }

  Future<ZoteroDetectInfo> detectZotero() async {
    final raw = _ffi.invoke('detect_zotero') as Map<String, dynamic>;
    return ZoteroDetectInfo.fromJson(raw);
  }

  Future<ZoteroImportSummary> syncZotero({String? zoteroDir}) async {
    final raw =
        _ffi.invoke('sync_zotero', {'zoteroDir': ?zoteroDir})
            as Map<String, dynamic>;
    return ZoteroImportSummary.fromJson(raw);
  }

  Future<ZoteroImportSummary> importZoteroDirectory(String zoteroDir) async {
    final raw =
        _ffi.invoke('import_zotero', {'zoteroDir': zoteroDir})
            as Map<String, dynamic>;
    return ZoteroImportSummary.fromJson(raw);
  }

  Future<LiteratureItem> seedDemoWorkspace() async {
    final raw = _ffi.invoke('seed_demo_workspace') as Map<String, dynamic>;
    return LiteratureItem.fromJson(raw);
  }

  String? resolvePdfPath(String? pdfSha256) {
    if (pdfSha256 == null || pdfSha256.isEmpty) return null;
    final raw =
        _ffi.invoke('get_blob_path', {'kind': 'pdf', 'sha256': pdfSha256})
            as Map<String, dynamic>;
    return raw['exists'] == true ? raw['path'] as String : null;
  }

  String? resolveImagePath(String sha256, String ext) {
    final raw =
        _ffi.invoke('get_blob_path', {
              'kind': 'img',
              'sha256': sha256,
              'ext': ext,
            })
            as Map<String, dynamic>;
    return raw['exists'] == true ? raw['path'] as String : null;
  }
}
