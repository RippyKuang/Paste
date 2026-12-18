import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';

class SelectionCircle extends StatelessWidget {
  const SelectionCircle(this.selected, {super.key});

  final bool selected;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: selected,
    child: Icon(
      selected
          ? Icons.check_circle_rounded
          : Icons.radio_button_unchecked_rounded,
      color: selected ? PasteColors.accent : PasteColors.inkMuted,
      size: 21,
    ),
  );
}

/// Long-press management is independent of the active tag filter and of
/// membership chips, so cancelling cannot alter which papers match.
class LibraryTags extends StatefulWidget {
  const LibraryTags({super.key, required this.vm, this.item, this.filterToken});
  final LibraryViewModel vm;
  final LiteratureItem? item;
  final Widget Function(TagModel tag)? filterToken;

  @override
  State<LibraryTags> createState() => _LibraryTagsState();
}

class _LibraryTagsState extends State<LibraryTags> {
  final _marked = <String>{};
  bool _deleting = false;

  void _toggle(String id) => setState(() {
    if (!_marked.add(id)) _marked.remove(id);
  });

  Future<void> _confirm() async {
    final tags = widget.vm.tags
        .where((tag) => _marked.contains(tag.id))
        .toList();
    if (tags.isEmpty || _deleting) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${tags.length} 个标签？'),
        scrollable: true,
        content: Text(
          '${tags.map((tag) => tag.name).join('、')}\n\n会从整个文库移除这些标签，论文和笔记都会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: PasteColors.crimson),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除标签'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    setState(() => _deleting = true);
    try {
      await widget.vm.deleteTags(tags.map((tag) => tag.id));
      _marked.clear();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能删除全部标签，请重试')));
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  void didUpdateWidget(LibraryTags oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item?.id != widget.item?.id) _marked.clear();
    if (_marked.isNotEmpty) {
      _marked.retainAll(widget.vm.tags.map((tag) => tag.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final vm = widget.vm;
    final filtering = widget.filterToken != null;
    final tags = filtering ? vm.filteredTags : vm.tags;
    final touch = Theme.of(context).platform == TargetPlatform.android;
    final list = Wrap(
      spacing: 6,
      runSpacing: 5,
      children: [
        for (final t in tags)
          if (_marked.isNotEmpty)
            ActionChip(
              onPressed: _deleting ? null : () => _toggle(t.id),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(t.name, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 6),
                  SelectionCircle(
                    _marked.contains(t.id),
                    key: ValueKey('tag-select-${t.id}'),
                  ),
                ],
              ),
            )
          else
            GestureDetector(
              onLongPress: touch ? () => _toggle(t.id) : null,
              child:
                  widget.filterToken?.call(t) ??
                  FilterChip(
                    label: Text(t.name, style: const TextStyle(fontSize: 12.5)),
                    selected: widget.item!.tagIds.contains(t.id),
                    visualDensity: VisualDensity.compact,
                    onSelected: (value) =>
                        vm.toggleItemTag(widget.item!.id, t.id, value),
                  ),
            ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_marked.isNotEmpty)
          Row(
            children: [
              IconButton(
                tooltip: '取消标签多选',
                onPressed: _deleting ? null : () => setState(_marked.clear),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
              Expanded(
                child: Text(
                  '已选 ${_marked.length} 个标签',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              IconButton(
                tooltip: '删除标签',
                onPressed: _deleting ? null : _confirm,
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: PasteColors.crimson,
                ),
              ),
            ],
          ),
        if (filtering)
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
              child: list,
            ),
          )
        else
          list,
      ],
    );
  }
}
