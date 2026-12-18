import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'ink_color_panel.dart';
import 'ink_tool_panel.dart';

/// A fixed row above the canvas. The tool and color menus share the same
/// controls on desktop, tablet and phone.
class CanvasToolbar extends StatelessWidget {
  static const height = 52.0;

  const CanvasToolbar({
    super.key,
    required this.vm,
    required this.viewportSize,
    required this.onBack,
    required this.onSidebar,
    required this.onMenuVisibility,
    required this.onInsertImage,
    required this.onSettings,
    required this.onPreamble,
    required this.onExportPdf,
    this.navigation,
    this.onCamera,
  });

  final CanvasViewModel vm;
  final Size viewportSize;
  final Widget? navigation;
  final VoidCallback onSidebar;
  final VoidCallback onBack, onInsertImage, onSettings, onPreamble, onExportPdf;
  final VoidCallback? onCamera;
  final ValueChanged<bool> onMenuVisibility;

  void _zoom(double factor) =>
      vm.zoomAt(viewportSize.center(Offset.zero), factor, viewportSize);

  @override
  Widget build(BuildContext context) => Material(
    color: PasteColors.toolbarBg,
    shape: const Border(bottom: BorderSide(color: PasteColors.border)),
    child: IconTheme(
      data: const IconThemeData(color: PasteColors.ink, size: 22),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Keep all actions reachable even in a small split-screen window.
            final minWidth = navigation == null ? 390.0 : 696.0;
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: math.max(minWidth, constraints.maxWidth),
                child: _actions(context, constraints.maxWidth),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _zoomControls() => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      _Button('缩小', const Icon(Icons.remove_rounded), () => _zoom(0.85)),
      _Readout('${(vm.zoom * 100).round()}%'),
      _Button('放大', const Icon(Icons.add_rounded), () => _zoom(1.18)),
    ],
  );

