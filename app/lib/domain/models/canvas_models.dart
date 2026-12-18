import 'dart:math' as math;
import 'dart:ui' as ui;

enum FingerAction { erase, pan, useTool }

class RectPt {
  const RectPt({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
  });

  final double x;
  final double y;
  final double w;
  final double h;

  double get maxX => x + w;
  double get maxY => y + h;
  ui.Offset get center => ui.Offset(x + w * 0.5, y + h * 0.5);
  ui.Rect toUiRect() => ui.Rect.fromLTWH(x, y, w, h);

  factory RectPt.fromMinMax(
    double minX,
    double minY,
    double maxX,
    double maxY,
  ) => RectPt(
    x: minX,
    y: minY,
    w: math.max(0.0, maxX - minX),
    h: math.max(0.0, maxY - minY),
  );

  factory RectPt.fromJson(Map<String, dynamic> json) => RectPt(
    x: (json['x'] as num).toDouble(),
    y: (json['y'] as num).toDouble(),
    w: (json['w'] as num).toDouble(),
    h: (json['h'] as num).toDouble(),
  );

  Map<String, dynamic> toJson() => {'x': x, 'y': y, 'w': w, 'h': h};
}

enum PaperBackground {
  plain,
  dotGrid,
  engineeringGrid,
  ruled;

  String get wireValue => switch (this) {
    PaperBackground.plain => 'plain',
    PaperBackground.dotGrid => 'dot_grid',
    PaperBackground.engineeringGrid => 'engineering_grid',
    PaperBackground.ruled => 'ruled',
  };

  String get label => switch (this) {
    PaperBackground.plain => '纯纸面',
    PaperBackground.dotGrid => '点阵',
    PaperBackground.engineeringGrid => '工程网格',
    PaperBackground.ruled => '横线',
  };

  static PaperBackground fromWire(String? raw) => switch (raw) {
    'plain' => PaperBackground.plain,
    'engineering_grid' => PaperBackground.engineeringGrid,
    'ruled' => PaperBackground.ruled,
    _ => PaperBackground.dotGrid,
  };
}

enum CanvasSizeMode {
  margins,
  customSize,
  infinite;

  String get wireValue => switch (this) {
    CanvasSizeMode.margins => 'margins',
    CanvasSizeMode.customSize => 'custom_size',
    CanvasSizeMode.infinite => 'infinite',
  };

  String get label => switch (this) {
    CanvasSizeMode.margins => '四周扩展留白',
    CanvasSizeMode.customSize => '自定义宽高 / 预设',
    CanvasSizeMode.infinite => '无边界自由画布',
  };

  static CanvasSizeMode fromWire(String? raw) => switch (raw) {
    'custom_size' => CanvasSizeMode.customSize,
    'infinite' => CanvasSizeMode.infinite,
    _ => CanvasSizeMode.margins,
  };
}

class CanvasPreset {
  const CanvasPreset({
    required this.id,
    required this.label,
    required this.widthPt,
    required this.heightPt,
  });

  final String id;
  final String label;
  final double widthPt;
  final double heightPt;

  static const List<CanvasPreset> builtins = [
    CanvasPreset(
      id: 'compact',
      label: '紧凑批注 (960 × 820)',
      widthPt: 960,
      heightPt: 820,
    ),
    CanvasPreset(
      id: 'a4_landscape',
      label: 'A4 横向 (842 × 595)',
      widthPt: 842,
      heightPt: 595,
    ),
    CanvasPreset(
      id: 'a3_landscape',
      label: 'A3 横向 (1191 × 842)',
      widthPt: 1191,
      heightPt: 842,
    ),
    CanvasPreset(
      id: 'a2_landscape',
      label: 'A2 演算纸 (1684 × 1191)',
      widthPt: 1684,
      heightPt: 1191,
    ),
    CanvasPreset(
      id: 'widescreen_16_9',
      label: '16:9 宽屏 (1600 × 900)',
      widthPt: 1600,
      heightPt: 900,
    ),
    CanvasPreset(
      id: 'ultrawide',
      label: '超宽推导台 (2400 × 1200)',
      widthPt: 2400,
      heightPt: 1200,
    ),
  ];
}

class SheetConfig {
  const SheetConfig({
    this.sizeMode = CanvasSizeMode.margins,
    this.presetName = 'custom',
    this.customWidthPt = 1400.0,
    this.customHeightPt = 960.0,
    this.pdfAnchorXRatio = 0.12,
    this.leftMarginPt = 180.0,
    this.rightMarginPt = 520.0,
    this.topMarginPt = 56.0,
    this.bottomMarginPt = 56.0,
    this.pageGapPt = 44.0,
    this.bgPattern = PaperBackground.dotGrid,
  });

