import 'dart:math' as math;

import 'package:flutter/services.dart'
    show HardwareKeyboard, LogicalKeyboardKey, KeyDownEvent;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'reader_thumbnails.dart';

enum _View { pages, outline }

enum _Action { copy, cut, delete, export }

const _menuShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(19)),
  side: BorderSide(color: Color(0xFFD0CFD7)),
);

class ReaderSidebar extends StatefulWidget {
  const ReaderSidebar({
    super.key,
    required this.vm,
    required this.viewportSize,
    required this.active,
    required this.onNavigate,
    required this.onMenuVisibility,
    required this.onResize,
    required this.onDelete,
    required this.onExport,
    required this.pickPdfs,
  });

  final CanvasViewModel vm;
  final Size Function() viewportSize;
  final bool active;
  final void Function(int index, double? pdfTop) onNavigate;
  final ValueChanged<bool> onMenuVisibility;
  final ValueChanged<double>? onResize;
  final ValueChanged<Set<String>> onDelete, onExport;
  final Future<List<String>> Function() pickPdfs;

  @override
  State<ReaderSidebar> createState() => _ReaderSidebarState();
}

class _ReaderSidebarState extends State<ReaderSidebar> {
  CanvasViewModel get vm => widget.vm;
  List<PdfPage?>? _document;
  List<PdfOutlineNode> _outline = const [];
  final _outlineKey = GlobalKey<_ReaderOutlineState>();
  _View? _view;
  final _selected = <String>{};
  final _pagesFocus = FocusNode();
  String? _anchor;
  PageBatchAction? _pending;
  bool _busy = false;
  List<CanvasPage>? _order;
  bool _folded = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _syncDocument();
  }

  @override
  void didUpdateWidget(ReaderSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDocument();
  }

  void _syncDocument() {
    if (!identical(_order, vm.canvas.pages)) {
      _order = vm.canvas.pages;
      if (_selected.isNotEmpty) {
        _selected.retainAll(vm.layout.pages.map((p) => p.id));
        if (_selected.isEmpty) _pending = null;
      }
    }
    final doc = vm.pdfDoc == null && vm.canvas.pdfSources.isEmpty
        ? null
        : vm.sourcePages;
    if (identical(_document, doc)) return;
    _document = doc;
    _outline = const [];
    _loading = doc != null;
    if (doc != null) _loadOutline(doc);
  }

  Future<void> _loadOutline(List<PdfPage?> doc) async {
    try {
      final entries = await vm.loadReaderOutline();
      if (!mounted || !identical(doc, _document)) return;
      setState(() {
        _outline = entries;
        _loading = false;
        if (entries.isNotEmpty &&
            _selected.isEmpty &&
            !vm.preferPageThumbnails) {
          _view ??= _View.outline;
        }
      });
    } catch (e) {
      debugPrint('Could not read PDF outline: $e');
      if (mounted && identical(doc, _document)) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  void dispose() {
    _pagesFocus.dispose();
    super.dispose();
  }

  void _toggle(String id) => setState(() {
    _view = _View.pages;
    final pages = vm.layout.pages;
    final from = HardwareKeyboard.instance.isShiftPressed
        ? pages.indexWhere((p) => p.id == _anchor)
        : -1;
    if (from >= 0) {
      final to = pages.indexWhere((p) => p.id == id);
      if (to < 0) return;
      for (var i = math.min(from, to); i <= math.max(from, to); i++) {
        _selected.add(pages[i].id);
      }
    } else {
      _anchor = id;
      if (!_selected.add(id)) _selected.remove(id);
    }
  });

  void _goToPage(int i) {
    final keys = HardwareKeyboard.instance;
    if (_pending == null &&
        (keys.isControlPressed || keys.isMetaPressed || keys.isShiftPressed)) {
      _toggle(vm.layout.pages[i].id);
    } else {
      widget.onNavigate(i, null);
    }
  }

  KeyEventResult _pageKey(FocusNode node, KeyEvent event) {
    if (!widget.active || event is! KeyDownEvent || _busy) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    final pages = vm.layout.pages;
    final current = vm.currentVisiblePage(widget.viewportSize());
    if (key == LogicalKeyboardKey.escape && _selected.isNotEmpty) {
      _finish();
    } else if (_pending != null) {
      if (!ctrl || key != LogicalKeyboardKey.keyV) {
        return KeyEventResult.ignored;
      }
      _paste(pages.elementAtOrNull(current + 1)?.id);
    } else if (ctrl && key == LogicalKeyboardKey.keyA) {
      setState(() => _selected.addAll(pages.map((p) => p.id)));
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.end) {
      final target = switch (key) {
        LogicalKeyboardKey.home => 0,
        LogicalKeyboardKey.end => pages.length - 1,
        LogicalKeyboardKey.arrowDown => current + 1,
        _ => current - 1,
      };
      if (target >= 0 && target < pages.length) _goToPage(target);
    } else if (_selected.isEmpty || !vm.canExport) {
      return KeyEventResult.ignored;
    } else if (ctrl && key == LogicalKeyboardKey.keyC) {
      _manage(_Action.copy);
    } else if (ctrl && key == LogicalKeyboardKey.keyX) {
      if (_selected.length < pages.length) _manage(_Action.cut);
    } else if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      if (_selected.length < pages.length) _manage(_Action.delete);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _finish() => setState(() {
    _pending = null;
    _anchor = null;
    _selected.clear();
  });

  Future<void> _import(String after) async {
    if (_busy) return;
    setState(() => _busy = true);
    final menuVisibility = widget.onMenuVisibility;
    menuVisibility(true);
    try {
      final paths = await widget.pickPdfs();
      if (!mounted || paths.isEmpty) return;
      vm.preferPageThumbnails = true;
      _view = _View.pages;
      final added = await vm.insertPdfs(paths, after, widget.viewportSize());
      if (!mounted || added.isEmpty) return;
      _selected
        ..clear()
        ..addAll(added);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开 PDF 文件选择器')));
      }
    } finally {
      menuVisibility(false);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _place(
    Set<String> ids,
    PageBatchAction action,
    String? before,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    final success = await vm.editPages(
      ids,
      action,
      widget.viewportSize(),
      before: before,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (success) _finish();
  }

  void _paste(String? before) {
    if (_pending case final action?) _place({..._selected}, action, before);
  }

  void _manage(_Action action) {
    _pagesFocus.requestFocus();
    switch (action) {
      case _Action.copy:
      case _Action.cut:
        setState(() {
          _pending = action == _Action.copy
              ? PageBatchAction.copy
              : PageBatchAction.move;
        });
      case _Action.delete:
        widget.onDelete({..._selected});
      case _Action.export:
        widget.onExport({..._selected});
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = vm.layout.pages;
    final current = vm.currentVisiblePage(widget.viewportSize());
    final view =
        _view ??
        (_loading && !vm.preferPageThumbnails ? _View.outline : _View.pages);
    final outline = view == _View.outline;
    final hasGroups = _outline.any((node) => node.children.isNotEmpty);
    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              PopupMenuButton<_View>(
                tooltip: '切换侧栏视图',
                position: PopupMenuPosition.under,
                shape: _menuShape,
                clipBehavior: Clip.antiAlias,
                elevation: 3,
                onOpened: () => widget.onMenuVisibility(true),
                onCanceled: () => widget.onMenuVisibility(false),
                onSelected: (value) {
                  widget.onMenuVisibility(false);
                  vm.preferPageThumbnails = value == _View.pages;
                  setState(() => _view = value);
                },
                itemBuilder: (_) => [
                  for (final mode in _View.values)
                    PopupMenuItem(
                      value: mode,
                      enabled: mode == _View.pages || _document != null,
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      height: 40,
                      child: _ViewLabel(mode, selected: view == mode),
                    ),
                ],
                child: _DropButton(
                  icon: outline
                      ? Icons.format_list_bulleted_rounded
                      : Icons.grid_view_rounded,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 22),
                  child: Text(
                    outline ? '文档目录' : '页面',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      color: PasteColors.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (outline && _outline.isEmpty)
                const SizedBox(width: 34)
              else if (outline && !hasGroups)
                _RoundButton(
                  tooltip: '定位当前章节',
                  onPressed: () => _outlineKey.currentState?._locate(),
                  icon: const Icon(Icons.my_location_rounded, size: 19),
                )
              else if (outline)
                _RoundButton(
                  tooltip: _folded ? '展开全部' : '折叠全部',
                  onPressed: () => setState(() => _folded = !_folded),
                  icon: Icon(
                    _folded
                        ? Icons.unfold_more_rounded
                        : Icons.unfold_less_rounded,
                    size: 20,
                  ),
                )
              else if (vm.item.isStandaloneNote)
                const SizedBox(width: 34)
              else
                _RoundButton(
                  tooltip: '在当前页后导入 PDF',
                  onPressed:
                      _busy ||
                          vm.pdfDoc == null ||
                          pages.isEmpty ||
                          _pending != null ||
                          !vm.canExport
                      ? null
                      : () => _import(pages[current].id),
                  icon: const Icon(Icons.add_rounded, size: 22),
                ),
            ],
          ),
        ),
        if (!outline)
          ColoredBox(
            color: const Color(0xFFF7F7F9),
            child: _selectionBar(pages),
          ),
        if (_busy)
          const LinearProgressIndicator(
            minHeight: 2,
            color: PasteColors.readerAccent,
          ),
        Expanded(
          child: outline
              ? _outline.isEmpty
                    ? _outlinePlaceholder()
                    : ReaderOutline(
                        key: _outlineKey,
                        entries: _outline,
                        generated: vm.outlineProgress.value != null,
                        pages: pages,
                        current: current,
                        folded: _folded,
                        onNavigate: widget.onNavigate,
                      )
              : ReaderThumbnails(
                  vm: vm,
                  current: current,
                  active: widget.active,
                  selected: _selected,
                  onToggle: _toggle,
                  onNavigate: _goToPage,
                  onMove: (ids, before) =>
                      _place(ids, PageBatchAction.move, before),
                  onPaste: _pending == null ? null : _paste,
                ),
        ),
      ],
    );
    return ColoredBox(
      color: PasteColors.desk,
      child: Stack(
        children: [
          Positioned.fill(
            left: 5,
            right: 8,
            top: 7,
            bottom: 8,
            child: Material(
              color: Colors.white,
              elevation: 3,
              shadowColor: const Color(0x330F172A),
              shape: _menuShape,
              clipBehavior: Clip.antiAlias,
              child: Theme(
                data: Theme.of(context).copyWith(
                  colorScheme: Theme.of(context).colorScheme.copyWith(
                    primary: PasteColors.readerAccent,
                    onPrimary: Colors.white,
                  ),
                  checkboxTheme: CheckboxThemeData(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(4),
                    ),
                    side: const BorderSide(width: 1, color: Color(0xFF898692)),
                  ),
                ),
                child: Focus(
                  focusNode: _pagesFocus,
                  onKeyEvent: outline ? null : _pageKey,
                  child: Listener(
                    onPointerDown: outline
                        ? null
                        : (_) => _pagesFocus.requestFocus(),
                    child: IgnorePointer(ignoring: _busy, child: body),
                  ),
                ),
              ),
            ),
          ),
          if (widget.onResize case final resize?)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: _ResizeEdge(onResize: resize),
            ),
        ],
      ),
    );
  }

  Widget _outlinePlaceholder() {
    if (!_loading) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            vm.outlineHasText ? '未识别出章节标题，可切换到页面视图浏览。' : '未找到可读取的文字，无法自动识别目录。',
            textAlign: TextAlign.center,
            style: const TextStyle(color: PasteColors.inkMuted, fontSize: 13),
          ),
        ),
      );
    }
    return ValueListenableBuilder<double?>(
      valueListenable: vm.outlineProgress,
      builder: (_, value, _) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            LinearProgressIndicator(value: value),
            const SizedBox(height: 8),
            Text(
              value == null ? '正在读取目录…' : '正在识别章节 ${(100 * value).round()}%',
              style: const TextStyle(fontSize: 12, color: PasteColors.inkMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _selectionBar(List<PageLayout> pages) {
    final count = _selected.length;
    final all = count == pages.length && count > 0;
    final selecting = _pending == null;
    final label = switch (_pending) {
      PageBatchAction.copy => '已复制 $count 页',
      PageBatchAction.move => '已剪切 $count 页',
      _ => count == 0 ? '选择页面' : '已选 $count 页',
    };
    void toggleAll() => setState(() {
      _selected.clear();
      if (!all) _selected.addAll(pages.map((p) => p.id));
    });
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 9, 12, 9),
      child: Row(
        children: [
          if (selecting)
            Checkbox(
              tristate: true,
              activeColor: PasteColors.readerAccent,
              value: count == 0
                  ? false
                  : all
                  ? true
                  : null,
              onChanged: pages.isEmpty ? null : (_) => toggleAll(),
            )
          else
            const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: selecting ? toggleAll : null,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ),
          if (!selecting)
            TextButton(
              onPressed: _busy ? null : _finish,
              child: Text(_pending == PageBatchAction.move ? '撤销' : '完成'),
            )
          else
            PopupMenuButton<_Action>(
              tooltip: '管理所选页面',
              position: PopupMenuPosition.under,
              shape: _menuShape,
              clipBehavior: Clip.antiAlias,
              elevation: 3,
              onOpened: () => widget.onMenuVisibility(true),
              onCanceled: () => widget.onMenuVisibility(false),
              onSelected: (action) {
                widget.onMenuVisibility(false);
                _manage(action);
              },
              itemBuilder: (_) => [
                for (final (action, title) in const [
                  (_Action.copy, '复制'),
                  (_Action.cut, '剪切'),
                  (_Action.delete, '删除'),
                  (_Action.export, '导出所选页…'),
                ])
                  PopupMenuItem(
                    value: action,
                    height: 40,
                    enabled:
                        count > 0 &&
                        vm.canExport &&
                        (!all ||
                            action == _Action.copy ||
                            action == _Action.export),
                    child: Text(title, style: const TextStyle(fontSize: 14)),
                  ),
              ],
              child: const _DropButton(label: '管理'),
            ),
        ],
      ),
    );
  }
}

