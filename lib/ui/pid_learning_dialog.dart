import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../control/drive_engine.dart';
import '../control/pid_learning.dart';
import 'theme.dart';

/// PIDS learning dialog:
/// 1. Drives straight until the bot veers obviously to compute wheel trims.
/// 2. Runs closed-loop IMU-drive ±90° turns across adaptive PIDS gains to
///    find the fastest stabilizing configuration and stores it in bot flash.
Future<void> showPidLearning(BuildContext context, DriveEngine engine) async {
  if (engine.calibrating || !engine.link.connected || engine.botConfig == null) return;
  engine.beginPidLearning();
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Palette.bg.withValues(alpha: 0.96),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (context, _, _) => _PidLearningView(engine: engine),
    transitionBuilder: (context, a, _, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(
        scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)),
        child: child,
      ),
    ),
  );
  engine.endPidLearning();
}

class _PidLearningView extends StatefulWidget {
  const _PidLearningView({required this.engine});
  final DriveEngine engine;

  @override
  State<_PidLearningView> createState() => _PidLearningViewState();
}

class _PidLearningViewState extends State<_PidLearningView> {
  DriveEngine get engine => widget.engine;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    engine.link.addListener(_onLink);
  }

  @override
  void dispose() {
    engine.link.removeListener(_onLink);
    super.dispose();
  }

  void _onLink() {
    if (!engine.link.connected) _close();
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: engine,
      builder: (context, _) {
        final pl = engine.pidLearning;
        if (pl == null) return const SizedBox.shrink();
        final live = engine.sensorOk;
        final cal = engine.headingCalibrated;
        final running = engine.pidLearningRunning;

        final (title, body) = switch (pl.phase) {
          PidLearningPhase.waiting when !cal => (
              'Installation setup required',
              'Run Motor & IMU installation once first so the bot knows its wiring and IMU direction.'
            ),
          PidLearningPhase.waiting when !live => (
              'Waiting for the bot\'s sensor…',
              'PIDS learning needs a live heading.'
            ),
          PidLearningPhase.waiting => (
              'Learn trims & PIDS',
              'One brief forward drive to trim the wheels, then in-place sharp turns ramping '
                  'acceleration until it oscillates.'
            ),
          PidLearningPhase.fwdSettle || PidLearningPhase.fwdDrive || PidLearningPhase.fwdCoast => (
              'Driving straight…',
              'Measuring wheel balance until it veers.'
            ),
          PidLearningPhase.pidApply || PidLearningPhase.pidTurn => (
              'Sharp turn ${pl.trial + 1} / ${PidLearning.maxTrials}…',
              'Ramping acceleration until oscillation.'
            ),
          PidLearningPhase.done => (
              'PIDS saved to bot',
              _doneSummary(pl),
            ),
          PidLearningPhase.failed => (
              'Could not stabilize',
              'Check battery, floor grip, and heading calibration, then try again.'
            ),
        };

        final Widget action = switch (pl.phase) {
          PidLearningPhase.done => _pill('Done', primary: true, onTap: _close),
          PidLearningPhase.failed => _pill('Try again', primary: true, onTap: engine.retryPidLearning),
          _ when !running => _pill('Start', primary: true, onTap: (live && cal) ? engine.startPidLearning : null),
          _ => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: pl.progress,
                    minHeight: 3,
                    backgroundColor: Palette.line,
                    color: Palette.stability,
                  ),
                ),
                const SizedBox(height: 14),
                _pill('Stop', onTap: engine.stopPidLearning),
              ],
            ),
        };

        return SafeArea(
          child: LayoutBuilder(builder: (context, box) {
            final dial = math.min(box.maxHeight * 0.65, box.maxWidth * 0.36);
            return Material(
              type: MaterialType.transparency,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _HeadingGauge(engine: engine, size: dial),
                  const SizedBox(width: 48),
                  SizedBox(
                    width: 300,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('PIDS LEARNING', style: kLabel),
                        const SizedBox(height: 10),
                        Text(title, style: const TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 8),
                        Text(body, style: const TextStyle(color: Palette.muted, height: 1.35)),
                        const SizedBox(height: 24),
                        action,
                        if (!running && pl.phase != PidLearningPhase.done) ...[
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: _close,
                            style: TextButton.styleFrom(foregroundColor: Palette.muted, padding: EdgeInsets.zero),
                            child: const Text('Cancel'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          }),
        );
      },
    );
  }

  static String _doneSummary(PidLearning pl) {
    final best = pl.bestTrial;
    final trimStr = 'Trim L ${(pl.trimL * 100).round()}% · R ${(pl.trimR * 100).round()}%';
    if (best == null) return trimStr;
    return '$trimStr\nBest turn settled in ${(best.settleTime * 1000).round()} ms '
        '(overshoot ${best.overshootDeg.toStringAsFixed(1)}°).';
  }

  Widget _pill(String label, {required VoidCallback? onTap, bool primary = false}) {
    return primary
        ? FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Palette.stability,
              foregroundColor: Colors.black,
              minimumSize: const Size(100, 48),
              shape: const StadiumBorder(),
            ),
            onPressed: onTap,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1)),
          )
        : OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: Palette.text,
              side: const BorderSide(color: Palette.lineHi),
              minimumSize: const Size(100, 48),
              shape: const StadiumBorder(),
            ),
            onPressed: onTap,
            child: Text(label),
          );
  }
}

class _HeadingGauge extends StatelessWidget {
  const _HeadingGauge({required this.engine, required this.size});
  final DriveEngine engine;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double?>(
      valueListenable: engine.heading,
      builder: (context, h, _) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _GaugePainter(heading: h),
          child: h == null
              ? const Center(child: Text('NO SENSOR', style: kLabel))
              : null,
        ),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({required this.heading});
  final double? heading;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 6;
    canvas.drawCircle(c, r, Paint()..color = Palette.surface);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Palette.line,
    );
    final h = heading;
    if (h == null) return;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(h * math.pi / 180);
    final p = Paint()
      ..color = Palette.stability
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset.zero, Offset(0, -r + 24), p);
    final head = Path()
      ..moveTo(0, -r + 12)
      ..lineTo(-8, -r + 28)
      ..lineTo(8, -r + 28)
      ..close();
    canvas.drawPath(head, Paint()..color = Palette.stability);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GaugePainter old) => old.heading != heading;
}