  final CanvasSizeMode sizeMode;
  final String presetName;
  final double customWidthPt;
  final double customHeightPt;
  final double pdfAnchorXRatio;
  final double leftMarginPt;
  final double rightMarginPt;
  final double topMarginPt;
  final double bottomMarginPt;
  final double pageGapPt;
  final PaperBackground bgPattern;

  String get shortSummary => switch (sizeMode) {
    CanvasSizeMode.infinite => '无边界画布',
    CanvasSizeMode.customSize =>
      '${customWidthPt.round()} × ${customHeightPt.round()} pt',
    CanvasSizeMode.margins =>
      '留白 ${leftMarginPt.round()}/${rightMarginPt.round()} pt',
  };

  SheetConfig copyWith({
    CanvasSizeMode? sizeMode,
    String? presetName,
    double? customWidthPt,
    double? customHeightPt,
    double? pdfAnchorXRatio,
    double? leftMarginPt,
    double? rightMarginPt,
    double? topMarginPt,
    double? bottomMarginPt,
    double? pageGapPt,
    PaperBackground? bgPattern,
  }) => SheetConfig(
    sizeMode: sizeMode ?? this.sizeMode,
    presetName: presetName ?? this.presetName,
    customWidthPt: customWidthPt ?? this.customWidthPt,
    customHeightPt: customHeightPt ?? this.customHeightPt,
    pdfAnchorXRatio: pdfAnchorXRatio ?? this.pdfAnchorXRatio,
    leftMarginPt: leftMarginPt ?? this.leftMarginPt,
    rightMarginPt: rightMarginPt ?? this.rightMarginPt,
    topMarginPt: topMarginPt ?? this.topMarginPt,
    bottomMarginPt: bottomMarginPt ?? this.bottomMarginPt,
    pageGapPt: pageGapPt ?? this.pageGapPt,
    bgPattern: bgPattern ?? this.bgPattern,
  );

  factory SheetConfig.fromJson(Map<String, dynamic> json) => SheetConfig(
    sizeMode: CanvasSizeMode.fromWire(json['sizeMode'] as String?),
    presetName: (json['presetName'] as String?) ?? 'custom',
    customWidthPt: (json['customWidthPt'] as num?)?.toDouble() ?? 1400.0,
    customHeightPt: (json['customHeightPt'] as num?)?.toDouble() ?? 960.0,
    pdfAnchorXRatio: (json['pdfAnchorXRatio'] as num?)?.toDouble() ?? 0.12,
    leftMarginPt: (json['leftMarginPt'] as num?)?.toDouble() ?? 180.0,
    rightMarginPt: (json['rightMarginPt'] as num?)?.toDouble() ?? 520.0,
    topMarginPt: (json['topMarginPt'] as num?)?.toDouble() ?? 56.0,
    bottomMarginPt: (json['bottomMarginPt'] as num?)?.toDouble() ?? 56.0,
    pageGapPt: (json['pageGapPt'] as num?)?.toDouble() ?? 44.0,
    bgPattern: PaperBackground.fromWire(json['bgPattern'] as String?),
  );

  Map<String, dynamic> toJson() => {
    'sizeMode': sizeMode.wireValue,
    'presetName': presetName,
    'customWidthPt': customWidthPt,
    'customHeightPt': customHeightPt,
    'pdfAnchorXRatio': pdfAnchorXRatio,
    'leftMarginPt': leftMarginPt,
    'rightMarginPt': rightMarginPt,
    'topMarginPt': topMarginPt,
    'bottomMarginPt': bottomMarginPt,
    'pageGapPt': pageGapPt,
    'bgPattern': bgPattern.wireValue,
  };
}

class PdfPageMetrics {
  const PdfPageMetrics({
    required this.pageIndex,
    required this.widthPt,
    required this.heightPt,
  });

  final int pageIndex;
  final double widthPt;
  final double heightPt;
}

enum PageAction { insertBefore, insertAfter, delete }

enum PageBatchAction { copy, move, delete, restore }

typedef PdfSource = ({String sha256, int start, int count});

class CanvasPage {
  const CanvasPage({
    required this.id,
    required this.sourceIndex,
    required this.isBlank,
  });

  final String id;
  final int sourceIndex;
  final bool isBlank;

  factory CanvasPage.fromJson(Map<String, dynamic> json) => CanvasPage(
    id: json['id'] as String,
    sourceIndex: json['sourceIndex'] as int,
    isBlank: json['isBlank'] as bool,
  );
}

