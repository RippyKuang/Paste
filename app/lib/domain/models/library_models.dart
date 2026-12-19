enum ItemType {
  article,
  inproceedings,
  preprint,
  book,
  thesis,
  report,
  note,
  misc;

  String get wireValue => name;

  String get label => switch (this) {
    ItemType.article => 'Journal Article',
    ItemType.inproceedings => 'Conference',
    ItemType.preprint => 'Preprint',
    ItemType.book => 'Book',
    ItemType.thesis => 'Thesis',
    ItemType.report => 'Tech Report',
    ItemType.note => '独立笔记',
    ItemType.misc => 'Misc',
  };

  static ItemType fromWire(String? raw) {
    return ItemType.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => ItemType.article,
    );
  }
}

enum ReadingStatus {
  unread,
  reading,
  read,
  reproducing,
  reproduced;

  String get wireValue => name;

  String get label => switch (this) {
    ReadingStatus.unread => '未读',
    ReadingStatus.reading => '精读中',
    ReadingStatus.read => '已读',
    ReadingStatus.reproducing => '复现中',
    ReadingStatus.reproduced => '已复现',
  };

  static ReadingStatus fromWire(String? raw) {
    return ReadingStatus.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => ReadingStatus.unread,
    );
  }
}

class Author {
  const Author({required this.given, required this.family});

  final String given;
  final String family;

  String get displayName {
    if (given.isEmpty) return family;
    if (family.isEmpty) return given;
    return '$given $family';
  }

  factory Author.fromJson(Map<String, dynamic> json) => Author(
    given: (json['given'] as String?) ?? '',
    family: (json['family'] as String?) ?? '',
  );

  Map<String, dynamic> toJson() => {'given': given, 'family': family};
}

class LiteratureItem {
  const LiteratureItem({
    required this.id,
    this.pdfSha256,
    this.pageCount = 0,
    this.citekey = '',
    this.itemType = ItemType.article,
    required this.title,
    this.authors = const [],
    this.year,
    this.venue = '',
    this.doi,
    this.arxivId,
    this.abstractText = '',
    this.url,
    this.readingStatus = ReadingStatus.unread,
    this.starred = false,
    this.rating = 0,
    this.extraBibtex = '',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.deleted = false,
    this.collectionIds = const [],
    this.tagIds = const [],
  });

  final String id;
  final String? pdfSha256;
  final int pageCount;
  final String citekey;
  final ItemType itemType;
  final String title;
  final List<Author> authors;
  final int? year;
  final String venue;
  final String? doi;
  final String? arxivId;
  final String abstractText;
  final String? url;
  final ReadingStatus readingStatus;
  final bool starred;
  final int rating;
  final String extraBibtex;
  final int createdAt;
  final int updatedAt;
  final bool deleted;
  final List<String> collectionIds;
  final List<String> tagIds;

  bool get isStandaloneNote => itemType == ItemType.note;
  bool get hasPdfAttachment =>
      !isStandaloneNote && pdfSha256?.isNotEmpty == true;

  String get authorsDisplay {
    if (authors.isEmpty) return 'Unknown Author';
    if (authors.length <= 3) {
      return authors.map((a) => a.displayName).join(', ');
    }
    return '${authors.first.displayName} et al.';
  }

  /// Compact Zotero-style creator display: `Rao`, `Mellinger 和 Kumar`, `Zhou 等`.
  String get zoteroCreatorDisplay {
    if (authors.isEmpty) return '';
    String shortName(Author a) =>
        a.family.trim().isNotEmpty ? a.family.trim() : a.displayName.trim();
    if (authors.length == 1) return shortName(authors[0]);
    if (authors.length == 2) {
      return '${shortName(authors[0])} 和 ${shortName(authors[1])}';
    }
    return '${shortName(authors[0])} 等';
  }