  Widget _actions(BuildContext context, double width) {
    final panelWidth = (width - 24).clamp(240.0, 332.0);
    final desktop = Theme.of(context).platform != TargetPlatform.android;
    final compact = navigation == null;
    final showZoom = width >= (desktop ? 916 : 880);
    final showPaste = desktop && width >= 760;
    final showTitle = width >= 740;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Row(
        mainAxisAlignment: compact
            ? MainAxisAlignment.spaceBetween
            : MainAxisAlignment.start,
        children: [
          _Button('返回文库', const Icon(Icons.arrow_back_rounded), onBack),
          _Button(
            vm.sidebarOpen ? '关闭侧边栏' : '打开侧边栏',
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: vm.sidebarOpen ? PasteColors.tabBarBg : null,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Transform.flip(
                flipX: true,
                child: Icon(
                  Icons.view_sidebar_outlined,
                  color: vm.sidebarOpen ? PasteColors.readerAccent : null,
                ),
              ),
            ),
            onSidebar,
          ),
          if (showTitle)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  vm.item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: PasteColors.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          const _Divider(),
          _Button(
            '撤销',
            const Icon(Icons.undo_rounded),
            vm.canUndo ? vm.undo : null,
          ),
          _Button(
            '重做',
            const Icon(Icons.redo_rounded),
            vm.canRedo ? vm.redo : null,
          ),
          const _Divider(),
          _menu(
            onMenuVisibility: onMenuVisibility,
            label: '选择工具与粗细',
            width: panelWidth,
            buttonWidth: 54,
            icon: Container(
              width: 48,
              height: 36,
              decoration: BoxDecoration(
                color: PasteColors.tabBarBg,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  InkToolIcon(tool: vm.tool, shape: vm.shape),
                  const Icon(Icons.arrow_drop_down_rounded, size: 16),
                ],
              ),
            ),
            children: [InkToolPanel(vm: vm)],
          ),
          _menu(
            onMenuVisibility: onMenuVisibility,
            label: '墨迹颜色',
            width: math.min(300, panelWidth),
            anchorFraction: compact ? 0.7 : 0.5,
            icon: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Color(vm.penColorArgb),
                border: Border.all(color: Colors.black12),
              ),
            ),
            onClose: vm.rememberInkColor,
            children: [InkColorPanel(vm: vm)],
          ),
          _Button('插入图片', const Icon(Icons.image_outlined), onInsertImage),
          if (showPaste)
            _Button(
              '粘贴截图',
              const Icon(Icons.content_paste_rounded),
              () => vm.pasteClipboardImage(viewportSize),
            ),
          if (!compact && !showTitle) const Spacer(),
          if (showZoom) ...[const _Divider(), _zoomControls()],
          if (navigation case final controls?) ...[const _Divider(), controls],
          _menu(
            onMenuVisibility: onMenuVisibility,
            label: '更多操作',
            width: math.min(228, panelWidth),
            anchorFraction: 1,
            icon: const Icon(Icons.more_vert_rounded),
            children: [
              if (!showTitle) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Text(
                    vm.item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: PasteColors.inkMuted,
                      fontSize: 13,
                    ),
                  ),
                ),
                const Divider(height: 1),
              ],
              MenuItemButton(
                leadingIcon: const Icon(Icons.settings_outlined),
                onPressed: onSettings,
                child: const Text('设置'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: vm.canExport ? onExportPdf : null,
                child: const Text('导出 PDF'),
              ),
              if (onCamera != null)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.camera_alt_outlined),
                  onPressed: onCamera,
                  child: const Text('拍照贴图'),
                ),
              if (desktop && !showPaste)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.content_paste_rounded),
                  onPressed: () => vm.pasteClipboardImage(viewportSize),
                  child: const Text('粘贴截图'),
                ),
              if (desktop && !showZoom) _zoomControls(),
              if (desktop && vm.currentPageHasPdf)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.article_outlined),
                  onPressed: () => vm.fitPdfBody(viewportSize),
                  child: const Text('适配正文'),
                ),
              if (desktop || vm.item.isStandaloneNote)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.fit_screen_outlined),
                  onPressed: () => vm.fitCanvas(viewportSize),
                  child: const Text('适配画布'),
                ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.code_rounded),
                onPressed: onPreamble,
                child: const Text('Typst 宏'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Widget _menu({
  required ValueChanged<bool> onMenuVisibility,
  required String label,
  required double width,
  required Widget icon,
  required List<Widget> children,
  double anchorFraction = 0.5,
  double buttonWidth = 44,
  VoidCallback? onClose,
}) => MenuAnchor(
  key: ValueKey(label),
  clipBehavior: Clip.antiAlias,
  onOpen: () => onMenuVisibility(true),
  onClose: () {
    onClose?.call();
    onMenuVisibility(false);
  },
  style: const MenuStyle(
    alignment: Alignment.bottomCenter,
    backgroundColor: WidgetStatePropertyAll(Colors.white),
    surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
    padding: WidgetStatePropertyAll(EdgeInsets.zero),
    elevation: WidgetStatePropertyAll(9),
    shadowColor: WidgetStatePropertyAll(Colors.black26),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
      ),
    ),
  ),
  // Align the same fraction of the button and the panel so the menu stays
  // under the toolbar even when a narrow screen scales it down.
  alignmentOffset: Offset(
    -width * anchorFraction + buttonWidth * (anchorFraction - 0.5),
    10,
  ),
  menuChildren: [
    for (final child in children) SizedBox(width: width, child: child),
  ],
  builder: (context, controller, _) => _Button(
    label,
    icon,
    () => controller.isOpen ? controller.close() : controller.open(),
    width: buttonWidth,
  ),
);

class _Button extends StatelessWidget {
  const _Button(this.label, this.icon, this.onTap, {this.width = 44});
  final String label;
  final Widget icon;
  final VoidCallback? onTap;
  final double width;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: SizedBox(
        width: width,
        height: 48,
        child: Center(
          child: Opacity(opacity: onTap == null ? 0.3 : 1, child: icon),
        ),
      ),
    ),
  );
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) => Container(
    height: 21,
    width: 1,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: PasteColors.border,
  );
}