class PageLayout {
  const PageLayout({
    required this.id,
    required this.pageIndex,
    this.pdfIndex,
    RectPt? pdfWorldRect,
    required this.sheetWorldRect,
  }) : pdfWorldRect = pdfWorldRect ?? sheetWorldRect;

  final String id;
  final int pageIndex; // Visible position, shared by all annotation models.
  final int? pdfIndex; // Original PDFium index. Blank sheets have none.
  bool get hasPdf => pdfIndex != null;
  // Blank sheets use their top-left corner as the annotation origin.
  final RectPt pdfWorldRect;
  final RectPt sheetWorldRect;

  /// Annotations are stored relative to the PDF origin. Negative coordinates
  /// in the left and top margins are still on the sheet.
  ui.Rect get localSheetRect => sheetWorldRect.toUiRect().shift(
    ui.Offset(-pdfWorldRect.x, -pdfWorldRect.y),
  );
}

class DocumentLayout {
  const DocumentLayout({
    required this.pages,
    required this.worldWidthPt,
    required this.worldHeightPt,
    this.isInfinite = false,
    this.activeSheet,
  });

  final List<PageLayout> pages;
  final double worldWidthPt;
  final double worldHeightPt;
  final bool isInfinite;

  /// An infinite standalone sheet occupies its own plane. Finite pages and
  /// documents with PDF pages remain in one continuous scrollable layout.
  final int? activeSheet;

  bool displays(int index) =>
      index >= 0 &&
      index < pages.length &&
      (activeSheet == null || activeSheet == index);

  ui.Rect? localBounds(int pageIndex) {
    if (isInfinite || pageIndex < 0 || pageIndex >= pages.length) return null;
    return pages[pageIndex].localSheetRect;
  }

  /// Standalone ink, text and images share one origin at (0, 0). Resizing
  /// the paper never moves existing content or adds a PDF margin.
  factory DocumentLayout.standalone(
    SheetConfig config, {
    List<CanvasPage> order = const [],
    int page = 0,
  }) {
    final count = math.max(1, order.length);
    final infinite = config.sizeMode == CanvasSizeMode.infinite;
    final step = infinite ? 0.0 : config.customHeightPt + config.pageGapPt;
    return DocumentLayout(
      isInfinite: infinite,
      activeSheet: infinite ? page.clamp(0, count - 1) : null,
      pages: [
        for (var i = 0; i < count; i++)
          PageLayout(
            id: order.isEmpty ? 'source:0' : order[i].id,
            pageIndex: i,
            sheetWorldRect: RectPt(
              x: 0,
              y: i * step,
              w: config.customWidthPt,
              h: config.customHeightPt,
            ),
          ),
      ],
      worldWidthPt: config.customWidthPt,
      worldHeightPt: config.customHeightPt + (count - 1) * step,
    );
  }

  static DocumentLayout compute(
    List<PdfPageMetrics> metrics,
    SheetConfig config, {
    List<CanvasPage> order = const [],
  }) {
    final dims = <(double sheetW, double sheetH, double left, double top)>[];
    var maxSheetW = 0.0;
    for (final m in metrics) {
      final double sheetW;
      final double sheetH;
      final double left;
      final double top;
      if (config.sizeMode == CanvasSizeMode.customSize) {
        sheetW = math.max(config.customWidthPt, m.widthPt + 40.0);
        sheetH = math.max(config.customHeightPt, m.heightPt + 40.0);
        final extraW = math.max(0.0, sheetW - m.widthPt);
        left = extraW * config.pdfAnchorXRatio.clamp(0.0, 1.0);
        top = math.max(20.0, (sheetH - m.heightPt) * 0.5);
      } else {
        sheetW = config.leftMarginPt + m.widthPt + config.rightMarginPt;
        sheetH = config.topMarginPt + m.heightPt + config.bottomMarginPt;
        left = config.leftMarginPt;
        top = config.topMarginPt;
      }
      if (sheetW > maxSheetW) maxSheetW = sheetW;
      dims.add((sheetW, sheetH, left, top));
    }

    final pages = <PageLayout>[];
    var cursorY = config.pageGapPt;

    final count = order.isEmpty ? metrics.length : order.length;
    for (var i = 0; i < count && metrics.isNotEmpty; i++) {
      final entry = order.isEmpty ? null : order[i];
      final source = entry?.sourceIndex ?? i;
      final template = math.min(source, metrics.length - 1);
      final m = metrics[template];
      final (sheetW, sheetH, left, top) = dims[template];
      final sheetX = (maxSheetW - sheetW) * 0.5;
      final sheetRect = RectPt(x: sheetX, y: cursorY, w: sheetW, h: sheetH);
      final blank = entry?.isBlank ?? false;
      final pdfRect = blank
          ? null
          : RectPt(
              x: sheetX + left,
              y: cursorY + top,
              w: m.widthPt,
              h: m.heightPt,
            );
      pages.add(
        PageLayout(
          id: entry?.id ?? 'source:$i',
          pageIndex: i,
          pdfIndex: blank ? null : source,
          pdfWorldRect: pdfRect,
          sheetWorldRect: sheetRect,
        ),
      );
      cursorY += sheetH + config.pageGapPt;
    }

    return DocumentLayout(
      isInfinite: config.sizeMode == CanvasSizeMode.infinite,
      pages: pages,
      worldWidthPt: maxSheetW,
      worldHeightPt: cursorY,
    );
  }

