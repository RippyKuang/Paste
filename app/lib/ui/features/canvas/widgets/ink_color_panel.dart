import 'package:material_ui/material_ui.dart';

import '../../../core/theme.dart';
import '../view_models/canvas_view_model.dart';
import 'ink_tool_panel.dart';

class InkColorPanel extends StatefulWidget {
  const InkColorPanel({super.key, required this.vm});
  final CanvasViewModel vm;

  @override
  State<InkColorPanel> createState() => _InkColorPanelState();
}

class _InkColorPanelState extends State<InkColorPanel> {
  static const _hues = [
    0xFFEA580C,
    0xFFDC2626,
    0xFFDB2777,
    0xFFA328AA,
    0xFF7C3AED,
    0xFF464DB7,
    0xFFB5CF39,
    0xFF6CB640,
    0xFF047857,
    0xFF0D9488,
    0xFF17A8CC,
    0xFF2563EB,
    0xFFFFDA35,
    0xFFF6B32E,
    0xFFEF8B29,
    0xFFC68860,
    0xFF815546,
    0xFF738390,
  ];
  static const _basics = [
    0xFFFFFFFF,
    0xFFF43F5E,
    0xFFFFF64D,
    0xFF32AE54,
    0xFF3183F4,
    0xFF18181B,
  ];
  late HSVColor _hsv = HSVColor.fromColor(Color(widget.vm.penColorArgb));
  late final _recent = widget.vm.recentInkColors;
  bool _custom = false;
  double _tone = 0;

  void _select(HSVColor color) {
    setState(() => _hsv = color);
    widget.vm.setPenColor(color.toColor().toARGB32());
  }

  int _tinted(int value) {
    if (_tone == 0) return value;
    return Color.lerp(
      Color(value),
      _tone < 0 ? Colors.white : Colors.black,
      _tone.abs() * 0.22,
    )!.toARGB32();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          InkTab(
            tooltip: '预设色板',
            selected: !_custom,
            icon: const Icon(Icons.palette_outlined),
            onTap: () => setState(() => _custom = false),
          ),
          InkTab(
            tooltip: '自定义颜色',
            selected: _custom,
            icon: const Icon(Icons.tune_rounded),
            onTap: () => setState(() => _custom = true),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: _custom ? _picker() : _palette(),
      ),
    ],
  );

  Widget _palette() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (int row = 0; row < 3; row++)
        _swatches(_hues.skip(6 * row).take(6).map(_tinted)),
      Row(
        children: [
          const Icon(
            Icons.light_mode_outlined,
            size: 19,
            color: PasteColors.inkMuted,
          ),
          Expanded(
            child: Slider(
              value: _tone,
              min: -2,
              max: 2,
              divisions: 4,
              activeColor: PasteColors.ink,
              inactiveColor: PasteColors.border,
              onChanged: (v) => setState(() => _tone = v),
              semanticFormatterCallback: (v) => '色板深浅 ${v.round() + 3}',
            ),
          ),
          const Icon(
            Icons.dark_mode_outlined,
            size: 19,
            color: PasteColors.inkMuted,
          ),
        ],
      ),
      _swatches(_basics),
      if (_recent.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(6, 10, 0, 4),
          child: Text(
            '最近使用',
            style: TextStyle(color: PasteColors.inkMuted, fontSize: 12),
          ),
        ),
        _swatches(_recent),
      ],
    ],
  );

  Widget _swatches(Iterable<int> values) => Row(
    children: [
      for (final value in values)
        Expanded(
          child: Tooltip(
            message: _hex(value),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => _select(HSVColor.fromColor(Color(value))),
              child: SizedBox(
                height: 44,
                child: Center(
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: Color(value),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0x16142134)),
                    ),
                    child: value == widget.vm.penColorArgb
                        ? Icon(
                            Icons.check_rounded,
                            size: 22,
                            color: Color(value).computeLuminance() > 0.42
                                ? Colors.black
                                : Colors.white,
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      if (values.length < 6) Spacer(flex: 6 - values.length),
    ],
  );

  String _hex(int argb) =>
      '#${argb.toRadixString(16).substring(2).toUpperCase()}';

  Widget _picker() {
    final argb = _hsv.toColor().toARGB32();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: _ColorField(
                label: '饱和度和明度',
                cursor: Offset(_hsv.saturation, 1 - _hsv.value),
                onChanged: (p) =>
                    _select(_hsv.withSaturation(p.dx).withValue(1 - p.dy)),
                surface: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        Colors.white,
                        HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor(),
                      ],
                    ),
                  ),
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 34,
              child: _ColorField(
                label: '色相',
                cursor: Offset(0.5, _hsv.hue / 360),
                onChanged: (p) => _select(_hsv.withHue(360 * p.dy)),
                surface: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFFFF0000),
                        Color(0xFFFFFF00),
                        Color(0xFF00FF00),
                        Color(0xFF00FFFF),
                        Color(0xFF0000FF),
                        Color(0xFFFF00FF),
                        Color(0xFFFF0000),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Color(argb),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: Colors.black12),
          ),
          child: Text(
            _hex(argb),
            style: TextStyle(
              fontWeight: FontWeight.w600,
              letterSpacing: 1,
              color: Color(argb).computeLuminance() > 0.42
                  ? Colors.black
                  : Colors.white,
            ),
          ),
        ),
        for (final (channel, shift, tint) in const [
          ('R', 16, Color(0xFFD34845)),
          ('G', 8, Color(0xFF258452)),
          ('B', 0, Color(0xFF377BD0)),
        ])
          Row(
            children: [
              Text(
                channel,
                style: TextStyle(color: tint, fontWeight: FontWeight.w600),
              ),
              Expanded(
                child: Slider(
                  activeColor: tint,
                  value: ((argb >> shift) & 255).toDouble(),
                  max: 255,
                  onChanged: (v) {
                    final next =
                        (argb & ~(255 << shift)) | (v.round() << shift);
                    _select(HSVColor.fromColor(Color(next)));
                  },
                ),
              ),
              SizedBox(
                width: 30,
                child: Text(
                  '${(argb >> shift) & 255}',
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 13,
                    color: PasteColors.inkMuted,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _ColorField extends StatelessWidget {
  const _ColorField({
    required this.label,
    required this.surface,
    required this.cursor,
    required this.onChanged,
  });
  final String label;
  final Widget surface;
  final Offset cursor;
  final ValueChanged<Offset> onChanged;

  @override
  Widget build(BuildContext context) {
    void pick(Offset position) {
      final size = context.size!;
      onChanged(
        Offset(
          (position.dx / size.width).clamp(0, 1),
          (position.dy / size.height).clamp(0, 1),
        ),
      );
    }

    return Semantics(
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => pick(details.localPosition),
        onPanUpdate: (details) => pick(details.localPosition),
        child: SizedBox(
          height: 166,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: surface,
                ),
              ),
              Align(
                alignment: Alignment(cursor.dx * 2 - 1, cursor.dy * 2 - 1),
                child: FractionalTranslation(
                  translation: cursor - const Offset(0.5, 0.5),
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                      boxShadow: const [
                        BoxShadow(
                          blurRadius: 3,
                          color: Colors.black45,
                          blurStyle: BlurStyle.outer,
                        ),
                      ],
                    ),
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
