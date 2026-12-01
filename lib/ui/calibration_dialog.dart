import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../control/drive_engine.dart';
import '../control/motor_setup.dart';
import '../core/angles.dart';
import 'theme.dart';

/// Heading calibration: turnable heading dial only (no motor test).
/// Dragging the dial updates [DriveEngine.headingOffset] and saves it to the
/// bot's flash on release.
Future<void> showHeadingCalibration(BuildContext context, DriveEngine engine) async {
  if (!engine.link.connected) return;
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close heading calibration',
    barrierColor: Palette.bg.withValues(alpha: 0.96),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (context, _, _) => _HeadingCalibrationView(engine: engine),
    transitionBuilder: (context, a, _, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(
        scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)),
        child: child,
      ),
    ),
  );
  engine.commitHeadingOffset();
}

/// One-time Motor & IMU installation setup: tap "Turn right" — the bot turns
/// right once; "Did the bot turn right?" sets both the motor installation mode
/// and the IMU orientation (upright / mirrored) in bot flash.
Future<void> showInstallationCalibration(
  BuildContext context,
  DriveEngine engine, {
  bool mandatory = false,
}) async {
  if (engine.calibrating || !engine.link.connected) return;
  engine.beginCalibration();
  engine.beginMotorTest();
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Palette.bg.withValues(alpha: 0.96),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (context, _, _) => _InstallationView(engine: engine, mandatory: mandatory),
    transitionBuilder: (context, a, _, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(
        scale: Tween(begin: 0.96, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)),
        child: child,
      ),
    ),
  );
  engine.endCalibration();
}

class _HeadingCalibrationView extends StatefulWidget {
  const _HeadingCalibrationView({required this.engine});
  final DriveEngine engine;

  @override
  State<_HeadingCalibrationView> createState() => _HeadingCalibrationViewState();
}

class _HeadingCalibrationViewState extends State<_HeadingCalibrationView> {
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
    if (!engine.link.connected && !_closing && mounted) {
      _closing = true;
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: engine,
      builder: (context, _) {
        final off = engine.headingOffset.round();
        final offText = '${off > 0 ? '+' : ''}$off°';
        return SafeArea(
          child: LayoutBuilder(builder: (context, box) {
            final dial = math.min(box.maxHeight * 0.72, box.maxWidth * 0.42);
            return Material(
              type: MaterialType.transparency,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _Dial(engine: engine, size: dial, enabled: true),
                  const SizedBox(width: 48),
                  SizedBox(
                    width: 280,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('HEADING CALIBRATION', style: kLabel),
                        const SizedBox(height: 10),
                        const Text(
                          'Turn the dial to align the bot',
                          style: TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Drag the knob until the arrow matches where the bot\'s nose points. '
                          'Offset: $offText (saved to bot flash).',
                          style: const TextStyle(color: Palette.muted, height: 1.35),
                        ),
                        const SizedBox(height: 24),
                        _pill('Done', primary: true, onTap: () => Navigator.of(context).pop()),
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
}

class _InstallationView extends StatefulWidget {
  const _InstallationView({required this.engine, required this.mandatory});
  final DriveEngine engine;
  final bool mandatory;

  @override
  State<_InstallationView> createState() => _InstallationViewState();
}

class _InstallationViewState extends State<_InstallationView> {
  DriveEngine get engine => widget.engine;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    engine.link.addListener(_onLink);
    engine.addListener(_onEngine);
  }

  @override
  void dispose() {
    engine.link.removeListener(_onLink);
    engine.removeListener(_onEngine);
    super.dispose();
  }

  void _onLink() {
    if (!engine.link.connected) _close();
  }

  void _onEngine() {
    if (engine.motorTest == null) _close();
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.mandatory,
      child: ListenableBuilder(
        listenable: engine,
        builder: (context, _) => engine.motorTest != null ? _motorStep(context) : const SizedBox.shrink(),
      ),
    );
  }

  Widget _motorStep(BuildContext context) {
    final mt = engine.motorTest!;
    final live = engine.sensorOk;
    final running = engine.motorTestRunning;
    final (title, body) = switch (mt.phase) {
      MotorTestPhase.waiting when !live =>
        ('Waiting for the bot\'s sensor…', 'Installation setup needs a live heading.'),
      MotorTestPhase.waiting => (
          'Make the bot turn right',
          'The bot will turn right once to detect motor wiring and IMU direction. '
              'You only need to do this once per build.'
        ),
      MotorTestPhase.askTurn => (
          'Did the bot turn right?',
          'Clockwise, seen from above. Your answer sets the motor wiring and IMU orientation in flash.'
        ),
      MotorTestPhase.failed => ('The bot barely turned', 'Check the battery and motors, then try again.'),
      _ => ('Turning right…', 'Watch which way it turns.'),
    };

    final Widget action = switch (mt.phase) {
      MotorTestPhase.askTurn => Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _pill('Yes', primary: true, onTap: () => engine.answerTurn(turnedRight: true)),
            _pill('No, it turned left', onTap: () => engine.answerTurn(turnedRight: false)),
          ],
        ),
      MotorTestPhase.failed => _pill('Try again', primary: true, onTap: engine.retryMotorTest),
      _ when !running => _pill('Turn right', primary: true, onTap: live ? engine.startMotorTest : null),
      _ => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: mt.progress,
                minHeight: 3,
                backgroundColor: Palette.line,
                color: Palette.tare,
              ),
            ),
            const SizedBox(height: 14),
            _pill('Stop', onTap: engine.stopMotorTest),
          ],
        ),
    };