  ui.Offset? pageLocalToWorld(int pageIndex, double localX, double localY) {
    if (!displays(pageIndex)) return null;
    final p = pages[pageIndex];
    return ui.Offset(p.pdfWorldRect.x + localX, p.pdfWorldRect.y + localY);
  }

  // Sheets are stacked in display order, even when their PDF sources are
  // reordered. Seek by the bottom edge so different heights and gaps work.
  int _firstPageEndingAtOrAfter(double y) {
    var lo = 0;
    var hi = pages.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (pages[mid].sheetWorldRect.maxY < y) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  Iterable<PageLayout> pagesBetween(double top, double bottom) sync* {
    if (activeSheet case final page?) {
      yield pages[page];
      return;
    }
    for (var i = _firstPageEndingAtOrAfter(top); i < pages.length; i++) {
      if (pages[i].sheetWorldRect.y > bottom) break;
      yield pages[i];
    }
  }

  ({int pageIndex, double localX, double localY})? worldToPageLocal(
    double worldX,
    double worldY, {
    bool nearest = false,
  }) {
    if (pages.isEmpty) return null;
    if (activeSheet case final page?) {
      return (pageIndex: page, localX: worldX, localY: worldY);
    }
    final index = _firstPageEndingAtOrAfter(worldY);
    var match = index == pages.length ? pages.last : pages[index];
    final sheet = match.sheetWorldRect;
    // Navigation may need a page in a gap. A pen or note drop must hit paper.
    if (!nearest && !isInfinite) {
      if (index == pages.length ||
          worldY < sheet.y ||
          worldX < sheet.x ||
          worldX > sheet.maxX) {
        return null;
      }
    } else if (worldY < sheet.y && index > 0) {
      final previous = pages[index - 1];
      if (worldY - previous.sheetWorldRect.center.dy <=
          sheet.center.dy - worldY) {
        match = previous;
      }
    }
    return (
      pageIndex: match.pageIndex,
      localX: worldX - match.pdfWorldRect.x,
      localY: worldY - match.pdfWorldRect.y,
    );
  }
}

enum StrokeTool {
  pen,
  fountain,
  highlighter,
  marker;

  String get wireValue => name;

  static StrokeTool fromWire(String? raw) => StrokeTool.values.firstWhere(
    (e) => e.name == raw,
    orElse: () => StrokeTool.pen,
  );
}

class StrokePoint {
  const StrokePoint({
    required this.x,
    required this.y,
    this.pressure = 0.5,
    this.tiltX = 0.0,
    this.tiltY = 0.0,
    this.dtMs = 0,
  });

  final double x;
  final double y;
  final double pressure;
  final double tiltX;
  final double tiltY;
  final int dtMs;

