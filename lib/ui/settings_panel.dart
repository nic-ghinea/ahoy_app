import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../control/bot_config.dart';
import '../control/drive_engine.dart';
import '../core/settings.dart';
import 'calibration_dialog.dart';
import 'pid_learning_dialog.dart';
import 'theme.dart';

/// Right-hand slide-in settings panel.
Future<void> showSettingsPanel(BuildContext context, DriveEngine engine) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close settings',
    barrierColor: Colors.black.withValues(alpha: 0.5),
    transitionDuration: const Duration(milliseconds: 240),
    pageBuilder: (context, _, _) => Align(
      alignment: Alignment.centerRight,
      child: _SettingsPanel(engine: engine, host: context),
    ),
    transitionBuilder: (context, a, _, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero)
          .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

class _SettingsPanel extends StatelessWidget {
  const _SettingsPanel({required this.engine, required this.host});
  final DriveEngine engine;
  final BuildContext host; // outlives this panel

  DriveSettings get s => engine.settings;

  @override
  Widget build(BuildContext context) {
    final w = math.min(440.0, MediaQuery.sizeOf(context).width * 0.6);
    return Material(
      color: Palette.bg,
      child: SizedBox(
        width: w,
        height: double.infinity,
        child: SafeArea(
          left: false,
          child: ListenableBuilder(
            listenable: Listenable.merge([engine, s]),
            builder: (context, _) {
              final cfg = engine.botConfig;
              final connected = engine.link.connected && cfg != null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                children: [
                  Row(
                    children: [
                      const Text('Settings', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, color: Palette.muted),
                      ),
                    ],
                  ),
                  _section('CALIBRATION · IN BOT FLASH'),
                  _actionRow(
                    title: 'Heading calibration',
                    subtitle: !connected
                        ? 'Connect a bot to read from flash'
                        : 'Offset ${engine.headingOffset.round() > 0 ? '+' : ''}${engine.headingOffset.round()}° — align nose with dial',
                    buttonLabel: 'Align',
                    onTap: connected
                        ? () async {
                            Navigator.of(context).pop();
                            if (host.mounted) await showHeadingCalibration(host, engine);
                          }
                        : null,
                  ),
                  const SizedBox(height: 10),
                  _actionRow(
                    title: 'PIDS learning',
                    subtitle: !connected
                        ? 'Connect a bot to read from flash'
                        : (engine.pidLearned
                            ? 'Learned · trim L ${_pct(cfg[BotConfig.trimL])} R ${_pct(cfg[BotConfig.trimR])}'
                            : 'Not learned — 1 forward + sharp turns until oscillation'),
                    buttonLabel: engine.pidLearned ? 'Re-learn' : 'Learn',
                    onTap: connected && engine.headingCalibrated
                        ? () async {
                            Navigator.of(context).pop();
                            if (host.mounted) await showPidLearning(host, engine);
                          }
                        : null,
                  ),
                  const SizedBox(height: 10),
                  _actionRow(
                    title: 'Motor & IMU installation',
                    subtitle: !connected
                        ? 'Connect a bot to read from flash'
                        : (engine.headingCalibrated
                            ? 'Axis ${cfg.imuAxisLabel} · ${cfg.flag(BotConfig.flagYawNeg) ? 'inverted' : 'upright'}'
                            : 'Not configured — run once to detect IMU axis & direction'),
                    buttonLabel: engine.headingCalibrated ? 'Re-run' : 'Setup',
                    onTap: connected
                        ? () async {
                            Navigator.of(context).pop();
                            if (host.mounted) await showInstallationCalibration(host, engine);
                          }
                        : null,
                  ),
                  const SizedBox(height: 12),
                  _toggle('Follow phone compass', s.useCompass, (v) => s.update((s) => s.useCompass = v),
                      hint: _compassHint(engine.compassState)),
                  if (cfg != null) ...[
                    _sliderRow(
                      'Heading offset',
                      engine.headingOffset,
                      -180,
                      180,
                      '${engine.headingOffset.round() > 0 ? '+' : ''}${engine.headingOffset.round()}°',
                      (v) => engine.headingOffset = v.roundToDouble(),
                      onEnd: (_) => engine.commitHeadingOffset(),
                      hint: 'Stored in bot flash; also turnable in Heading calibration',
                    ),
                    _toggle('Reverse drive direction', engine.reverseDrive, (v) => engine.reverseDrive = v,
                        hint: 'Flip if forward drives backward'),
                    _toggle('Pivot turns', cfg.flag(BotConfig.flagPivot),
                        (v) => engine.editConfig(cfg.withFlag(BotConfig.flagPivot, v)),
                        hint: 'Normal turns pivot on one wheel. Sharp turns always spin on both.'),
                  ],
                  _section('STABILITY · ON THE BOT'),
                  if (cfg == null)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text('Connect a bot to edit — these live in its flash.',
                          style: TextStyle(color: Palette.muted)),
                    )
                  else ...[
                    _cfg(cfg, 'Max turn rate', BotConfig.maxRate, 60, 1200, (v) => '${v.round()}°/s'),
                    _cfg(cfg, 'Turn slope', BotConfig.rateAccel, 300, 20000, (v) => '${(v / 1000).toStringAsFixed(1)}k°/s²'),
                    _cfg(cfg, 'Acceleration ramp', BotConfig.accelTime, 0, 1,
                        (v) => v < 0.02 ? 'Off' : '${(v * 1000).round()} ms'),
                    _cfg(cfg, 'Braking', BotConfig.brakeDecel, 300, 20000, (v) => '${(v / 1000).toStringAsFixed(1)}k°/s²'),
                    _cfg(cfg, 'Sharp turn beyond', BotConfig.sharpAngle, 45, 170, (v) => '${v.round()}°'),
                    _cfg(cfg, 'Turn deadzone', BotConfig.deadband, 0, 15, (v) => '±${v.toStringAsFixed(1)}°',
                        hint: 'Heading drift ignored once on target (manual, not auto-learned)'),
                    _cfg(cfg, 'Rate P', BotConfig.rateKp, 0, 0.02, (v) => v.toStringAsFixed(4)),
                    _cfg(cfg, 'Rate I', BotConfig.rateKi, 0, 0.15, (v) => v.toStringAsFixed(3)),
                    _cfg(cfg, 'Heading P', BotConfig.headKp, 0, 20, (v) => v.toStringAsFixed(1)),
                    _cfg(cfg, 'Left trim', BotConfig.trimL, 0.5, 1, _pct),
                    _cfg(cfg, 'Right trim', BotConfig.trimR, 0.5, 1, _pct),
                    _cfg(cfg, 'Minimum power', BotConfig.minPower, 0, 0.4, _pct),
                  ],
                  _section('DRIVE'),
                  _slider('Max speed', s.maxSpeed, 0.2, 1, _pct(s.maxSpeed), (v) => s.update((s) => s.maxSpeed = v)),
                  _slider('Turn speed (manual)', s.turnSpeed, 0.2, 1, _pct(s.turnSpeed),
                      (v) => s.update((s) => s.turnSpeed = v)),
                  _slider('Expo', s.expo, 0, 0.8, _pct(s.expo), (v) => s.update((s) => s.expo = v)),
                  _section('FLIPPER'),
                  _slider('Rest', s.flipRest.toDouble(), 200, 1200, '${s.flipRest}',
                      (v) => s.update((s) => s.flipRest = v.round())),
                  _slider('Fire', s.flipFire.toDouble(), 200, 1200, '${s.flipFire}',
                      (v) => s.update((s) => s.flipFire = v.round())),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static String _pct(double v) => '${(v * 100).round()}%';

  static String _compassHint(CompassState c) => switch (c) {
        CompassState.linked => 'Up on the knob is where your phone points',
        CompassState.botNoMagnetometer => 'Bot sensor is in game mode (no magnetometer) — press b on serial',
        CompassState.noPhoneCompass => 'No phone compass reading — up is north',
        CompassState.off => 'Up on the knob is magnetic north',
      };

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 10),
        child: Text(t, style: kLabel),
      );

  Widget _actionRow({
    required String title,
    required String subtitle,
    required String buttonLabel,
    required VoidCallback? onTap,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Palette.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(color: Palette.muted, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: Palette.text,
              side: const BorderSide(color: Palette.lineHi),
              shape: const StadiumBorder(),
            ),
            onPressed: onTap,
            child: Text(buttonLabel),
          ),
        ],
      ),
    );
  }

