import 'package:material_ui/material_ui.dart';

import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';

class CanvasSearchBar extends StatelessWidget {
  static const height = 48.0;

  const CanvasSearchBar({
    super.key,
    required this.vm,
    required this.controller,
    required this.focusNode,
    required this.onClose,
  });

  final CanvasViewModel vm;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final search = vm.search;
    final count = search?.count ?? 0;
    final busy = search?.searching ?? false;
    return Material(
      color: PasteColors.toolbarBg,
      shape: const Border(bottom: BorderSide(color: PasteColors.border)),
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 500),
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  autofocus: true,
                  cursorColor: PasteColors.searchFocus,
                  style: const TextStyle(fontSize: 14, color: PasteColors.ink),
                  textInputAction: TextInputAction.search,
                  onChanged: vm.searchText,
                  onEditingComplete: () {},
                  onSubmitted: (_) => vm.moveSearch(1),
                  decoration: InputDecoration(
                    hintText: vm.item.isStandaloneNote ? '搜索笔记' : '搜索正文',
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                      borderSide: const BorderSide(
                        color: PasteColors.searchFocus,
                      ),
                    ),
                    prefixIconConstraints: const BoxConstraints.tightFor(
                      width: 32,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: PasteColors.inkMuted,
                      size: 19,
                    ),
                    suffixIconConstraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 34,
                    ),
                    suffixIcon: search == null
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            padding: EdgeInsets.zero,
                            icon: const Icon(Icons.cancel_outlined, size: 16),
                            onPressed: () {
                              controller.clear();
                              vm.searchText('');
                              focusNode.requestFocus();
                            },
                          ),
                  ),
                ),
              ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: PasteColors.searchFocus,
                    ),
                  ),
                ),
              if (count > 0 || search != null && !busy)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  constraints: const BoxConstraints(maxWidth: 76),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      count == 0 ? '无结果' : '${search!.index + 1} / $count',
                      style: const TextStyle(
                        fontSize: 13,
                        fontFeatures: [FontFeature.tabularFigures()],
                        color: PasteColors.inkMuted,
                      ),
                    ),
                  ),
                ),
              IconButton(
                tooltip: '上一个结果',
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
                onPressed: count == 0 ? null : () => vm.moveSearch(-1),
              ),
              IconButton(
                tooltip: '下一个结果',
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                onPressed: count == 0 ? null : () => vm.moveSearch(1),
              ),
              IconButton(
                tooltip: '关闭搜索',
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
