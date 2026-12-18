import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';

/// Docked live Typst & Markdown (+MiTeX) editor that updates the transparent
/// spatial note block in real time completely offline via Rust `paste_typst`.
class NoteEditorPanel extends StatefulWidget {
  const NoteEditorPanel({
    super.key,
    required this.vm,
    required this.note,
    this.focusNode,
    this.isBottomSheet = false,
  });

  final CanvasViewModel vm;
  final NoteBlockModel note;
  final FocusNode? focusNode;
  final bool isBottomSheet;

  @override
  State<NoteEditorPanel> createState() => _NoteEditorPanelState();
}

class _NoteEditorPanelState extends State<NoteEditorPanel> {
  String? _boundNoteId;
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController();
    _syncIfNeeded();
  }

  @override
  void didUpdateWidget(covariant NoteEditorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncIfNeeded();
  }

  void _syncIfNeeded() {
    if (_boundNoteId != widget.note.id || _ctrl.text != widget.note.content) {
      _boundNoteId = widget.note.id;
      _ctrl.text = widget.note.content;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final render = widget.vm.renderResultForNote(widget.note.id);
    final isTypst = widget.note.format == NoteFormat.typst;

    return Container(
      width: widget.isBottomSheet ? double.infinity : 420,
      decoration: BoxDecoration(
        color: PasteColors.surface,
        border: widget.isBottomSheet
            ? const Border(top: BorderSide(color: PasteColors.border))
            : const Border(left: BorderSide(color: PasteColors.border)),
        boxShadow: [
          BoxShadow(
            color: const Color(0x180F172A),
            blurRadius: 16,
            offset: widget.isBottomSheet
                ? const Offset(0, -4)
                : const Offset(-4, 0),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: Format Switcher + Offline Latency Pill + Delete/Close
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            decoration: const BoxDecoration(
              color: PasteColors.sidebar,
              border: Border(bottom: BorderSide(color: PasteColors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: SegmentedButton<NoteFormat>(
                      showSelectedIcon: !widget.isBottomSheet,
                      segments: const [
                        ButtonSegment(
                          value: NoteFormat.markdown,
                          label: Text(
                            'Markdown',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                        ButtonSegment(
                          value: NoteFormat.typst,
                          label: Text('Typst', style: TextStyle(fontSize: 13)),
                        ),
                      ],
                      selected: {widget.note.format},
                      onSelectionChanged: (s) =>
                          widget.vm.updateNoteFormat(widget.note.id, s.first),
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ),
                if (render != null && !widget.isBottomSheet)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: render.ok
                          ? PasteColors.emerald.withValues(alpha: 0.12)
                          : PasteColors.crimson.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      render.ok ? '${render.elapsedMs} ms · 离线' : '语法检查中',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: render.ok
                            ? PasteColors.emerald
                            : PasteColors.crimson,
                      ),
                    ),
                  ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: '删除笔记块',
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    size: 19,
                    color: PasteColors.crimson,
                  ),
                  onPressed: () => widget.vm.deleteNote(widget.note.id),
                ),
                IconButton(
                  tooltip: '收起编辑器',
                  icon: const Icon(Icons.close_rounded, size: 19),
                  onPressed: widget.vm.closeNoteEditor,
                ),
              ],
            ),
          ),

          // Source Editor (clean distraction-free authoring)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: TextField(
                key: ValueKey(widget.note.id),
                focusNode: widget.focusNode,
                controller: _ctrl,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 14.5,
                  height: 1.55,
                  color: PasteColors.ink,
                ),
                decoration: InputDecoration(
                  hintText: isTypst ? '编写原生 Typst 公式与推导（透明背景，支持 @citekey 引用）…' : '编写 Markdown 与 LaTeX 公式 (\$...\$ / \$\$...\$\$，透明背景离线渲染)…',
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                ),
                onChanged: (val) =>
                    widget.vm.updateEditingNoteContent(widget.note.id, val),
              ),
            ),
          ),

          // Diagnostics (never blanks out previous good preview on canvas!)
          if (render != null && render.diagnostics.isNotEmpty)
            Container(
              constraints: BoxConstraints(
                maxHeight: widget.isBottomSheet ? 56 : 110,
              ),
              padding: const EdgeInsets.all(10),
              decoration: const BoxDecoration(
                color: Color(0xFFFEF2F2),
                border: Border(top: BorderSide(color: Color(0xFFFECACA))),
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final d in render.diagnostics)
                    Text(
                      '${d.line != null ? 'L${d.line}:${d.col ?? 1} ' : ''}${d.message}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontFamily: 'monospace',
                        color: PasteColors.crimson,
                      ),
                    ),
                ],
              ),
            ),

          if (!widget.isBottomSheet)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: const BoxDecoration(
                color: PasteColors.sidebar,
                border: Border(top: BorderSide(color: PasteColors.border)),
              ),
              child: Text(
                '宽度 ${widget.note.anchor.widthPt.round()} pt · 拖拽画布中笔记右边缘可调整排版宽度',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: PasteColors.inkMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