class _ViewLabel extends StatelessWidget {
  const _ViewLabel(this.mode, {required this.selected});
  final _View mode;
  final bool selected;

  @override
  Widget build(BuildContext context) => Container(
    height: 38,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: selected ? PasteColors.readerAccent.withValues(alpha: .23) : null,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      children: [
        SizedBox(
          width: 24,
          child: selected ? const Icon(Icons.check_rounded, size: 18) : null,
        ),
        Icon(
          mode == _View.pages
              ? Icons.grid_view_rounded
              : Icons.format_list_bulleted_rounded,
          size: 18,
        ),
        const SizedBox(width: 10),
        Text(
          mode == _View.pages ? '页面' : '文档目录',
          style: const TextStyle(fontSize: 14),
        ),
      ],
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });
  final String tooltip;
  final VoidCallback? onPressed;
  final Widget icon;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 34,
    child: IconButton(
      padding: EdgeInsets.zero,
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        shape: const CircleBorder(),
        side: BorderSide(
          color: onPressed == null
              ? PasteColors.border
              : PasteColors.readerAccent,
        ),
      ),
    ),
  );
}

class _DropButton extends StatelessWidget {
  const _DropButton({this.icon, this.label});
  final IconData? icon;
  final String? label;

  @override
  Widget build(BuildContext context) => Container(
    height: 34,
    padding: const EdgeInsets.symmetric(horizontal: 9),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: PasteColors.readerAccent),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) Icon(icon, size: 17),
        if (label != null) Text(label!, style: const TextStyle(fontSize: 13)),
        SizedBox(width: label == null ? 3 : 14),
        const Icon(Icons.expand_more_rounded, size: 16),
      ],
    ),
  );
}