  factory StrokePoint.fromJson(Map<String, dynamic> json) => StrokePoint(
    x: (json['x'] as num).toDouble(),
    y: (json['y'] as num).toDouble(),
    pressure: (json['pressure'] as num?)?.toDouble() ?? 0.5,
    tiltX: (json['tiltX'] as num?)?.toDouble() ?? 0.0,
    tiltY: (json['tiltY'] as num?)?.toDouble() ?? 0.0,
    dtMs: (json['dtMs'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'x': x,
    'y': y,
    'pressure': pressure,
    'tiltX': tiltX,
    'tiltY': tiltY,
    'dtMs': dtMs,
  };
}

class StrokeTransform {
  const StrokeTransform({
    this.dx = 0.0,
    this.dy = 0.0,
    this.sx = 1.0,
    this.sy = 1.0,
  });

  final double dx;
  final double dy;
  final double sx;
  final double sy;

  factory StrokeTransform.fromJson(Map<String, dynamic> json) =>
      StrokeTransform(
        dx: (json['dx'] as num?)?.toDouble() ?? 0.0,
        dy: (json['dy'] as num?)?.toDouble() ?? 0.0,
        sx: (json['sx'] as num?)?.toDouble() ?? 1.0,
        sy: (json['sy'] as num?)?.toDouble() ?? 1.0,
      );

  Map<String, dynamic> toJson() => {'dx': dx, 'dy': dy, 'sx': sx, 'sy': sy};
}

/// An immutable, page-local object that can participate in a canvas edit.
sealed class CanvasElement {
  String get id;
  int get pageIndex;
  int get createdAt;
  int get zIndex;
  CanvasElement copyWith({int? pageIndex});
}

class StrokeModel implements CanvasElement {
  const StrokeModel({
    required this.id,
    required this.pageIndex,
    required this.tool,
    required this.colorArgb,
    required this.baseWidthPt,
    required this.opacity,
    required this.points,
    required this.bbox,
    this.transform = const StrokeTransform(),
    this.zIndex = 20,
    this.createdAt = 0,
  });

  @override
  final String id;
  @override
  final int pageIndex;
  final StrokeTool tool;
  final int colorArgb;
  final double baseWidthPt;
  final double opacity;
  final List<StrokePoint> points;
  final RectPt bbox;
  final StrokeTransform transform;
  @override
  final int zIndex;
  @override
  final int createdAt;

  @override
  StrokeModel copyWith({
    String? id,
    int? pageIndex,
    StrokeTool? tool,
    int? colorArgb,
    double? baseWidthPt,
    double? opacity,
    List<StrokePoint>? points,
    RectPt? bbox,
    StrokeTransform? transform,
    int? zIndex,
    int? createdAt,
  }) => StrokeModel(
    id: id ?? this.id,
    pageIndex: pageIndex ?? this.pageIndex,
    tool: tool ?? this.tool,
    colorArgb: colorArgb ?? this.colorArgb,
    baseWidthPt: baseWidthPt ?? this.baseWidthPt,
    opacity: opacity ?? this.opacity,
    points: points ?? this.points,
    bbox: bbox ?? this.bbox,
    transform: transform ?? this.transform,
    zIndex: zIndex ?? this.zIndex,
    createdAt: createdAt ?? this.createdAt,
  );

  static RectPt computeBbox(List<StrokePoint> points, double pad) {
    if (points.isEmpty) return const RectPt(x: 0, y: 0, w: 0, h: 0);
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final p in points) {
      if (p.x < minX) minX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.x > maxX) maxX = p.x;
      if (p.y > maxY) maxY = p.y;
    }
    return RectPt.fromMinMax(minX - pad, minY - pad, maxX + pad, maxY + pad);
  }

  factory StrokeModel.fromJson(Map<String, dynamic> json) => StrokeModel(
    id: json['id'] as String,
    pageIndex: (json['pageIndex'] as num).toInt(),
    tool: StrokeTool.fromWire(json['tool'] as String?),
    colorArgb: (json['colorArgb'] as num).toInt(),
    baseWidthPt: (json['baseWidthPt'] as num).toDouble(),
    opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
    points: ((json['points'] as List<dynamic>?) ?? const [])
        .map((e) => StrokePoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    bbox: RectPt.fromJson(json['bbox'] as Map<String, dynamic>),
    transform: json['transform'] != null
        ? StrokeTransform.fromJson(json['transform'] as Map<String, dynamic>)
        : const StrokeTransform(),
    zIndex: (json['zIndex'] as num?)?.toInt() ?? 20,
    createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'pageIndex': pageIndex,
    'tool': tool.wireValue,
    'colorArgb': colorArgb,
    'baseWidthPt': baseWidthPt,
    'opacity': opacity,
    'points': points.map((p) => p.toJson()).toList(),
    'bbox': bbox.toJson(),
    'transform': transform.toJson(),
    'zIndex': zIndex,
    'createdAt': createdAt,
  };
}

class HighlightModel implements CanvasElement {
  static const defaultColor = 0x66FFFF00;

  const HighlightModel({
    required this.id,
    required this.pageIndex,
    required this.rects,
    required this.selectedText,
    this.colorArgb = defaultColor,
    this.linkedNoteId,
    this.createdAt = 0,
  });

  @override
  final String id;
  @override
  final int pageIndex;
  final List<RectPt> rects;
  final String selectedText;
  final int colorArgb;
  final String? linkedNoteId;
  @override
  final int createdAt;

  @override
  int get zIndex => 0;

