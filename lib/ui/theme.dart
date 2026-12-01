import 'package:material_ui/material_ui.dart';

import '../control/assist_core.dart';

abstract final class Palette {
  static const bg = Color(0xFF0B0D10);
  static const surface = Color(0xFF14171C);
  static const surfaceHi = Color(0xFF1C2027);
  static const line = Color(0x1AFFFFFF);
  static const lineHi = Color(0x33FFFFFF);
  static const text = Color(0xFFE9EBEE);
  static const muted = Color(0xFF8B929D);
  static const faint = Color(0xFF555C66);

  static const disarmed = Color(0xFFB4BCC8);
  static const stability = Color(0xFF3DDBB8);
  static const tare = Color(0xFFF4B740);
  static const danger = Color(0xFFFF5D62);
  static const ok = Color(0xFF52E08A);
}

extension AssistModeUi on AssistMode {
  String get label => switch (this) {
        AssistMode.disarmed => 'DISARMED',
        AssistMode.stability => 'STABILITY',
        AssistMode.tare => 'TARE',
      };

  Color get color => switch (this) {
        AssistMode.disarmed => Palette.disarmed,
        AssistMode.stability => Palette.stability,
        AssistMode.tare => Palette.tare,
      };
}

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme.dark(
      primary: Palette.stability,
      surface: Palette.surface,
      onSurface: Palette.text,
    ),
    scaffoldBackgroundColor: Palette.bg,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: Palette.text, displayColor: Palette.text),
    sliderTheme: const SliderThemeData(
      trackHeight: 3,
      inactiveTrackColor: Palette.line,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 8),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 16),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Palette.surfaceHi,
      contentTextStyle: TextStyle(color: Palette.text),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

const kLabel = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w700,
  letterSpacing: 1.6,
  color: Palette.muted,
);