class _ResizeEdge extends StatefulWidget {
  const _ResizeEdge({required this.onResize});
  final ValueChanged<double> onResize;
  @override
  State<_ResizeEdge> createState() => _ResizeEdgeState();
}

class _ResizeEdgeState extends State<_ResizeEdge> {
  bool _hover = false;
  bool _drag = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: GestureDetector(
      key: const ValueKey('reader-sidebar-resize'),
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) => setState(() => _drag = true),
      onHorizontalDragUpdate: (d) => widget.onResize(d.delta.dx),
      onHorizontalDragEnd: (_) => setState(() => _drag = false),
      onHorizontalDragCancel: () => setState(() => _drag = false),
      child: SizedBox(
        width: 10,
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: _hover || _drag ? 3 : 1,
            color: _hover || _drag
                ? PasteColors.readerAccent
                : Colors.transparent,
          ),
        ),
      ),
    ),
  );
}

/// PDF destinations refer to original page numbers. Keep the original
/// destination through insertions and moves, with a copy as a fallback.
class ReaderOutline extends StatefulWidget {
  const ReaderOutline({
    super.key,
    required this.entries,
    this.generated = false,
    required this.pages,
    required this.current,
    required this.folded,
    required this.onNavigate,
  });

  final List<PdfOutlineNode> entries;
  final bool generated;
  final List<PageLayout> pages;
  final int current;
  final bool folded;
  final void Function(int, double?) onNavigate;