  @override
  HighlightModel copyWith({
    int? pageIndex,
    int? colorArgb,
    String? linkedNoteId,
    bool clearLink = false,
  }) => HighlightModel(
    id: id,
    pageIndex: pageIndex ?? this.pageIndex,
    rects: rects,
    selectedText: selectedText,
    colorArgb: colorArgb ?? this.colorArgb,
    linkedNoteId: clearLink ? null : linkedNoteId ?? this.linkedNoteId,
    createdAt: createdAt,
  );

  factory HighlightModel.fromJson(Map<String, dynamic> json) => HighlightModel(
    id: json['id'] as String,
    pageIndex: (json['pageIndex'] as num).toInt(),
    rects: ((json['rects'] as List<dynamic>?) ?? const [])
        .map((e) => RectPt.fromJson(e as Map<String, dynamic>))
        .toList(),
    selectedText: (json['selectedText'] as String?) ?? '',
    colorArgb: (json['colorArgb'] as num?)?.toInt() ?? defaultColor,
    linkedNoteId: json['linkedNoteId'] as String?,
    createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'pageIndex': pageIndex,
    'rects': rects.map((r) => r.toJson()).toList(),
    'selectedText': selectedText,
    'colorArgb': colorArgb,
    'linkedNoteId': linkedNoteId,
    'createdAt': createdAt,
  };
}

enum NoteFormat {
  typst,
  markdown;

  String get wireValue => name;

  String get label => switch (this) {
    NoteFormat.typst => 'Typst',
    NoteFormat.markdown => 'Markdown',
  };

  static NoteFormat fromWire(String? raw) =>
      raw == 'markdown' ? NoteFormat.markdown : NoteFormat.typst;
}

class SpatialAnchor {
  const SpatialAnchor({
    required this.pageIndex,
    required this.xPt,
    required this.yPt,
    this.widthPt = 360.0,
    this.minHeightPt = 0,
    this.targetRect,
    this.showConnector = true,
  });

  final int pageIndex;
  final double xPt;
  final double yPt;
  final double widthPt;

  /// Extra room reserved by dragging a vertical handle. Text can grow past it.
  final double minHeightPt;
  final RectPt? targetRect;
  final bool showConnector;

  SpatialAnchor copyWith({
    int? pageIndex,
    double? xPt,
    double? yPt,
    double? widthPt,
    double? minHeightPt,
    RectPt? targetRect,
    bool? showConnector,
  }) => SpatialAnchor(
    pageIndex: pageIndex ?? this.pageIndex,
    xPt: xPt ?? this.xPt,
    yPt: yPt ?? this.yPt,
    widthPt: widthPt ?? this.widthPt,
    minHeightPt: minHeightPt ?? this.minHeightPt,
    targetRect: targetRect ?? this.targetRect,
    showConnector: showConnector ?? this.showConnector,
  );

  factory SpatialAnchor.fromJson(Map<String, dynamic> json) => SpatialAnchor(
    pageIndex: (json['pageIndex'] as num).toInt(),
    xPt: (json['xPt'] as num).toDouble(),
    yPt: (json['yPt'] as num).toDouble(),
    widthPt: (json['widthPt'] as num?)?.toDouble() ?? 360.0,
    minHeightPt: (json['minHeightPt'] as num?)?.toDouble() ?? 0,
    targetRect: json['targetRect'] != null
        ? RectPt.fromJson(json['targetRect'] as Map<String, dynamic>)
        : null,
    showConnector: (json['showConnector'] as bool?) ?? true,
  );

  Map<String, dynamic> toJson() => {
    'pageIndex': pageIndex,
    'xPt': xPt,
    'yPt': yPt,
    'widthPt': widthPt,
    if (minHeightPt > 0) 'minHeightPt': minHeightPt,
    'targetRect': targetRect?.toJson(),
    'showConnector': showConnector,
  };
}

class NoteStyle {
  const NoteStyle({
    this.bgColorArgb = 0x00000000,
    this.borderColorArgb = 0x00000000,
    this.collapsed = false,
    this.zIndex = 10,
  });

  final int bgColorArgb;
  final int borderColorArgb;
  final bool collapsed;
  final int zIndex;

  NoteStyle copyWith({
    int? bgColorArgb,
    int? borderColorArgb,
    bool? collapsed,
    int? zIndex,
  }) => NoteStyle(
    bgColorArgb: bgColorArgb ?? this.bgColorArgb,
    borderColorArgb: borderColorArgb ?? this.borderColorArgb,
    collapsed: collapsed ?? this.collapsed,
    zIndex: zIndex ?? this.zIndex,
  );