  LiteratureItem copyWith({
    String? id,
    String? pdfSha256,
    int? pageCount,
    String? citekey,
    ItemType? itemType,
    String? title,
    List<Author>? authors,
    int? year,
    bool clearYear = false,
    String? venue,
    String? doi,
    bool clearDoi = false,
    String? arxivId,
    bool clearArxivId = false,
    String? abstractText,
    String? url,
    ReadingStatus? readingStatus,
    bool? starred,
    int? rating,
    String? extraBibtex,
    int? createdAt,
    int? updatedAt,
    bool? deleted,
    List<String>? collectionIds,
    List<String>? tagIds,
  }) {
    return LiteratureItem(
      id: id ?? this.id,
      pdfSha256: pdfSha256 ?? this.pdfSha256,
      pageCount: pageCount ?? this.pageCount,
      citekey: citekey ?? this.citekey,
      itemType: itemType ?? this.itemType,
      title: title ?? this.title,
      authors: authors ?? this.authors,
      year: clearYear ? null : year ?? this.year,
      venue: venue ?? this.venue,
      doi: clearDoi ? null : doi ?? this.doi,
      arxivId: clearArxivId ? null : arxivId ?? this.arxivId,
      abstractText: abstractText ?? this.abstractText,
      url: url ?? this.url,
      readingStatus: readingStatus ?? this.readingStatus,
      starred: starred ?? this.starred,
      rating: rating ?? this.rating,
      extraBibtex: extraBibtex ?? this.extraBibtex,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deleted: deleted ?? this.deleted,
      collectionIds: collectionIds ?? this.collectionIds,
      tagIds: tagIds ?? this.tagIds,
    );
  }

