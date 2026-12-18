import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';

/// Phone Focus-Mode companion sheet displaying margin Typst/Markdown derivations
/// and image snippets anchored to the current PDF page (or entire document).
class MobileMarginNotesSheet extends StatefulWidget {
  const MobileMarginNotesSheet({
    super.key,
    required this.vm,
    required this.currentPageIndex,
    required this.viewportSize,
    required this.onAddNote,
    required this.onAddImage,
    this.onCapturePhoto,
  });

  final CanvasViewModel vm;
  final int currentPageIndex;
  final Size viewportSize;
  final VoidCallback onAddNote;
  final VoidCallback onAddImage;
  final VoidCallback? onCapturePhoto;

  @override
  State<MobileMarginNotesSheet> createState() => _MobileMarginNotesSheetState();
}

class _MobileMarginNotesSheetState extends State<MobileMarginNotesSheet> {
  bool _showAllPages = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.vm,
      builder: (context, _) {
        final notes = _showAllPages
            ? widget.vm.canvas.notes
            : widget.vm.notesForPage(widget.currentPageIndex);
        final images = _showAllPages
            ? widget.vm.canvas.images
            : widget.vm.imagesForPage(widget.currentPageIndex);

        return SafeArea(
          top: false,
          child: DraggableScrollableSheet(
            initialChildSize: 0.56,
            minChildSize: 0.32,
            maxChildSize: 0.90,
            expand: false,
            builder: (context, scrollCtrl) {
              return Container(
                decoration: const BoxDecoration(
                  color: PasteColors.surface,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                ),
                child: Column(
                  children: [
                    // Drag handle
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 6),
                      child: Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: PasteColors.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    // Header + Page/All toggle
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 12, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _showAllPages
                                  ? '全部批注 (${notes.length + images.length})'
                                  : '第 ${widget.currentPageIndex + 1} 页批注 (${notes.length + images.length})',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: PasteColors.ink,
                              ),
                            ),
                          ),
                          SegmentedButton<bool>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text(
                                  '本页',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text(
                                  '全文',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                            selected: {_showAllPages},
                            onSelectionChanged: (s) =>
                                setState(() => _showAllPages = s.first),
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Quick Action Strip
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () {
                                Navigator.of(context).pop();
                                widget.onAddNote();
                              },
                              icon: const Icon(
                                Icons.edit_note_rounded,
                                size: 18,
                              ),
                              label: const Text('写公式/笔记'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (widget.onCapturePhoto != null) ...[
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onCapturePhoto!();
                                },
                                icon: const Icon(
                                  Icons.camera_alt_outlined,
                                  size: 18,
                                ),
                                label: const Text('拍照贴图'),
                              ),
                            ),
                          ] else
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onAddImage();
                                },
                                icon: const Icon(
                                  Icons.image_outlined,
                                  size: 18,
                                ),
                                label: const Text('插入图片'),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    // Cards List
                    Expanded(
                      child: notes.isEmpty && images.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  _showAllPages
                                      ? '还没有笔记或贴图'
                                      : '第 ${widget.currentPageIndex + 1} 页暂无批注，点击上方按钮可随时添加',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: PasteColors.inkMuted,
                                  ),
                                ),
                              ),
                            )
                          : ListView(
                              controller: scrollCtrl,
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                12,
                                16,
                                20,
                              ),
                              children: [
                                for (final note in notes)
                                  _buildNoteCard(context, note),
                                for (final img in images)
                                  _buildImageCard(context, img),
                              ],
                            ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildNoteCard(BuildContext context, NoteBlockModel note) {
    final renderedImg = widget.vm.displayImageForNote(note.id);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: PasteColors.accentSoft,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'P.${note.anchor.pageIndex + 1} · ${note.format == NoteFormat.typst ? 'Typst' : 'Markdown'}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: PasteColors.accent,
                    ),
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.vm.focusOnNote(note, widget.viewportSize);
                  },
                  icon: const Icon(Icons.my_location_rounded, size: 15),
                  label: const Text('定位', style: TextStyle(fontSize: 12.5)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    if (!widget.vm.layout.displays(note.pageIndex)) {
                      widget.vm.focusOnNote(note, widget.viewportSize);
                    }
                    widget.vm.selectNote(note.id, openEditor: true);
                  },
                  icon: const Icon(Icons.edit_outlined, size: 15),
                  label: const Text('编辑', style: TextStyle(fontSize: 12.5)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (renderedImg != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: RawImage(
                  image: renderedImg,
                  fit: BoxFit.contain,
                  alignment: Alignment.topLeft,
                ),
              )
            else
              Text(
                note.content.trim().isEmpty ? '（空白笔记块）' : note.content,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  color: PasteColors.ink,
                  height: 1.45,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageCard(BuildContext context, ImageBlockModel img) {
    final decoded = widget.vm.decodedImageFor(img);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  'P.${img.pageIndex + 1} · 图片素材',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: PasteColors.inkMuted,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.vm.setFocusMode(false, widget.viewportSize);
                    widget.vm.jumpToPage(img.pageIndex, widget.viewportSize);
                  },
                  child: const Text('在画布查看', style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ),
            if (decoded != null) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: RawImage(image: decoded, fit: BoxFit.contain),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