  factory NoteStyle.fromJson(Map<String, dynamic> json) => NoteStyle(
    bgColorArgb: (json['bgColorArgb'] as num?)?.toInt() ?? 0x00000000,
    borderColorArgb: (json['borderColorArgb'] as num?)?.toInt() ?? 0x00000000,
    collapsed: (json['collapsed'] as bool?) ?? false,
    zIndex: (json['zIndex'] as num?)?.toInt() ?? 10,
  );

  Map<String, dynamic> toJson() => {
    'bgColorArgb': bgColorArgb,
    'borderColorArgb': borderColorArgb,
    'collapsed': collapsed,
    'zIndex': zIndex,
  };
}

class NoteBlockModel implements CanvasElement {
  const NoteBlockModel({
    required this.id,
    required this.format,
    required this.anchor,
    required this.content,
    this.style = const NoteStyle(),
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  @override
  final String id;
  final NoteFormat format;
  final SpatialAnchor anchor;
  final String content;
  final NoteStyle style;
  @override
  final int createdAt;
  final int updatedAt;

  @override
  int get pageIndex => anchor.pageIndex;
  @override
  int get zIndex => style.zIndex;

  @override
  NoteBlockModel copyWith({
    int? pageIndex,
    String? id,
    NoteFormat? format,
    SpatialAnchor? anchor,
    String? content,
    NoteStyle? style,
    int? createdAt,
    int? updatedAt,
  }) => NoteBlockModel(
    id: id ?? this.id,
    format: format ?? this.format,
    anchor: pageIndex == null
        ? anchor ?? this.anchor
        : (anchor ?? this.anchor).copyWith(pageIndex: pageIndex),
    content: content ?? this.content,
    style: style ?? this.style,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  factory NoteBlockModel.fromJson(Map<String, dynamic> json) => NoteBlockModel(
    id: json['id'] as String,
    format: NoteFormat.fromWire(json['format'] as String?),
    anchor: SpatialAnchor.fromJson(json['anchor'] as Map<String, dynamic>),
    content: (json['content'] as String?) ?? '',
    style: json['style'] != null
        ? NoteStyle.fromJson(json['style'] as Map<String, dynamic>)
        : const NoteStyle(),
    createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'format': format.wireValue,
    'anchor': anchor.toJson(),
    'content': content,
    'style': style.toJson(),
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };
}

class ImageBlockModel implements CanvasElement {
  const ImageBlockModel({
    required this.id,
    required this.imgSha256,
    this.ext = 'png',
    required this.pageIndex,
    required this.xPt,
    required this.yPt,
    required this.widthPt,
    required this.heightPt,
    this.rotationDeg = 0.0,
    this.caption = '',
    this.targetRect,
    this.showConnector = false,
    this.zIndex = 8,
    this.createdAt = 0,
  });

  @override
  final String id;
  final String imgSha256;
  final String ext;
  @override
  final int pageIndex;
  final double xPt;
  final double yPt;
  final double widthPt;
  final double heightPt;
  final double rotationDeg;
  final String caption;
  final RectPt? targetRect;
  final bool showConnector;
  @override
  final int zIndex;
  @override
  final int createdAt;

  @override
  ImageBlockModel copyWith({
    int? pageIndex,
    double? xPt,
    double? yPt,
    double? widthPt,
    double? heightPt,
    String? caption,
    RectPt? targetRect,
    bool? showConnector,
  }) => ImageBlockModel(
    id: id,
    imgSha256: imgSha256,
    ext: ext,
    pageIndex: pageIndex ?? this.pageIndex,
    xPt: xPt ?? this.xPt,
    yPt: yPt ?? this.yPt,
    widthPt: widthPt ?? this.widthPt,
    heightPt: heightPt ?? this.heightPt,
    rotationDeg: rotationDeg,
    caption: caption ?? this.caption,
    targetRect: targetRect ?? this.targetRect,
    showConnector: showConnector ?? this.showConnector,
    zIndex: zIndex,
    createdAt: createdAt,
  );

  factory ImageBlockModel.fromJson(Map<String, dynamic> json) =>
      ImageBlockModel(
        id: json['id'] as String,
        imgSha256: json['imgSha256'] as String,
        ext: (json['ext'] as String?) ?? 'png',
        pageIndex: (json['pageIndex'] as num).toInt(),
        xPt: (json['xPt'] as num).toDouble(),
        yPt: (json['yPt'] as num).toDouble(),
        widthPt: (json['widthPt'] as num).toDouble(),
        heightPt: (json['heightPt'] as num).toDouble(),
        rotationDeg: (json['rotationDeg'] as num?)?.toDouble() ?? 0.0,
        caption: (json['caption'] as String?) ?? '',
        targetRect: json['targetRect'] != null
            ? RectPt.fromJson(json['targetRect'] as Map<String, dynamic>)
            : null,
        showConnector: (json['showConnector'] as bool?) ?? false,
        zIndex: (json['zIndex'] as num?)?.toInt() ?? 8,
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'imgSha256': imgSha256,
    'ext': ext,
    'pageIndex': pageIndex,
    'xPt': xPt,
    'yPt': yPt,
    'widthPt': widthPt,
    'heightPt': heightPt,
    'rotationDeg': rotationDeg,
    'caption': caption,
    'targetRect': targetRect?.toJson(),
    'showConnector': showConnector,
    'zIndex': zIndex,
    'createdAt': createdAt,
  };
}

class CanvasStateModel {
  const CanvasStateModel({
    required this.itemId,
    this.sheetConfig = const SheetConfig(),
    this.pages = const [],
    this.pdfSources = const [],
    this.preamble = '',
    this.strokes = const [],
    this.highlights = const [],
    this.notes = const [],
    this.images = const [],
  });

  final String itemId;
  final SheetConfig sheetConfig;
  final List<CanvasPage> pages;
  final List<PdfSource> pdfSources;
  final String preamble;
  final List<StrokeModel> strokes;
  final List<HighlightModel> highlights;
  final List<NoteBlockModel> notes;
  final List<ImageBlockModel> images;

  CanvasStateModel copyWith({
    SheetConfig? sheetConfig,
    String? preamble,
    List<StrokeModel>? strokes,
    List<HighlightModel>? highlights,
    List<NoteBlockModel>? notes,
    List<ImageBlockModel>? images,
  }) => CanvasStateModel(
    itemId: itemId,
    sheetConfig: sheetConfig ?? this.sheetConfig,
    pages: pages,
    pdfSources: pdfSources,
    preamble: preamble ?? this.preamble,
    strokes: strokes ?? this.strokes,
    highlights: highlights ?? this.highlights,
    notes: notes ?? this.notes,
    images: images ?? this.images,
  );

  factory CanvasStateModel.fromJson(Map<String, dynamic> json) =>
      CanvasStateModel(
        itemId: json['itemId'] as String,
        pdfSources: [
          for (final src in (json['pdfSources'] as List? ?? const []))
            (
              sha256: src['sha256'] as String,
              start: src['start'] as int,
              count: src['count'] as int,
            ),
        ],
        pages: ((json['pages'] as List<dynamic>?) ?? const [])
            .map((e) => CanvasPage.fromJson(e as Map<String, dynamic>))
            .toList(),
        sheetConfig: json['sheetConfig'] != null
            ? SheetConfig.fromJson(json['sheetConfig'] as Map<String, dynamic>)
            : const SheetConfig(),
        preamble: (json['preamble'] as String?) ?? '',
        strokes: ((json['strokes'] as List<dynamic>?) ?? const [])
            .map((e) => StrokeModel.fromJson(e as Map<String, dynamic>))
            .toList(),
        highlights: ((json['highlights'] as List<dynamic>?) ?? const [])
            .map((e) => HighlightModel.fromJson(e as Map<String, dynamic>))
            .toList(),
        notes: ((json['notes'] as List<dynamic>?) ?? const [])
            .map((e) => NoteBlockModel.fromJson(e as Map<String, dynamic>))
            .toList(),
        images: ((json['images'] as List<dynamic>?) ?? const [])
            .map((e) => ImageBlockModel.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class TypstDiagnostic {
  const TypstDiagnostic({
    required this.severity,
    required this.message,
    this.line,
    this.col,
  });

  final String severity;
  final String message;
  final int? line;
  final int? col;

  factory TypstDiagnostic.fromJson(Map<String, dynamic> json) =>
      TypstDiagnostic(
        severity: (json['severity'] as String?) ?? 'error',
        message: (json['message'] as String?) ?? '',
        line: (json['line'] as num?)?.toInt(),
        col: (json['col'] as num?)?.toInt(),
      );
}

class TypstRenderResult {
  const TypstRenderResult({
    required this.ok,
    required this.widthPx,
    required this.heightPx,
    required this.widthPt,
    required this.heightPt,
    this.image,
    this.diagnostics = const [],
    this.elapsedMs = 0,
  });

  final bool ok;
  final int widthPx;
  final int heightPx;
  final double widthPt;
  final double heightPt;
  final ui.Image? image;
  final List<TypstDiagnostic> diagnostics;
  final int elapsedMs;
}