  /// Bot-config slider: live while dragging, sent to the bot on release.
  Widget _cfg(BotConfig cfg, String label, int i, double min, double max, String Function(double) shown,
      {String? hint}) {
    final value = cfg[i].clamp(min, max);
    return _sliderRow(
      label,
      value,
      min,
      max,
      shown(value),
      (v) => engine.editConfig(cfg.withValue(i, v), commit: false),
      onEnd: (v) => engine.editConfig(engine.botConfig!.withValue(i, v)),
      hint: hint,
    );
  }

  Widget _slider(String label, double value, double min, double max, String shown, ValueChanged<double> onChanged,
          {String? hint}) =>
      _sliderRow(label, value, min, max, shown, onChanged, hint: hint);

  Widget _sliderRow(String label, double value, double min, double max, String shown, ValueChanged<double> onChanged,
      {ValueChanged<double>? onEnd, String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label, style: const TextStyle(fontSize: 14)),
              const Spacer(),
              Text(shown,
                  style: const TextStyle(
                      fontSize: 13, color: Palette.muted, fontFeatures: [FontFeature.tabularFigures()])),
            ],
          ),
          if (hint != null) Text(hint, style: const TextStyle(color: Palette.muted, fontSize: 12)),
          SizedBox(
            height: 32,
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              activeColor: Palette.text,
              onChanged: onChanged,
              onChangeEnd: onEnd,
            ),
          ),
        ],
      ),
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool>? onChanged, {String? hint}) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label, style: const TextStyle(fontSize: 14)),
      subtitle: hint == null ? null : Text(hint, style: const TextStyle(color: Palette.muted, fontSize: 12)),
      value: value,
      activeThumbColor: Palette.bg,
      activeTrackColor: Palette.text,
      onChanged: onChanged,
    );
  }
}
