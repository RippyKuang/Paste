import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../data/services/translation_service.dart';
import '../../../../domain/models/translation.dart';
import '../../../core/theme.dart';

/// Each completed selection owns its request. Removing a selection, switching
/// modes or collapsing the card cancels the old request.
class TranslationCard extends StatefulWidget {
  const TranslationCard({
    super.key,
    required this.translator,
    required this.text,
    required this.page,
    required this.bounds,
    required this.lastLine,
    required this.actions,
    required this.onCollapse,
  });

  final TranslationService translator;
  final String text;
  final Rect page, bounds, lastLine;
  final Widget actions;
  final VoidCallback onCollapse;

  @override
  State<TranslationCard> createState() => _TranslationCardState();
}

class _TranslationCardState extends State<TranslationCard> {
  static const _purple = Color(0xFF725DAD);
  final _cancel = Completer<void>();
  late final Timer _timer;
  TranslationResult? _result;
  TranslationException? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 120), _load);
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    try {
      final result = await widget.translator.translate(
        widget.text,
        _cancel.future,
      );
      if (mounted) setState(() => _result = result);
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e is TranslationException
              ? e
              : const TranslationException('暂时无法翻译选中文字'),
        );
      }
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _cancel.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: CustomSingleChildLayout(
      delegate: _CardLayout(widget.page, widget.bounds, widget.lastLine),
      child: Material(
        color: PasteColors.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: const Color(0x55201939),
        elevation: 5,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFC9C7D0)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: _CardLayout.width,
                height: 46,
                child: Row(
                  children: [
                    widget.actions,
                    const Spacer(),
                    IconButton(
                      tooltip: '收起翻译',
                      icon: const Icon(
                        Icons.keyboard_arrow_up_rounded,
                        color: _purple,
                        size: 20,
                      ),
                      onPressed: widget.onCollapse,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: PasteColors.border),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: SizedBox(width: double.infinity, child: _body()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _body() {
    if (_error case final error?) {
      return Row(
        children: [
          Expanded(
            child: Text(
              error.message,
              style: const TextStyle(fontSize: 13, color: PasteColors.inkMuted),
            ),
          ),
          if (error.retryable)
            TextButton(
              onPressed: _load,
              style: TextButton.styleFrom(foregroundColor: _purple),
              child: const Text('重试'),
            ),
        ],
      );
    }
    final result = _result;
    if (result == null) {
      return const Row(
        children: [
          SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(color: _purple, strokeWidth: 1.6),
          ),
          SizedBox(width: 10),
          Text(
            '正在翻译…',
            style: TextStyle(fontSize: 13, color: PasteColors.inkMuted),
          ),
        ],
      );
    }
    // Give the selected translation first chance to handle Ctrl/Cmd+C
    // before the surrounding reader copies the PDF selection.
    return DefaultTextEditingShortcuts(
      child: SelectionArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (result.word case final word?) ...[
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: word,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                        color: PasteColors.ink,
                      ),
                    ),
                    if (result.phonetic case final pronunciation?)
                      TextSpan(
                        text: '   [$pronunciation]',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontFamily: 'Noto Sans',
                          fontFamilyFallback: [
                            'Roboto',
                            'DejaVu Sans',
                            'Arial',
                          ],
                          color: PasteColors.inkMuted,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ],
            Text(
              result.text,
              style: const TextStyle(
                fontSize: 14,
                color: PasteColors.ink,
                height: 1.55,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Use the actual card height so a short definition fits close to its word.
/// Long paragraphs scroll inside the larger available gap above or below.
class _CardLayout extends SingleChildLayoutDelegate {
  const _CardLayout(this.page, this.bounds, this.last);
  final Rect page, bounds, last;
  static const width = 298.0;
  static const _gap = 8.0;

  double? _side(Size size) {
    // Leave the neighboring lines available for another drag on wide screens.
    for (final rect in [page, bounds]) {
      final right = size.width - rect.right >= width + 2 * _gap;
      final left = rect.left >= width + 2 * _gap;
      if (left && (!right || bounds.center.dx < rect.center.dx)) {
        return rect.left - width - _gap;
      }
      if (right) return rect.right + _gap;
    }
    return null;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final size = constraints.biggest;
    final side = _side(size) != null;
    final room = side
        ? size.height
        : math.max(bounds.top, size.height - bounds.bottom);
    final maxHeight = math.min(
      math.max(0.0, size.height - 2 * _gap),
      (room - 2 * _gap).clamp(112.0, 268.0),
    );
    return BoxConstraints.tightFor(
      width: math.min(width, math.max(0.0, size.width - 2 * _gap)),
    ).copyWith(maxHeight: maxHeight);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double x, y;
    if (_side(size) case final offset?) {
      x = offset;
      y = bounds.top - 8;
    } else {
      x = last.right - childSize.width * .72;
      final below = size.height - bounds.bottom;
      y = below >= childSize.height + 2 * _gap || below >= bounds.top
          ? bounds.bottom + _gap
          : bounds.top - childSize.height - _gap;
    }
    return Offset(
      x.clamp(_gap, math.max(_gap, size.width - childSize.width - _gap)),
      y.clamp(_gap, math.max(_gap, size.height - childSize.height - _gap)),
    );
  }

  @override
  bool shouldRelayout(_CardLayout oldDelegate) =>
      bounds != oldDelegate.bounds ||
      last != oldDelegate.last ||
      page != oldDelegate.page;
}