  factory LiteratureItem.fromJson(Map<String, dynamic> json) => LiteratureItem(
    id: json['id'] as String,
    pdfSha256: json['pdfSha256'] as String?,
    pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
    citekey: (json['citekey'] as String?) ?? '',
    itemType: ItemType.fromWire(json['itemType'] as String?),
    title: (json['title'] as String?) ?? 'Untitled',
    authors: ((json['authors'] as List<dynamic>?) ?? const [])
        .map((e) => Author.fromJson(e as Map<String, dynamic>))
        .toList(),
    year: (json['year'] as num?)?.toInt(),
    venue: (json['venue'] as String?) ?? '',
    doi: json['doi'] as String?,
    arxivId: json['arxivId'] as String?,
    abstractText: (json['abstractText'] as String?) ?? '',
    url: json['url'] as String?,
    readingStatus: ReadingStatus.fromWire(json['readingStatus'] as String?),
    starred: (json['starred'] as bool?) ?? false,
    rating: (json['rating'] as num?)?.toInt() ?? 0,
    extraBibtex: (json['extraBibtex'] as String?) ?? '',
    createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    deleted: (json['deleted'] as bool?) ?? false,
    collectionIds: ((json['collectionIds'] as List<dynamic>?) ?? const [])
        .cast<String>(),
    tagIds: ((json['tagIds'] as List<dynamic>?) ?? const []).cast<String>(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'pdfSha256': pdfSha256,
    'pageCount': pageCount,
    'citekey': citekey,
    'itemType': itemType.wireValue,
    'title': title,
    'authors': authors.map((a) => a.toJson()).toList(),
    'year': year,
    'venue': venue,
    'doi': doi,
    'arxivId': arxivId,
    'abstractText': abstractText,
    'url': url,
    'readingStatus': readingStatus.wireValue,
    'starred': starred,
    'rating': rating,
    'extraBibtex': extraBibtex,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'deleted': deleted,
    'collectionIds': collectionIds,
    'tagIds': tagIds,
  };
}

class CollectionModel {
  const CollectionModel({
    required this.id,
    this.parentId,
    required this.name,
    this.icon = 'folder',
    this.color = '#4338CA',
    this.sortOrder = 0,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  final String id;
  final String? parentId;
  final String name;
  final String icon;
  final String color;
  final int sortOrder;
  final int createdAt;
  final int updatedAt;

  factory CollectionModel.fromJson(Map<String, dynamic> json) =>
      CollectionModel(
        id: json['id'] as String,
        parentId: json['parentId'] as String?,
        name: (json['name'] as String?) ?? 'Untitled',
        icon: (json['icon'] as String?) ?? 'folder',
        color: (json['color'] as String?) ?? '#4338CA',
        sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

class CollectionTreeNode {
  const CollectionTreeNode({
    required this.collection,
    required this.itemCount,
    required this.children,
  });

  final CollectionModel collection;
  final int itemCount;
  final List<CollectionTreeNode> children;

  factory CollectionTreeNode.fromJson(Map<String, dynamic> json) =>
      CollectionTreeNode(
        collection: CollectionModel.fromJson(
          json['collection'] as Map<String, dynamic>,
        ),
        itemCount: (json['itemCount'] as num?)?.toInt() ?? 0,
        children: ((json['children'] as List<dynamic>?) ?? const [])
            .map((e) => CollectionTreeNode.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class TagModel {
  const TagModel({
    required this.id,
    required this.name,
    this.color = '#64748B',
  });

  final String id;
  final String name;
  final String color;

  factory TagModel.fromJson(Map<String, dynamic> json) => TagModel(
    id: json['id'] as String,
    name: (json['name'] as String?) ?? '',
    color: (json['color'] as String?) ?? '#64748B',
  );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color};
}

class FilterQuery {
  const FilterQuery({
    this.text,
    this.collectionId,
    this.includeSubcollections = true,
    this.tagIds = const [],
    this.statuses = const [],
    this.starredOnly,
    this.yearFrom,
    this.yearTo,
    this.unfiledOnly,
  });

  final String? text;
  final String? collectionId;
  final bool includeSubcollections;
  final List<String> tagIds;
  final List<ReadingStatus> statuses;
  final bool? starredOnly;
  final int? yearFrom;
  final int? yearTo;
  final bool? unfiledOnly;

  factory FilterQuery.fromJson(Map<String, dynamic> json) => FilterQuery(
    text: json['text'] as String?,
    collectionId: json['collectionId'] as String?,
    includeSubcollections: (json['includeSubcollections'] as bool?) ?? true,
    tagIds: ((json['tagIds'] as List<dynamic>?) ?? const []).cast<String>(),
    statuses: ((json['statuses'] as List<dynamic>?) ?? const [])
        .map((e) => ReadingStatus.fromWire(e as String?))
        .toList(),
    starredOnly: json['starredOnly'] as bool?,
    yearFrom: (json['yearFrom'] as num?)?.toInt(),
    yearTo: (json['yearTo'] as num?)?.toInt(),
    unfiledOnly: json['unfiledOnly'] as bool?,
  );

  Map<String, dynamic> toJson() => {
    if (text != null && text!.trim().isNotEmpty) 'text': text,
    if (collectionId != null) 'collectionId': collectionId,
    'includeSubcollections': includeSubcollections,
    'tagIds': tagIds,
    'statuses': statuses.map((s) => s.wireValue).toList(),
    if (starredOnly != null) 'starredOnly': starredOnly,
    if (yearFrom != null) 'yearFrom': yearFrom,
    if (yearTo != null) 'yearTo': yearTo,
    if (unfiledOnly != null) 'unfiledOnly': unfiledOnly,
  };
}

class SmartFilterModel {
  const SmartFilterModel({
    required this.id,
    required this.name,
    this.icon = 'filter',
    required this.query,
    this.sortOrder = 0,
  });

  final String id;
  final String name;
  final String icon;
  final FilterQuery query;
  final int sortOrder;

  factory SmartFilterModel.fromJson(Map<String, dynamic> json) =>
      SmartFilterModel(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? 'Saved Filter',
        icon: (json['icon'] as String?) ?? 'filter',
        query: FilterQuery.fromJson(
          (json['query'] as Map<String, dynamic>?) ?? const {},
        ),
        sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'icon': icon,
    'query': query.toJson(),
    'sortOrder': sortOrder,
  };
}

/// PDF references are inferred locally and are independent of editable links.
class CitationBatch {
  CitationBatch.fromJson(Map<String, dynamic> json)
    : pending = (json['pending'] as List).cast<String>().toSet(),
      noReferences = (json['noReferences'] as List).cast<String>().toSet(),
      edges = [
        for (final edge in json['edges'] as List)
          (
            source: edge['sourceId'] as String,
            target: edge['targetId'] as String,
            via: edge['via'] as String,
          ),
      ];

  final Set<String> pending;
  final Set<String> noReferences;
  final List<({String source, String target, String via})> edges;
}

class DocLinkModel {
  const DocLinkModel({
    required this.id,
    required this.srcItemId,
    this.srcBlockId,
    required this.dstItemId,
    this.dstPage,
    this.label = '',
    this.createdAt = 0,
  });

  final String id;
  final String srcItemId;
  final String? srcBlockId;
  final String dstItemId;
  final int? dstPage;
  final String label;
  final int createdAt;

  factory DocLinkModel.fromJson(Map<String, dynamic> json) => DocLinkModel(
    id: json['id'] as String,
    srcItemId: json['srcItemId'] as String,
    srcBlockId: json['srcBlockId'] as String?,
    dstItemId: json['dstItemId'] as String,
    dstPage: (json['dstPage'] as num?)?.toInt(),
    label: (json['label'] as String?) ?? '',
    createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'srcItemId': srcItemId,
    'srcBlockId': srcBlockId,
    'dstItemId': dstItemId,
    'dstPage': dstPage,
    'label': label,
    'createdAt': createdAt,
  };
}

class ItemLinks {
  const ItemLinks({this.outgoing = const [], this.backlinks = const []});

  final List<DocLinkModel> outgoing;
  final List<DocLinkModel> backlinks;

  factory ItemLinks.fromJson(Map<String, dynamic> json) => ItemLinks(
    outgoing: ((json['outgoing'] as List<dynamic>?) ?? const [])
        .map((e) => DocLinkModel.fromJson(e as Map<String, dynamic>))
        .toList(),
    backlinks: ((json['backlinks'] as List<dynamic>?) ?? const [])
        .map((e) => DocLinkModel.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

class SearchHit {
  const SearchHit({
    required this.itemId,
    required this.source,
    this.blockId,
    this.pageIndex,
    required this.snippet,
    required this.score,
  });

  final String itemId;
  final String source;
  final String? blockId;
  final int? pageIndex;
  final String snippet;
  final double score;

  factory SearchHit.fromJson(Map<String, dynamic> json) => SearchHit(
    itemId: json['itemId'] as String,
    source: (json['source'] as String?) ?? 'library',
    blockId: json['blockId'] as String?,
    pageIndex: (json['pageIndex'] as num?)?.toInt(),
    snippet: (json['snippet'] as String?) ?? '',
    score: (json['score'] as num?)?.toDouble() ?? 0.0,
  );
}

class ZoteroDetectInfo {
  const ZoteroDetectInfo({
    required this.found,
    this.path,
    this.attachmentBaseDir,
  });

  final bool found;
  final String? path;
  final String? attachmentBaseDir;

  factory ZoteroDetectInfo.fromJson(Map<String, dynamic> json) =>
      ZoteroDetectInfo(
        found: (json['found'] as bool?) ?? false,
        path: json['path'] as String?,
        attachmentBaseDir: json['attachmentBaseDir'] as String?,
      );
}

class ZoteroImportSummary {
  const ZoteroImportSummary({
    this.zoteroDir = '',
    required this.collectionsImported,
    required this.itemsImported,
    this.itemsUpdated = 0,
    required this.tagsImported,
    required this.pdfsAttached,
  });

  final String zoteroDir;
  final int collectionsImported;
  final int itemsImported;
  final int itemsUpdated;
  final int tagsImported;
  final int pdfsAttached;

  factory ZoteroImportSummary.fromJson(Map<String, dynamic> json) =>
      ZoteroImportSummary(
        zoteroDir: (json['zoteroDir'] as String?) ?? '',
        collectionsImported:
            (json['collectionsImported'] as num?)?.toInt() ?? 0,
        itemsImported: (json['itemsImported'] as num?)?.toInt() ?? 0,
        itemsUpdated: (json['itemsUpdated'] as num?)?.toInt() ?? 0,
        tagsImported: (json['tagsImported'] as num?)?.toInt() ?? 0,
        pdfsAttached: (json['pdfsAttached'] as num?)?.toInt() ?? 0,
      );
}
