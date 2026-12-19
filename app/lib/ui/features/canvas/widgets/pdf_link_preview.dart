import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme.dart';

/// Keep the pointer on the citation when the popup hits a viewport edge.
class PdfLinkPreview extends StatelessWidget {
  const PdfLinkPreview({
    super.key,
    required this.bounds,
    required this.viewport,
    required this.text,
    this.image,
    required this.external,
    required this.onTap,
    required this.onEnter,
    required this.onExit,
  });

  final Rect bounds;
  final Size viewport;
  final String text;
  final ui.Image? image;
  final bool external;
  final VoidCallback onTap;
  final VoidCallback onEnter;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.copyWith(
      fontSize: external ? 13 : 14,
      letterSpacing: 0,
      height: 1.42,
      color: external ? Colors.white : PasteColors.ink,
    );
    final measure = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = math.min(
      image == null
          ? math.min(measure.width.ceilToDouble() + 36, 490.0)
          : (image!.width * .65 + 26).clamp(250.0, 540.0),
      viewport.width - 20,
    );
    measure.dispose();
    final below = viewport.height - bounds.bottom >= bounds.top;
    final room = below ? viewport.height - bounds.bottom : bounds.top;
    if (width < 60 || room < 58) return const SizedBox.shrink();
    final left = (bounds.center.dx - width / 2).clamp(
      10.0,
      viewport.width - width - 10,
    );
    return Positioned(
      left: left,
      width: width,
      top: below ? bounds.bottom : null,
      bottom: below ? null : viewport.height - bounds.top,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onEnter(),
        onExit: (_) => onExit(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Stack(
            children: [
              Container(
                width: width,
                constraints: BoxConstraints(maxHeight: room - 18),
                margin: EdgeInsets.only(
                  top: below ? 9 : 0,
                  bottom: below ? 0 : 9,
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: external ? 6 : 10,
                ),
                decoration: BoxDecoration(
                  color: external
                      ? const Color(0xFF303033)
                      : PasteColors.toolbarBg,
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x36000000),
                      blurRadius: 10,
                      offset: Offset(0, 2),
                    ),
                    BoxShadow(color: Color(0x30000000), blurRadius: 2),
                  ],
                ),
                child: image != null && room > 110
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: style.copyWith(
                              fontSize: 12,
                              color: PasteColors.inkMuted,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Flexible(
                            child: Center(
                              heightFactor: 1,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 340,
                                ),
                                child: RawImage(
                                  image: image,
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ),
                        ],
                      )
                    : Text(
                        text,
                        maxLines: 8,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
              ),
              if (!external)
                Positioned(
                  left: (bounds.center.dx - left - 6).clamp(10.0, width - 22),
                  top: below ? 3 : null,
                  bottom: below ? null : 3,
                  child: Transform.rotate(
                    angle: math.pi / 4,
                    child: Container(
                      width: 12,
                      height: 12,
                      color: PasteColors.toolbarBg,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
