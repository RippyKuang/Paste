import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/library_models.dart';
import '../../../core/theme.dart';
import '../view_models/library_view_model.dart';

class ReadingStatusIcon extends StatelessWidget {
  const ReadingStatusIcon(
    this.status, {
    super.key,
    this.showTooltip = false,
    this.size = 16,
  });

  final ReadingStatus status;
  final bool showTooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      PasteTheme.statusIcon(status),
      color: PasteTheme.statusColor(status),
      size: size,
    );
    return showTooltip ? Tooltip(message: status.label, child: icon) : icon;
  }
}

class ReadingStatusLabel extends StatelessWidget {
  const ReadingStatusLabel(this.status, {super.key});

  final ReadingStatus status;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      ReadingStatusIcon(status),
      const SizedBox(width: 8),
      Text(status.label, style: const TextStyle(fontSize: 13.5)),
    ],
  );
}

class ReadingStatusSearchMenu extends StatelessWidget {
  const ReadingStatusSearchMenu(this.vm, {super.key});

  final LibraryViewModel vm;

  @override
  Widget build(BuildContext context) {
    final selected = vm.searchStatuses;
    const check = Icon(
      Icons.check_rounded,
      size: 16,
      color: PasteColors.accent,
    );
    return PopupMenuButton<String>(
      tooltip: '按阅读状态搜索',
      position: PopupMenuPosition.under,
      onSelected: (value) => vm.setSearchStatus(
        value == 'all' ? null : ReadingStatus.fromWire(value),
      ),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'all',
          height: 40,
          child: Row(
            children: [
              const Icon(Icons.search_rounded, size: 16),
              const SizedBox(width: 8),
              const Text('全部状态', style: TextStyle(fontSize: 13.5)),
              const Spacer(),
              if (selected.isEmpty) check,
            ],
          ),
        ),
        const PopupMenuDivider(height: 6),
        for (final status in ReadingStatus.values)
          PopupMenuItem(
            value: status.wireValue,
            height: 40,
            child: Row(
              children: [
                ReadingStatusLabel(status),
                const Spacer(),
                if (selected.contains(status)) check,
              ],
            ),
          ),
      ],
      child: SizedBox(
        width: 42,
        height: 40,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (selected.length == 1)
              ReadingStatusIcon(selected.single)
            else
              Icon(
                selected.isEmpty
                    ? Icons.search_rounded
                    : Icons.filter_list_rounded,
                size: 18,
                color: selected.isEmpty
                    ? PasteColors.inkMuted
                    : PasteColors.accent,
              ),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: PasteColors.inkMuted,
            ),
          ],
        ),
      ),
    );
  }
}
