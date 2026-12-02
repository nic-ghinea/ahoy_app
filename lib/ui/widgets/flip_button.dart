import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Momentary flipper button (fires while held).
class FlipButton extends StatefulWidget {
  const FlipButton({super.key, required this.onChanged, this.size = 128});

  final ValueChanged<bool> onChanged;
  final double size;

  @override
  State<FlipButton> createState() => _FlipButtonState();
}

class _FlipButtonState extends State<FlipButton> {
  bool _down = false;

  void _set(bool v) {
    if (v == _down) return;
    if (v) HapticFeedback.heavyImpact();
    setState(() => _down = v);
    widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: _down ? Palette.danger.withValues(alpha: 0.9) : Palette.surface,
          border: Border.all(
            color: _down ? Palette.danger : Palette.danger.withValues(alpha: 0.45),
            width: 2,
          ),
          boxShadow: _down
              ? [BoxShadow(color: Palette.danger.withValues(alpha: 0.45), blurRadius: 28)]
              : const [],
        ),
        child: Center(
          child: Text(
            'FLIP',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
              color: _down ? Colors.white : Palette.danger,
            ),
          ),
        ),
      ),
    );
  }
}
