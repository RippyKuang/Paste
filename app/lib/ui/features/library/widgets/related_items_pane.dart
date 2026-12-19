import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';
import 'link_picker_dialog.dart';

class RelatedItemsPane extends StatefulWidget {
  const RelatedItemsPane({
    super.key,
    required this.vm,
    required this.item,
    required this.onOpen,
  });

  final LibraryViewModel vm;
  final LiteratureItem item;
  final ValueChanged<LiteratureItem> onOpen;

  @override
  State<RelatedItemsPane> createState() => _RelatedItemsPaneState();
}

class _RelatedItemsPaneState extends State<RelatedItemsPane> {
  LibraryViewModel get vm => widget.vm;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(RelatedItemsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _load();
  }

  void _load({bool refresh = false}) {
    if (widget.item.isStandaloneNote) return;
    unawaited(vm.citations.load(vm.allItems, widget.item, refresh: refresh));
  }

  Future<void> _addLink() async {
    final source = widget.item.id;
    final result = await showDialog<LinkSelection>(
      context: context,
      builder: (_) => LinkPickerDialog(vm: vm, sourceId: source),
    );
    if (result == null || !mounted) return;
    await vm.addLink(
      srcItemId: source,
      dstItemId: result.itemId,
      label: result.label,
    );
  }

  void _select(LiteratureItem target) {
    // Opening an out-of-scope target must not discard the user's search.
    if (vm.items.any((i) => i.id == target.id)) {
      vm.selectItem(target.id);
    } else {
      widget.onOpen(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final index = vm.citations;
    final item = widget.item;
    final links = vm.selectedItemLinks;
    final manual = [
      for (final link in [...links.outgoing, ...links.backlinks])
        if (link.srcItemId == item.id || link.dstItemId == item.id)
          if (vm.findItemById(
                link.srcItemId == item.id ? link.dstItemId : link.srcItemId,
              )
              case final target?)
            (target: target, link: link),
    ];
    return ListenableBuilder(
      listenable: index,
      builder: (context, _) {
        final outgoing = item.isStandaloneNote
            ? const <String, String>{}
            : index.references(item.id);
        final incoming = item.isStandaloneNote
            ? const <String, String>{}
            : index.citedBy(item.id);
        final subtitle = switch (item.pdfSha256) {
          _ when index.unreadable(item.pdfSha256) => '无法读取此 PDF',
          null => '未关联 PDF，仍可查找库内被引',
          _ when index.noReferences(item.id) => '未能从本地 PDF 识别参考文献',
          _ => '未匹配到库内参考文献',
        };
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: item.isStandaloneNote
                          ? '可手动关联文献或独立笔记'
                          : '在整个文库中匹配本机 PDF 的参考文献，扫描件和未下载的 PDF 可能缺少结果。',
                      child: Text(
                        item.isStandaloneNote ? '手动关联' : '库内文献',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (!item.isStandaloneNote)
                    IconButton(
                      tooltip: '重新匹配库内引用',
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      onPressed: index.busy
                          ? null
                          : () => setState(() => _load(refresh: true)),
                    ),
                  TextButton.icon(
                    onPressed: _addLink,
                    icon: const Icon(Icons.add_link_rounded, size: 17),
                    label: const Text('添加关联', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
            ),
            if (!item.isStandaloneNote && index.busy)
              LinearProgressIndicator(
                minHeight: 2,
                value: index.total == 0 ? null : index.completed / index.total,
              ),
            Expanded(
              child: ListView(
                key: ValueKey(item.id),
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                children: [
                  if (!item.isStandaloneNote) ...[
                    if (index.busy)
                      _message(
                        index.total == 0
                            ? '正在匹配库内引用…'
                            : '正在分析本地 PDF  ${index.completed} / ${index.total}',
                      )
                    else if (index.failed)
                      _message('分析未完成，请点击刷新重试'),
                    _section('引用', outgoing.length),
                    ..._citations(outgoing),
                    if (outgoing.isEmpty && !index.busy && !index.failed)
                      _message(subtitle),
                    _section('被引', incoming.length),
                    ..._citations(incoming),
                    if (incoming.isEmpty && !index.busy && !index.failed)
                      _message('未找到引用本文的库内文献'),
                    _section('手动关联', manual.length),
                  ],
                  if (manual.isEmpty) _message('暂无手动关联'),
                  for (final entry in manual)
                    _row(entry.target, link: entry.link),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _section(String label, int count) => Padding(
    padding: const EdgeInsets.fromLTRB(1, 8, 1, 7),
    child: Row(
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 6),
        Text(
          '$count',
          style: const TextStyle(fontSize: 12, color: PasteColors.inkMuted),
        ),
        const SizedBox(width: 8),
        const Expanded(child: Divider()),
      ],
    ),
  );

  Widget _message(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 3, 0, 9),
    child: Text(
      label,
      style: const TextStyle(fontSize: 12.5, color: PasteColors.inkMuted),
    ),
  );

  Iterable<Widget> _citations(Map<String, String> citations) sync* {
    for (final match in citations.entries) {
      final target = vm.findItemById(match.key);
      if (target == null) continue;
      yield _row(
        target,
        via: switch (match.value) {
          'doi' => 'DOI 匹配',
          'arxiv' => 'arXiv 匹配',
          _ => '标题匹配',
        },
      );
    }
  }

  Widget _row(LiteratureItem target, {String? via, DocLinkModel? link}) {
    final details = [
      if (target.authors.isNotEmpty) target.zoteroCreatorDisplay,
      ?target.year?.toString(),
      ?via,
      if (link != null && link.label.isNotEmpty) link.label,
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _select(target),
              onDoubleTap: () => widget.onOpen(target),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 7, 5, 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      target.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: PasteColors.ink,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        details,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: PasteColors.inkMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (link != null)
            IconButton(
              tooltip: '移除关联',
              icon: const Icon(Icons.close_rounded, size: 16),
              onPressed: () => vm.deleteLink(link.id),
            )
          else
            IconButton(
              tooltip: '打开文献',
              icon: const Icon(Icons.open_in_new_rounded, size: 15),
              onPressed: () => widget.onOpen(target),
            ),
        ],
      ),
    );
  }
}
