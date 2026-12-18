import '../../../../domain/models/canvas_models.dart';

/// Only the objects changed by one gesture or command. An object on both
/// sides is updated in place, preserving its identity in the CRDT.
class CanvasEdit {
  const CanvasEdit({this.before = const [], this.after = const []});

  final List<CanvasElement> before;
  final List<CanvasElement> after;

  Iterable<CanvasElement> get deleted {
    final retained = {for (final e in after) (e.runtimeType, e.id)};
    return before.where((e) => !retained.contains((e.runtimeType, e.id)));
  }

  CanvasStateModel applyTo(CanvasStateModel canvas) => canvas.copyWith(
    strokes: _apply(canvas.strokes),
    highlights: _apply(canvas.highlights),
    notes: _apply(canvas.notes),
    images: _apply(canvas.images),
  );

  List<T> _apply<T extends CanvasElement>(List<T> current) {
    final ids = before.whereType<T>().map((e) => e.id).toSet();
    final values = {for (final value in after.whereType<T>()) value.id: value};
    if (ids.isEmpty && values.isEmpty) return current;
    final next = <T>[];
    for (final old in current) {
      final replacement = values.remove(old.id);
      if (replacement != null) {
        next.add(replacement);
      } else if (!ids.contains(old.id)) {
        next.add(old);
      }
    }
    // Restore the original stacking order after undoing a deletion.
    if (values.isNotEmpty) {
      next.addAll(values.values);
      next.sort((a, b) {
        final layer = a.zIndex.compareTo(b.zIndex);
        return layer != 0 ? layer : a.createdAt.compareTo(b.createdAt);
      });
    }
    return next;
  }
}

class CanvasHistory {
  final _undo = <CanvasEdit>[];
  final _redo = <CanvasEdit>[];
  String? _typingNoteId;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void record(CanvasEdit edit, {String? typingNoteId}) {
    if (edit.before.isEmpty && edit.after.isEmpty) return;
    _typingNoteId = typingNoteId;
    _undo.add(edit);
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  // TextField handles keystrokes. At canvas level, typing in one session
  // belongs to one edit (or to the insertion that opened the editor).
  void recordTyping(NoteBlockModel old, NoteBlockModel note) {
    if (_typingNoteId != note.id) {
      record(
        CanvasEdit(before: [old], after: [note]),
        typingNoteId: note.id,
      );
      return;
    }
    final edit = _undo.removeLast();
    if (edit.before.whereType<NoteBlockModel>().any(
      (n) => n.id == note.id && n.content == note.content,
    )) {
      endTyping();
      return;
    }
    _undo.add(
      CanvasEdit(
        before: edit.before,
        after: [
          for (final e in edit.after)
            if (e is NoteBlockModel && e.id == note.id) note else e,
        ],
      ),
    );
  }

  void endTyping() => _typingNoteId = null;

  CanvasEdit? undo() {
    if (!canUndo) return null;
    endTyping();
    final edit = _undo.removeLast();
    _redo.add(edit);
    return CanvasEdit(before: edit.after, after: edit.before);
  }

  CanvasEdit? redo() {
    if (!canRedo) return null;
    endTyping();
    final edit = _redo.removeLast();
    _undo.add(edit);
    return edit;
  }

  // Page edits and sync can change every index. Follow the stable sheet ids
  // and drop changes that could resurrect annotations on a deleted sheet.
  void remapPages(List<PageLayout> oldPages, Map<String, int> positions) {
    endTyping();
    int? destination(CanvasElement e) =>
        positions[oldPages.elementAtOrNull(e.pageIndex)?.id];

    List<CanvasElement> remap(List<CanvasElement> objects) => [
      for (final e in objects) e.copyWith(pageIndex: destination(e)!),
    ];
    for (final stack in [_undo, _redo]) {
      stack.removeWhere(
        (edit) => edit.before
            .followedBy(edit.after)
            .any((e) => destination(e) == null),
      );
      for (var i = 0; i < stack.length; i++) {
        final edit = stack[i];
        stack[i] = CanvasEdit(
          before: remap(edit.before),
          after: remap(edit.after),
        );
      }
    }
  }
}
