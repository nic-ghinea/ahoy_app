import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/angles.dart';
import '../theme.dart';

/// TARE-mode virtual knob. Drag direction = heading to face, drag distance
/// = throttle. The only indicator drawn is the bot's live heading.
class HeadingKnob extends StatefulWidget {
  const HeadingKnob({
    super.key,
    required this.heading,
    required this.size,
    required this.onChanged,
    required this.onReleased,
    this.emptyLabel = 'NO SENSOR',
    this.color = Palette.tare,
  });

  final ValueListenable<double?> heading;
  final double size;
  final Color color;

  /// [headingDeg] is null while the finger is near the center.
  final void Function(double? headingDeg, double throttle) onChanged;
  final VoidCallback onReleased;

  /// Shown in the middle while there's no heading.
  final String emptyLabel;

  @override
  State<HeadingKnob> createState() => _HeadingKnobState();
}

class _HeadingKnobState extends State<HeadingKnob> {
  int? _pointer;
  Offset? _touch; // relative to center, clamped to the ring

  double get _r => widget.size / 2 - 10;

  void _update(Offset local) {
    final v = local - Offset(widget.size / 2, widget.size / 2);
    final frac = (v.distance / _r).clamp(0.0, 1.0);
    setState(() => _touch = v.distance > _r ? v / v.distance * _r : v);
    if (frac < 0.12) {
      widget.onChanged(null, 0);
      return;
    }
    final deg = wrap360(math.atan2(v.dx, -v.dy) * 180 / math.pi);
    // Inner third rotates in place; beyond that, throttle ramps to full.
    final thr = ((frac - 0.33) / 0.67).clamp(0.0, 1.0);
    widget.onChanged(deg, thr);
  }

  void _release() {
    _pointer = null;
    setState(() => _touch = null);
    widget.onReleased();
  }

  @override
  Widget build(BuildContext context) {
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
      child: ValueListenableBuilder<double?>(
        valueListenable: widget.heading,
        builder: (context, h, _) => SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            painter: _KnobPainter(heading: h, touch: _touch, color: widget.color, r: _r),
            child: h == null
                ? Center(
                    child: Text(widget.emptyLabel, style: kLabel, textAlign: TextAlign.center),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _KnobPainter extends CustomPainter {
  _KnobPainter({required this.heading, required this.touch, required this.color, required this.r});

  final double? heading;
  final Offset? touch;
  final Color color;
  final double r;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);

    // Face
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const RadialGradient(
          colors: [Palette.surfaceHi, Palette.surface],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Palette.line,
    );

    // Bot heading: a single glowing arc on the rim.
    final h = heading;
    if (h != null) {
      const span = 26 * math.pi / 180;
      final start = (h - 90) * math.pi / 180 - span / 2;
      final rect = Rect.fromCircle(center: c, radius: r);
      canvas.drawArc(
        rect,
        start,
        span,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 10
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
      );
      canvas.drawArc(
        rect,
        start,
        span,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..color = color,
      );
    }

    // Finger
    final t = touch;
    if (t != null) {
      final p = c + t;
      canvas.drawCircle(p, 24, Paint()..color = color.withValues(alpha: 0.12));
      canvas.drawCircle(
        p,
        24,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withValues(alpha: 0.6),
      );
    }
  }

  @override
  bool shouldRepaint(_KnobPainter old) =>
      old.heading != heading || old.touch != touch || old.color != color || old.r != r;
}