class _Readout extends StatelessWidget {
  const _Readout(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 52,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 14,
          color: PasteColors.ink,
          fontWeight: FontWeight.w500,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ),
  );
}

/// Shares the top row on wider screens and gets a fixed footer on phones.
class PageNavigation extends StatelessWidget {
  const PageNavigation({
    super.key,
    required this.vm,
    required this.page,
    required this.viewportSize,
    required this.onNotes,
    required this.onSearch,
    required this.onMenuVisibility,
    required this.onDelete,
  });

  final CanvasViewModel vm;
  final int page;
  final Size viewportSize;
  final VoidCallback onNotes, onSearch;
  final ValueChanged<bool> onMenuVisibility;
  final ValueChanged<PageLayout> onDelete;

  Widget _pageMenu(PageLayout current, int total) => _menu(
    label: '页面操作',
    width: 208,
    buttonWidth: 68,
    onMenuVisibility: onMenuVisibility,
    icon: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Readout('${page + 1} / $total'),
        const Icon(Icons.arrow_drop_down_rounded, size: 16),
      ],
    ),
    children: [
      MenuItemButton(
        leadingIcon: const Icon(Icons.vertical_align_top_rounded),
        onPressed: () =>
            vm.editPage(current, PageAction.insertBefore, viewportSize),
        child: const Text('在前面插入空白页'),
      ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.vertical_align_bottom_rounded),
        onPressed: () =>
            vm.editPage(current, PageAction.insertAfter, viewportSize),
        child: const Text('在后面插入空白页'),
      ),
      const Divider(height: 1),
      MenuItemButton(
        leadingIcon: const Icon(Icons.delete_outline_rounded),
        style: MenuItemButton.styleFrom(foregroundColor: PasteColors.crimson),
        onPressed: total > 1 ? () => onDelete(current) : null,
        child: const Text('删除当前页'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final total = vm.layout.pages.length;
    final current = vm.layout.pages.elementAtOrNull(page);
    final searchLabel = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => '正文搜索',
      TargetPlatform.macOS => '正文搜索 (⌘F)',
      _ => '正文搜索 (Ctrl+F)',
    };
    return IconTheme(
      data: const IconThemeData(color: PasteColors.ink, size: 22),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Button(
            '上一页',
            const Icon(Icons.chevron_left_rounded),
            page > 0 ? () => vm.jumpToPage(page - 1, viewportSize) : null,
          ),
          if (current != null)
            _pageMenu(current, total)
          else
            const _Readout('0 / 0'),
          if (current != null && page + 1 == total)
            _Button(
              '新建空白页',
              const SizedBox.square(
                dimension: 28,
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      top: 0,
                      child: Icon(Icons.chevron_right_rounded),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Icon(Icons.add_rounded, size: 16),
                    ),
                  ],
                ),
              ),
              () => vm.editPage(current, PageAction.insertAfter, viewportSize),
            )
          else
            _Button(
              '下一页',
              const Icon(Icons.chevron_right_rounded),
              current == null
                  ? null
                  : () => vm.jumpToPage(page + 1, viewportSize),
            ),
          const _Divider(),
          if (current != null && !current.hasPdf)
            _Button(
              '适配画布',
              const Icon(Icons.fit_screen_outlined),
              () => vm.setFocusMode(false, viewportSize),
            )
          else
            _Button(
              vm.focusMode ? '显示全画布' : '聚焦正文',
              Icon(
                vm.focusMode
                    ? Icons.fit_screen_outlined
                    : Icons.article_outlined,
              ),
              () => vm.setFocusMode(!vm.focusMode, viewportSize),
            ),
          _Button('批注', const Icon(Icons.sticky_note_2_outlined), onNotes),
          _Button(
            searchLabel,
            const Icon(Icons.search_rounded),
            vm.isLoading ? null : onSearch,
          ),
        ],
      ),
    );
  }
}
