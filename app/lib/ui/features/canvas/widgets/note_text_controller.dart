import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../../domain/models/canvas_models.dart';
import '../view_models/canvas_view_model.dart';

/// The editing value always contains the original Markdown/Typst source. Only
/// the displayed runs change, including when the caret enters an expression.
class NoteTextController extends TextEditingController {
  NoteTextController(this.vm, NoteBlockModel note)
    : super.fromValue(
        TextEditingValue(
          text: note.content,
          selection: TextSelection.collapsed(
            offset: note.content.endsWith(r'$  $')
                ? note.content.length - 2
                : note.content.length,
          ),
        ),
      ) {
    update(note);
  }

  final CanvasViewModel vm;
  NoteFormat? _format;
  String? _preamble;
  String? _source;
  double? _width;
  final _images = <(String, double?), ui.Image>{};
  Timer? _debounce;
  int _generation = 0;

  static final _leadingIndent = RegExp(r'\t| {1,4}');

  TextEditingValue indented({required bool outdent}) {
    const indent = '    ';
    final range = selection;
    if (!range.isValid) return value;
    if (range.isCollapsed && !outdent) return value.replaced(range, indent);

    int lineStart(int offset) =>
        offset == 0 ? 0 : text.lastIndexOf('\n', offset - 1) + 1;
    final first = lineStart(range.start);
    // A selection ending at the start of a line excludes that line.
    var line = lineStart(range.isCollapsed ? range.end : range.end - 1);
    var result = value;
    // Work backwards to keep earlier offsets valid. replaced() moves both
    // ends of the selection, including when the user selected backwards.
    while (true) {
      if (outdent) {
        final prefix = _leadingIndent.matchAsPrefix(text, line);
        if (prefix != null) {
          result = result.replaced(TextRange(start: line, end: prefix.end), '');
        }
      } else {
        result = result.replaced(TextRange.collapsed(line), indent);
      }
      if (line == first) return result;
      line = lineStart(line - 1);
    }
  }

  // Fences, code spans and escaped dollars take precedence over math.
  static final _runs = RegExp(
    r'\n|^([ \t]*)(#{1,4}|={1,6}|>|[-*]) |'
    r'\x60{3}[\s\S]*?\x60{3}|\x60[^\x60\n]+\x60|\\\$|'
    r'\$\$[\s\S]+?\$\$|\$\s[^$]*?\s\$|\$(?:\\\$|[^$\n])+\$|'
    r'#[\w-]+(?:\((?:[^()]|\([^()]*\))*\))?(?:\[(?:[^\[\]]|\[[^\[\]]*\])*\])?|'
    r'\*\*[^*\n]+\*\*|\*[^*\n]+\*|_[^_\n]+_',
    multiLine: true,
  );
  static final _display = RegExp(r'^\$\s[\s\S]*\s\$$');

  // Standalone Typst blocks such as #text(...) should wrap to the note
  // width. Inline equations instead take only their natural width.
  (String, double?) _fragment(RegExpMatch m) {
    final run = m[0]!;
    final block =
        run.startsWith('#') &&
        (m.start == 0 || text[m.start - 1] == '\n') &&
        (m.end == text.length || text[m.end] == '\n');
    return (run, block ? _width : null);
  }

  bool _native(String run) =>
      (run.startsWith(r'$') &&
          run.substring(1, run.length - 1).trim().isNotEmpty) ||
      (_format == NoteFormat.typst &&
          run.startsWith('#') &&
          (run.endsWith(')') || run.endsWith(']')));

  void update(NoteBlockModel note) {
    final reset = _format != note.format || _preamble != vm.canvas.preamble;
    if (reset) {
      _format = note.format;
      _preamble = vm.canvas.preamble;
      _releaseImages();
    }
    if (text != note.content) {
      value = TextEditingValue(
        text: note.content,
        selection: TextSelection.collapsed(
          offset: selection.extentOffset.clamp(0, note.content.length),
        ),
      );
    }
    if (!reset && _source == text && _width == note.anchor.widthPt) return;
    _width = note.anchor.widthPt;
    _source = text;
    _debounce?.cancel();
    final generation = ++_generation;
    final wanted = _runs
        .allMatches(text)
        .where((m) => _native(m[0]!))
        .map(_fragment)
        .toSet();
    _images.removeWhere((source, img) {
      if (wanted.contains(source)) return false;
      img.dispose();
      return true;
    });
    wanted.removeAll(_images.keys);
    if (wanted.isEmpty) return;
    _debounce = Timer(const Duration(milliseconds: 90), () async {
      for (final fragment in wanted) {
        if (_generation != generation) return;
        // A transient or incomplete expression remains editable as source.
        try {
          final result = await vm.renderNoteFragment(
            note.format,
            fragment.$1,
            widthPt: fragment.$2,
          );
          final image = result.image;
          if (image == null) continue;
          if (_generation != generation) {
            image.dispose();
            return;
          }
          _images[fragment] = image;
          notifyListeners();
        } catch (_) {
          // The full document supplies diagnostics, including preamble errors.
        }
      }
    });
  }

  void _releaseImages() {
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
  }

