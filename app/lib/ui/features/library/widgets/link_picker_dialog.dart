import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';

typedef LinkSelection = ({String itemId, String label});

class LinkPickerDialog extends StatefulWidget {
  const LinkPickerDialog({super.key, required this.vm, required this.sourceId});

  final LibraryViewModel vm;
  final String sourceId;

  @override
  State<LinkPickerDialog> createState() => _LinkPickerDialogState();
}

class _LinkPickerDialogState extends State<LinkPickerDialog> {
  final _search = TextEditingController();
  final _list = ScrollController();
  final _index = <LiteratureItem, String>{};
  late List<LiteratureItem> _matches;
  LiteratureItem? _selected;
  String _label = '';

  @override
  void initState() {
    super.initState();
    final vm = widget.vm;
    final excluded = {
      widget.sourceId,
      for (final link in vm.selectedItemLinks.outgoing) link.dstItemId,
      for (final link in vm.selectedItemLinks.backlinks) link.srcItemId,
    };
    final tags = {for (final tag in vm.tags) tag.id: tag.name};
    for (final item in vm.allItems) {
      if (excluded.contains(item.id)) continue;
      _index[item] = [
        item.title,
        for (final a in item.authors) a.displayName,
        item.venue,
        ?item.year?.toString(),
        item.citekey,
        ?item.doi,
        ?item.arxivId,
        for (final tagId in item.tagIds) ?tags[tagId],
      ].join(' ').toLowerCase();
    }
    _matches = _index.keys.toList();
  }

  @override
  void dispose() {
    _search.dispose();
    _list.dispose();
    super.dispose();
  }

  void _filter(String query) {
    final terms = query.toLowerCase().trim().split(RegExp(r'\s+'));
    if (_list.hasClients) _list.jumpTo(0);
    setState(() {
      _matches = [
        for (final entry in _index.entries)
          if (terms.every(entry.value.contains)) entry.key,
      ];
      if (!_matches.contains(_selected)) _selected = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 510, maxHeight: 490),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '添加关联文献',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _search,
                autofocus: true,
                onChanged: _filter,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  hintText: '搜索标题、作者、年份、标签、DOI 或 arXiv',
                  prefixIcon: const Icon(Icons.search_rounded, size: 19),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () {
                            _search.clear();
                            _filter('');
                          },
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _matches.isEmpty
                    ? Center(
                        child: Text(
                          _index.isEmpty ? '没有可添加的条目' : '没有匹配的条目',
                          style: const TextStyle(color: PasteColors.inkMuted),
                        ),
                      )
                    : ListView.builder(
                        controller: _list,
                        itemCount: _matches.length,
                        itemBuilder: (_, i) {
                          final item = _matches[i];
                          final selected = item == _selected;
                          final details = [
                            if (item.isStandaloneNote) '独立笔记',
                            if (item.authors.isNotEmpty)
                              item.zoteroCreatorDisplay,
                            ?item.year?.toString(),
                            if (item.venue.isNotEmpty) item.venue,
                            if (item.venue.isEmpty) ?item.doi ?? item.arxivId,
                          ].join(' · ');
                          return ListTile(
                            selected: selected,
                            selectedTileColor: PasteColors.rowSelected,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(5),
                            ),
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            title: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14),
                            ),
                            subtitle: details.isEmpty
                                ? null
                                : Text(
                                    details,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                            trailing: selected
                                ? const Icon(Icons.check_rounded, size: 18)
                                : null,
                            onTap: () => setState(() => _selected = item),
                          );
                        },
                      ),
              ),
              const Divider(),
              TextField(
                decoration: const InputDecoration(hintText: '关联说明（可选）'),
                style: const TextStyle(fontSize: 14),
                onChanged: (value) => _label = value,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _selected == null
                        ? null
                        : () => Navigator.pop<LinkSelection>(context, (
                            itemId: _selected!.id,
                            label: _label.trim(),
                          )),
                    child: const Text('关联'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
