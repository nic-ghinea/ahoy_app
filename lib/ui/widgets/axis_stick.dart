import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Single-axis spring-return stick. Uses raw pointer events (no touch slop)
/// so it responds instantly and works alongside other controls.
class AxisStick extends StatefulWidget {
  const AxisStick({
    super.key,
    required this.vertical,
    required this.length,
    required this.onChanged,
    this.color = Palette.text,
    this.thickness = 84,
  });

  final bool vertical;
  final double length;
  final double thickness;
  final Color color;

  /// -1..1; up / right positive.
  final ValueChanged<double> onChanged;

  @override
  State<AxisStick> createState() => _AxisStickState();
}

class _AxisStickState extends State<AxisStick> {
  double _v = 0;
  int? _pointer;

  double get _travel => (widget.length - widget.thickness) / 2;

  void _update(Offset local) {
    final c = widget.length / 2;
    final raw = widget.vertical ? (c - local.dy) : (local.dx - c);
    final v = (raw / _travel).clamp(-1.0, 1.0);
    setState(() => _v = v);
    widget.onChanged(v);
  }

  void _release() {
    _pointer = null;
    setState(() => _v = 0);
    widget.onChanged(0);
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.vertical ? widget.thickness : widget.length;
    final h = widget.vertical ? widget.length : widget.thickness;
    final active = _pointer != null;
    final thumb = widget.thickness - 16;
    final off = _v * _travel;

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (_pointer != null) return;
        _pointer = e.pointer;
        _update(e.localPosition);
      },
      onPointerMove: (e) {
        if (e.pointer == _pointer) _update(e.localPosition);
      },
      onPointerUp: (e) {
        if (e.pointer == _pointer) _release();
      },
      onPointerCancel: (e) {
        if (e.pointer == _pointer) _release();
      },
      child: SizedBox(
        width: w,
        height: h,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Track
            Container(
              decoration: BoxDecoration(
                color: Palette.surface,
                borderRadius: BorderRadius.circular(widget.thickness / 2),
                border: Border.all(color: Palette.line),
              ),
            ),
            // Center notch
            Container(
              width: widget.vertical ? 18 : 2,
              height: widget.vertical ? 2 : 18,
              color: Palette.lineHi,
            ),
            // Thumb
            Transform.translate(
              offset: widget.vertical ? Offset(0, -off) : Offset(off, 0),
              child: AnimatedContainer(
                duration: Duration(milliseconds: active ? 0 : 160),
                width: thumb,
                height: thumb,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? widget.color.withValues(alpha: 0.22) : Palette.surfaceHi,
                  border: Border.all(
                    color: active ? widget.color : Palette.lineHi,
                    width: active ? 2 : 1,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
