import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../control/assist_core.dart';
import '../theme.dart';

/// Three-way segmented switch: DISARMED / STABILITY / TARE.
class ModeSwitch extends StatelessWidget {
  const ModeSwitch({super.key, required this.mode, required this.onChanged});

  final AssistMode mode;
  final ValueChanged<AssistMode> onChanged;

  static const double _segW = 112, _h = 40;

  @override
  Widget build(BuildContext context) {
    final modes = AssistMode.values;
    final i = modes.indexOf(mode);
    return Container(
      // + padding (4×2) + border (1×2)
      width: _segW * modes.length + 10,
      height: _h + 10,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(_h),
        border: Border.all(color: Palette.line),
      ),
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            left: _segW * i,
            top: 0,
            width: _segW,
            height: _h,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              decoration: BoxDecoration(
                color: mode.color.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(_h),
                border: Border.all(color: mode.color.withValues(alpha: 0.55)),
              ),
            ),
          ),
          Row(
            children: [
              for (final m in modes)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (m == mode) return;
                    HapticFeedback.selectionClick();
                    onChanged(m);
                  },
                  child: SizedBox(
                    width: _segW,
                    height: _h,
                    child: Center(
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 180),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                          color: m == mode ? m.color : Palette.muted,
                        ),
                        child: Text(m.label),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