    return SafeArea(
      child: LayoutBuilder(builder: (context, box) {
        final dial = math.min(box.maxHeight * 0.7, box.maxWidth * 0.4);
        return Material(
          type: MaterialType.transparency,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _Dial(engine: engine, size: dial, enabled: !running),
              const SizedBox(width: 48),
              SizedBox(
                width: 280,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('MOTOR & IMU INSTALLATION', style: kLabel),
                    const SizedBox(height: 10),
                    Text(title, style: const TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Text(body, style: const TextStyle(color: Palette.muted, height: 1.35)),
                    const SizedBox(height: 24),
                    action,
                    if (!widget.mandatory && !running) ...[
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
  }
}

Widget _pill(String label, {required VoidCallback? onTap, bool primary = false}) {
  return primary
      ? FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Palette.tare,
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

/// Turnable live heading dial: drag to rotate and align the arrow with the
/// bot's nose (updates [DriveEngine.headingOffset]).
class _Dial extends StatefulWidget {
  const _Dial({required this.engine, required this.size, this.enabled = true});
  final DriveEngine engine;
  final double size;
  final bool enabled;

  @override
  State<_Dial> createState() => _DialState();
}

class _DialState extends State<_Dial> {
  int? _pointer;
  double? _lastAngle;

  double? _angleAt(Offset local) {
    final v = local - Offset(widget.size / 2, widget.size / 2);
    if (v.distance < 12) return null;
    return math.atan2(v.dx, -v.dy) * 180 / math.pi;
  }

  void _release() {
    if (_pointer == null) return;
    _pointer = null;
    _lastAngle = null;
    setState(() {});
    widget.engine.commitHeadingOffset();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (!widget.enabled || _pointer != null) return;
        if (widget.engine.heading.value == null || widget.engine.botConfig == null) return;
        _pointer = e.pointer;
        _lastAngle = _angleAt(e.localPosition);
        setState(() {});
      },
      onPointerMove: (e) {
        if (e.pointer != _pointer) return;
        final a = _angleAt(e.localPosition);
        if (a == null) return;
        final prev = _lastAngle;
        _lastAngle = a;
        if (prev == null) return;
        final delta = wrap180(a - prev);
        widget.engine.headingOffset = wrap180(widget.engine.headingOffset + delta);
      },
      onPointerUp: (e) {
        if (e.pointer == _pointer) _release();
      },
      onPointerCancel: (e) {
        if (e.pointer == _pointer) _release();
      },
      child: ValueListenableBuilder<double?>(
        valueListenable: widget.engine.heading,
        builder: (context, h, _) => SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            painter: _DialPainter(heading: h, active: _pointer != null),
            child: h == null
                ? Center(
                    child: ListenableBuilder(
                      listenable: widget.engine,
                      builder: (context, _) => Text(
                        widget.engine.sensorProblem ?? 'WAITING FOR SENSOR',
                        style: kLabel,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  _DialPainter({required this.heading, required this.active});
  final double? heading;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 6;
    final live = heading != null;
    final accent = live ? Palette.tare : Palette.faint;

    canvas.drawCircle(c, r, Paint()..color = Palette.surface);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = active ? 2.5 : 1.5
        ..color = active ? Palette.tare : Palette.line,
    );

    // Fixed "up" reference.
    final up = Path()
      ..moveTo(c.dx - 7, c.dy - r - 2)
      ..lineTo(c.dx + 7, c.dy - r - 2)
      ..lineTo(c.dx, c.dy - r + 9)
      ..close();
    canvas.drawPath(up, Paint()..color = Palette.muted);

    if (!live) return;

    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(heading! * math.pi / 180);

    // Knurled edge that turns with the dial.
    final tick = Paint()
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 72; i++) {
      final a = i * 5 * math.pi / 180;
      final major = i % 18 == 0;
      tick.color = major ? Palette.lineHi : Palette.line;
      final r0 = r - (major ? 18 : 10);
      canvas.drawLine(
        Offset(math.sin(a) * r0, -math.cos(a) * r0),
        Offset(math.sin(a) * (r - 4), -math.cos(a) * (r - 4)),
        tick,
      );
    }

    // Top-down bot.
    final s = r * 0.34;
    final body = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(0, s * 0.15), width: s * 1.5, height: s * 1.7),
      Radius.circular(s * 0.22),
    );
    canvas.drawRRect(body, Paint()..color = Palette.surfaceHi);
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Palette.lineHi,
    );
    // Wheels
    final wheel = Paint()..color = Palette.faint;
    for (final x in [-1, 1]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x * s * 0.88, s * 0.35), width: s * 0.22, height: s * 0.75),
          Radius.circular(s * 0.08),
        ),
        wheel,
      );
    }
    // Flipper wedge = front.
    final wedge = Path()
      ..moveTo(-s * 0.75, -s * 0.55)
      ..lineTo(s * 0.75, -s * 0.55)
      ..lineTo(s * 0.6, -s * 0.95)
      ..lineTo(-s * 0.6, -s * 0.95)
      ..close();
    canvas.drawPath(wedge, Paint()..color = accent);

    // Pointer out to the rim.
    final p = Paint()
      ..color = accent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(0, -s * 1.15), Offset(0, -r + 26), p);
    final head = Path()
      ..moveTo(0, -r + 14)
      ..lineTo(-9, -r + 30)
      ..lineTo(9, -r + 30)
      ..close();
    canvas.drawPath(head, Paint()..color = accent);

    canvas.restore();
  }

  @override
  bool shouldRepaint(_DialPainter old) => old.heading != heading || old.active != active;
}