  @override
  void dispose() {
    _generation++;
    _debounce?.cancel();
    _releaseImages();
    super.dispose();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final source = text;
    final size = style?.fontSize ?? 14;
    final markdown = _format == NoteFormat.markdown;
    final parts = <InlineSpan>[];
    final composing = value.composing;
    final hasIME =
        withComposing && value.isComposingRangeValid && !composing.isCollapsed;
    bool active(int a, int b) =>
        (selection.start < b && selection.end > a) ||
        (hasIME && composing.start < b && composing.end > a);

    void add(int a, int b, [TextStyle? format]) {
      if (a >= b) return;
      if (hasIME && a < composing.end && b > composing.start) {
        final from = math.max(a, composing.start);
        final to = math.min(b, composing.end);
        if (from > a) {
          parts.add(TextSpan(text: source.substring(a, from), style: format));
        }
        parts.add(
          TextSpan(
            text: source.substring(from, to),
            style: (format ?? const TextStyle()).copyWith(
              decoration: TextDecoration.underline,
            ),
          ),
        );
        if (b > to) {
          parts.add(TextSpan(text: source.substring(to, b), style: format));
        }
      } else {
        parts.add(TextSpan(text: source.substring(a, b), style: format));
      }
    }

    // RenderEditable, undo, selection, copying and platform IMEs all use UTF-16
    // offsets. Each widget occupies one code unit, the rest must stay addressable.
    void hide(int count) {
      if (count > 0) {
        parts.add(TextSpan(text: '\u2060' * count, semanticsLabel: ''));
      }
    }

    const marker = TextStyle(color: Color(0xff887da1));
    var pos = 0;
    TextStyle? base;
    for (final m in _runs.allMatches(source)) {
      final a = m.start, b = m.end;
      add(pos, a, base);
      pos = b;
      final run = m[0]!;
      if (run == '\n') {
        add(a, b);
        base = null;
        continue;
      }
      if (m[2] case final token?) {
        final start = a + m[1]!.length;
        add(a, start);
        final heading = token.startsWith(markdown ? '#' : '=');
        final quote = markdown && token == '>';
        final bullet = token == '-' || (markdown && token == '*');
        if (active(start - 1, b)) {
          add(start, b, marker);
        } else if (bullet || quote) {
          parts.add(TextSpan(text: quote ? '│ ' : '• ', style: marker));
        } else if (heading) {
          hide(b - start);
        } else {
          add(start, b);
        }
        if (heading) {
          final scale = switch (token.length) {
            1 => 1.4,
            2 => 1.2,
            _ => 1.15,
          };
          base = TextStyle(fontSize: size * scale, fontWeight: FontWeight.bold);
        } else if (quote) {
          base = const TextStyle(
            color: Color(0xff636075),
            fontStyle: FontStyle.italic,
          );
        }
        continue;
      }
      final image = _images[_fragment(m)];
      final editing = active(a, b);
      if (image != null && (!editing || selection.isCollapsed && !hasIME)) {
        final display =
            run.startsWith(r'$$') || !markdown && _display.hasMatch(run);
        Widget formula = Padding(
          padding: EdgeInsets.symmetric(vertical: display ? 4 : 0),
          child: RawImage(
            image: image,
            width: image.width / 3 * size / 11.5,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        );
        if (editing) {
          // Leave the expression under the caret editable. Its final
          // delimiter and the live result share one inline placeholder.
          add(a, b - 1, marker);
          formula = Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              Text(run[run.length - 1], style: style?.merge(marker)),
              formula,
            ],
          );
        } else {
          if (display) formula = Center(heightFactor: 1, child: formula);
          formula = Listener(
            onPointerUp: (_) {
              // Run after the field's tap recognizer has placed the caret.
              scheduleMicrotask(() {
                if (hasListeners && text == source && selection.isCollapsed) {
                  selection = TextSelection.collapsed(
                    offset: b - (display ? 2 : 1),
                  );
                }
              });
            },
            child: formula,
          );
        }
        parts.add(
          WidgetSpan(alignment: PlaceholderAlignment.middle, child: formula),
        );
        if (!editing) hide(b - a - 1);
        continue;
      }
      final code = run.startsWith('\x60');
      final bold = run.startsWith(markdown ? '**' : '*');
      final italic =
          run.startsWith('_') || (markdown && run.startsWith('*') && !bold);
      if (!code && !bold && !italic) {
        add(a, b, _native(run) ? marker : base);
        continue;
      }
      final delim = run.startsWith('**')
          ? 2
          : code && run.startsWith('\x60\x60\x60')
          ? 3
          : 1;
      if (editing) {
        add(a, a + delim, marker);
      } else {
        hide(delim);
      }
      add(
        a + delim,
        b - delim,
        (base ?? const TextStyle()).copyWith(
          fontWeight: bold ? FontWeight.bold : null,
          fontStyle: italic ? FontStyle.italic : null,
          fontFamily: code ? 'monospace' : null,
          color: code ? const Color(0xff725dad) : null,
        ),
      );
      if (editing) {
        add(b - delim, b, marker);
      } else {
        hide(delim);
      }
    }
    add(pos, source.length, base);
    return TextSpan(style: style, children: parts);
  }
}
