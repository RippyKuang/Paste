import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../../domain/models/translation.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'ink_tool_panel.dart';

/// Finger input belongs to the device. Paper and margins belong to the open file.
class CanvasSettingsDialog extends StatefulWidget {
  const CanvasSettingsDialog({super.key, required this.vm});
  final CanvasViewModel vm;

  @override
  State<CanvasSettingsDialog> createState() => _CanvasSettingsDialogState();
}

class _CanvasSettingsDialogState extends State<CanvasSettingsDialog> {
  CanvasViewModel get vm => widget.vm;
  SheetConfig get sheet => vm.canvas.sheetConfig;
  late final _width = TextEditingController(
    text: sheet.customWidthPt.round().toString(),
  );
  late final _height = TextEditingController(
    text: sheet.customHeightPt.round().toString(),
  );

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vm,
    builder: (context, _) => AlertDialog(
      title: const Text(
        '设置',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      titlePadding: const EdgeInsets.fromLTRB(20, 19, 20, 12),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _heading(Icons.touch_app_outlined, '单指功能'),
              _choices(
                selected: vm.fingerAction,
                options: const {
                  FingerAction.erase: '擦除',
                  FingerAction.pan: '平移',
                  FingerAction.useTool: '跟随工具',
                },
                onSelect: vm.setFingerAction,
              ),
              if (vm.fingerAction == FingerAction.erase) EraserControls(vm: vm),
              const Divider(height: 28),
              _heading(Icons.aspect_ratio_rounded, '纸张大小'),
              _choices(
                selected: sheet.sizeMode,
                options: {
                  if (!vm.item.isStandaloneNote) CanvasSizeMode.margins: '四周留白',
                  CanvasSizeMode.customSize: '自定义宽高',
                  CanvasSizeMode.infinite: '无限画布',
                },
                onSelect: (mode) =>
                    vm.updateSheetConfig(sheet.copyWith(sizeMode: mode)),
              ),
              const SizedBox(height: 16),
              if (sheet.sizeMode == CanvasSizeMode.margins) ...[
                Row(
                  children: [
                    _field(
                      '左留白',
                      sheet.leftMarginPt,
                      (v) => sheet.copyWith(leftMarginPt: v),
                    ),
                    const SizedBox(width: 12),
                    _field(
                      '右留白',
                      sheet.rightMarginPt,
                      (v) => sheet.copyWith(rightMarginPt: v),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _field(
                      '上留白',
                      sheet.topMarginPt,
                      (v) => sheet.copyWith(topMarginPt: v),
                      max: 3000,
                    ),
                    const SizedBox(width: 12),
                    _field(
                      '下留白',
                      sheet.bottomMarginPt,
                      (v) => sheet.copyWith(bottomMarginPt: v),
                      max: 3000,
                    ),
                  ],
                ),
              ] else if (sheet.sizeMode == CanvasSizeMode.customSize)
                ..._customPaper()
              else
                Text(
                  vm.item.isStandaloneNote
                      ? '可在任意位置书写、插入文字和图片。'
                      : '可在 PDF 四周任意位置书写和摆放笔记。',
                  style: const TextStyle(
                    fontSize: 13,
                    color: PasteColors.inkMuted,
                  ),
                ),
              const Divider(height: 28),
              if (!vm.item.isStandaloneNote) ...[
                _heading(Icons.translate_rounded, '划词翻译'),
                _choices(
                  selected: vm.translator.value,
                  options: const {
                    TranslationMode.automatic: '自动',
                    TranslationMode.offline: '仅离线',
                    TranslationMode.disabled: '关闭',
                  },
                  onSelect: (mode) {
                    try {
                      vm.translator.setMode(mode);
                    } on FileSystemException {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('本次设置已生效，但无法保存到设备')),
                      );
                    }
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  switch (vm.translator.value) {
                    TranslationMode.automatic =>
                      '优先查离线英汉词典。句子和未收录的词会发送给 Google 翻译，译为简体中文。',
                    TranslationMode.offline => '仅在本机查英汉词典，不发送选中文字。',
                    TranslationMode.disabled => '选中文字时只显示批注工具栏。',
                  },
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: PasteColors.inkMuted,
                  ),
                ),
                const Divider(height: 28),
              ],
              _heading(Icons.grid_on_outlined, '背景底纹'),
              _choices(
                selected: sheet.bgPattern,
                options: {
                  for (final paper in PaperBackground.values)
                    paper: paper.label,
                },
                onSelect: (pattern) =>
                    vm.updateSheetConfig(sheet.copyWith(bgPattern: pattern)),
              ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(12, 12, 20, 14),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          style: TextButton.styleFrom(foregroundColor: PasteColors.ink),
          child: const Text('适配并关闭'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, false),
          style: FilledButton.styleFrom(backgroundColor: PasteColors.ink),
          child: const Text('确定'),
        ),
      ],
    ),
  );

  Widget _heading(IconData icon, String title) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Icon(icon, color: PasteColors.ink, size: 18),
        const SizedBox(width: 7),
        Text(
          title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

  Widget _choices<T>({
    required T selected,
    required Map<T, String> options,
    required ValueChanged<T> onSelect,
  }) => Material(
    color: PasteColors.sidebar,
    borderRadius: BorderRadius.circular(11),
    child: Padding(
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          for (final entry in options.entries)
            Expanded(
              child: Semantics(
                selected: entry.key == selected,
                button: true,
                child: Material(
                  color: entry.key == selected
                      ? Colors.white
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  elevation: entry.key == selected ? 1 : 0,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => onSelect(entry.key),
                    child: SizedBox(
                      height: 37,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            entry.value,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: entry.key == selected
                                  ? PasteColors.ink
                                  : const Color(0xFF616166),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _field(
    String label,
    double value,
    SheetConfig Function(double) change, {
    double min = 0,
    double max = 5000,
    TextEditingController? controller,
  }) => Expanded(
    child: TextFormField(
      key: ValueKey(label),
      controller: controller,
      initialValue: controller == null ? value.round().toString() : null,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      cursorColor: PasteColors.ink,
      decoration: InputDecoration(
        labelText: label,
        suffixText: 'pt',
        floatingLabelStyle: const TextStyle(color: PasteColors.ink),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5),
          borderSide: const BorderSide(color: PasteColors.ink),
        ),
      ),
      onChanged: (raw) {
        final parsed = double.tryParse(raw);
        if (parsed == null || !parsed.isFinite || parsed < min) return;
        vm.updateSheetConfig(change(parsed.clamp(min, max)));
      },
    ),
  );

  List<Widget> _customPaper() => [
    DropdownButton<CanvasPreset>(
      value: CanvasPreset.builtins
          .where((preset) => preset.id == sheet.presetName)
          .firstOrNull,
      isExpanded: true,
      hint: const Text('选择纸张预设'),
      items: [
        for (final preset in CanvasPreset.builtins)
          DropdownMenuItem(
            value: preset,
            child: Text(preset.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (preset) {
        if (preset == null) return;
        _width.text = preset.widthPt.round().toString();
        _height.text = preset.heightPt.round().toString();
        vm.updateSheetConfig(
          sheet.copyWith(
            presetName: preset.id,
            customWidthPt: preset.widthPt,
            customHeightPt: preset.heightPt,
          ),
        );
      },
    ),
    const SizedBox(height: 12),
    Row(
      children: [
        _field(
          '画布总宽度',
          sheet.customWidthPt,
          (v) => sheet.copyWith(presetName: 'custom', customWidthPt: v),
          min: 300,
          max: 12000,
          controller: _width,
        ),
        const SizedBox(width: 12),
        _field(
          '画布总高度',
          sheet.customHeightPt,
          (v) => sheet.copyWith(presetName: 'custom', customHeightPt: v),
          min: 300,
          max: 12000,
          controller: _height,
        ),
      ],
    ),
    if (!vm.item.isStandaloneNote)
      Row(
        children: [
          const Text('PDF 水平位置', style: TextStyle(fontSize: 13)),
          Expanded(
            child: Slider(
              activeColor: PasteColors.ink,
              value: sheet.pdfAnchorXRatio.clamp(0, 1),
              onChanged: (v) =>
                  vm.updateSheetConfig(sheet.copyWith(pdfAnchorXRatio: v)),
            ),
          ),
          Text('${(sheet.pdfAnchorXRatio * 100).round()}%'),
        ],
      ),
  ];
}