  @override
  State<ReaderOutline> createState() => _ReaderOutlineState();
}

typedef _OutlineRow = ({PdfOutlineNode node, int depth, int? page});

class _ReaderOutlineState extends State<ReaderOutline> {
  static const _height = 42.0;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  String _query = '';
  final _exceptions = Set<PdfOutlineNode>.identity();
  final _rows = <_OutlineRow>[];
  int _active = -1;
  PdfOutlineNode? _chosen;

  @override
  void initState() {
    super.initState();
    _rebuild();
  }

  @override
  void didUpdateWidget(ReaderOutline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entries != oldWidget.entries ||
        widget.folded != oldWidget.folded) {
      _exceptions.clear();
      _rebuild();
    } else if (widget.pages != oldWidget.pages) {
      _rebuild();
    } else if (widget.current != oldWidget.current) {
      _locate();
    }
  }

  bool _expanded(PdfOutlineNode node) =>
      _exceptions.contains(node) == widget.folded;

  void _rebuild({bool reveal = true}) {
    final positions = <int, int>{};
    for (final page in widget.pages) {
      final source = page.pdfIndex;
      if (source != null &&
          (!positions.containsKey(source) || page.id == 'source:$source')) {
        positions[source] = page.pageIndex;
      }
    }
    _rows.clear();
    void visit(List<PdfOutlineNode> nodes, int depth) {
      for (final node in nodes) {
        final dest = node.dest;
        if (_query.isEmpty || node.title.toLowerCase().contains(_query)) {
          _rows.add((
            node: node,
            depth: _query.isEmpty ? depth : 0,
            page: dest == null ? null : positions[dest.pageNumber - 1],
          ));
        }
        if (node.children.isNotEmpty &&
            (_query.isNotEmpty || _expanded(node))) {
          visit(node.children, depth + 1);
        }
      }
    }

    visit(widget.entries, 0);
    _locate(reveal: reveal);
  }

  void _locate({bool reveal = true}) {
    _active = -1;
    var closest = -1;
    for (var i = 0; i < _rows.length; i++) {
      final page = _rows[i].page;
      if (page != null &&
          page <= widget.current &&
          (page > closest ||
              (page == closest && identical(_rows[i].node, _chosen)))) {
        closest = page;
        _active = i;
      }
    }
    if (!reveal || _active < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _active < 0) return;
      final position = _scroll.position;
      final top = _active * _height;
      if (top < _scroll.offset ||
          top + _height > _scroll.offset + position.viewportDimension) {
        _scroll.jumpTo(
          (top - position.viewportDimension * .3).clamp(
            0,
            position.maxScrollExtent,
          ),
        );
      }
    });
  }

  void _toggle(PdfOutlineNode node) => setState(() {
    if (!_exceptions.add(node)) _exceptions.remove(node);
    _rebuild(reveal: false);
  });

  void _go(_OutlineRow row) {
    setState(() {
      _chosen = row.node;
      _active = _rows.indexWhere((entry) => identical(entry.node, row.node));
    });
    final dest = row.node.dest!;
    final top = switch (dest.command) {
      PdfDestCommand.xyz => dest.params?.elementAtOrNull(1),
      PdfDestCommand.fitH || PdfDestCommand.fitBH => dest.params?.firstOrNull,
      PdfDestCommand.fitR => dest.params?.elementAtOrNull(3),
      _ => null,
    };
    widget.onNavigate(row.page!, top);
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 2, 10, 9),
        child: TextField(
          controller: _search,
          style: const TextStyle(fontSize: 13),
          onChanged: _filter,
          onSubmitted: (_) {
            final first = _rows.where((r) => r.page != null).firstOrNull;
            if (first != null) _go(first);
          },
          decoration: InputDecoration(
            hintText: widget.generated ? '搜索自动识别的目录' : '搜索目录',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 34,
            ),
            suffixIconConstraints: const BoxConstraints(
              maxWidth: 36,
              maxHeight: 34,
            ),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空目录搜索',
                    onPressed: () {
                      _search.clear();
                      _filter('');
                    },
                    icon: const Icon(Icons.close_rounded, size: 16),
                  ),
            filled: true,
            fillColor: const Color(0xFFF3F3F6),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(17),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(17),
              borderSide: BorderSide(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: _rows.isEmpty
            ? const Center(
                child: Text(
                  '没有匹配的章节',
                  style: TextStyle(color: PasteColors.inkMuted, fontSize: 13),
                ),
              )
            : _list(),
      ),
    ],
  );

  void _filter(String value) {
    setState(() {
      _query = value.trim().toLowerCase();
      _rebuild(reveal: _query.isEmpty);
    });
    if (_query.isNotEmpty && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _list() => Padding(
    padding: const EdgeInsets.only(right: 10),
    child: ListView.builder(
      controller: _scroll,
      itemCount: _rows.length,
      itemExtent: _height,
      itemBuilder: (context, index) {
        final row = _rows[index];
        final node = row.node;
        final group = node.children.isNotEmpty && _query.isEmpty;
        final active = index == _active;
        final color = Theme.of(context).colorScheme.primary;
        return Material(
          color: active ? color.withValues(alpha: .11) : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          child: InkWell(
            onTap: row.page != null
                ? () => _go(row)
                : group
                ? () => _toggle(node)
                : null,
            child: Padding(
              padding: EdgeInsets.only(left: math.min(68, row.depth * 14.0)),
              child: Row(
                children: [
                  if (group)
                    InkWell(
                      onTap: () => _toggle(node),
                      child: SizedBox.square(
                        dimension: 32,
                        child: Icon(
                          _expanded(node)
                              ? Icons.expand_more_rounded
                              : Icons.chevron_right_rounded,
                          size: 18,
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 32),
                  Expanded(
                    child: Tooltip(
                      message: node.title,
                      child: Text(
                        node.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.25,
                          color: active
                              ? color
                              : row.page == null && !group
                              ? PasteColors.inkMuted
                              : PasteColors.ink,
                          fontWeight: active || group
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                  if (row.page != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        '${row.page! + 1}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: PasteColors.inkMuted,
                        ),
                      ),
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
