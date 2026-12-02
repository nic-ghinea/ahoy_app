import 'dart:math' as math;

import '../core/angles.dart';
import 'mixer.dart';

/// Sensor assist mode.
enum AssistMode {
  /// Assist off: plain manual arcade drive (DIRECT wheel commands).
  disarmed,

  /// Manual drive; the bot holds the line and turns at the commanded rate.
  stability,

  /// Absolute heading: point the knob, the bot faces & drives that way.
  tare,
}

/// App-side tunables (the stability gains live on the bot).
class CoreConfig {
  final double maxSpeed; // 0..1
  final double turnSpeed; // 0..1, manual turn authority (DISARMED)
  final double expo; // 0..1
  final bool pivot; // DISARMED turns pivot on one wheel

  const CoreConfig({
    this.maxSpeed = 1.0,
    this.turnSpeed = 0.7,
    this.expo = 0.3,
    this.pivot = true,
  });
}

/// Driver inputs. Sticks are -1..1 (throttle up +, steer right +).
/// Knob: heading in the screen frame (null = not touching), throttle 0..1.
class DriveInputs {
  double throttle = 0;
  double steer = 0;
  double? knobHeading;
  double knobThrottle = 0;
}

/// What to send to the bot this tick.
sealed class BotCommand {
  const BotCommand();
}

/// DISARMED: logical wheel speeds (the engine maps them to channels).
class DirectCommand extends BotCommand {
  final Wheels wheels;
  const DirectCommand(this.wheels);
}

/// STABILITY: throttle −1..1, turn rate deg/s (+ = right).
class RateCommand extends BotCommand {
  final double throttle, rate;
  const RateCommand(this.throttle, this.rate);
}

/// TARE: throttle 0..1 and target heading in the bot's IMU frame.
class HeadingCommand extends BotCommand {
  final double throttle, headingImu;
  const HeadingCommand(this.throttle, this.headingImu);
}

/// App-side brain: telemetry timing, heading frame, and turning driver input
/// into intent for the bot's stability system.
/// Clock-agnostic (seconds from any monotonic source) so it runs in tests.
class AssistCore {
  AssistCore();

  /// Raw → screen heading: heading = sign·raw + offset.
  double headingSign = 1;
  double headingOffset = 0;

  AssistMode _mode = AssistMode.disarmed;
  AssistMode get mode => _mode;
  set mode(AssistMode m) {
    if (m == _mode) return;
    _mode = m;
    _holdImu = null;
  }

  // --- telemetry state ---
  double? _psi; // screen heading at the last sample
  int? _stampPrev;
  double _tSample = -1e9; // phone arrival time
  double _tSampleTrue = -1e9; // when the sample happened (phone clock)
  double _period = 0.02;
  int _periodCount = 0;
  double _botTime = 0;
  double? _clockOff;
  double _gyroRate = 0; // screen-frame deg/s
  double? _rawNow; // last raw heading (IMU frame)

  // --- command state ---
  double? _holdImu; // TARE target in the IMU frame (world-fixed)

  double get yawRate => _gyroRate;

  /// Last raw IMU heading (null before the first sample).
  double? get rawHeading => _rawNow;

  bool sensorFresh(double t) => _psi != null && t - _tSample < 0.3;

  /// Screen heading extrapolated to [t] with the gyro rate; null if stale.
  double? headingAt(double t) {
    if (!sensorFresh(t)) return null;
    final age = (t - _tSampleTrue).clamp(0.0, 0.12);
    return wrap360(_psi! + _gyroRate * age);
  }

  /// Screen heading for a raw IMU heading, and back.
  double toScreen(double raw) => wrap360(headingSign * raw + headingOffset);
  double toImu(double screen) => wrap360(headingSign * (screen - headingOffset));

  /// Moves the screen frame (phone turned, or calibration dial). The TARE
  /// hold lives in the IMU frame, so it stays fixed in the world.
  void setHeadingOffset(double offset) {
    final d = wrap180(offset - headingOffset);
    if (d == 0) return;
    headingOffset = wrap360(offset);
    if (_psi != null) _psi = wrap360(_psi! + d);
  }

  /// Feeds one telemetry packet. [stampMs]: bot sample time (uint16 ms);
  /// [t]: phone arrival time; [sampleAge]: sample → send on the bot;
  /// [downlink]: best-case one-way link delay; [rateImu]: gyro rate.
  void onTelemetry({
    required double rawHeading,
    required bool valid,
    required double t,
    required int stampMs,
    double sampleAge = 0,
    double downlink = 0,
    double rateImu = 0,
  }) {
    if (!valid) {
      _psi = null;
      _stampPrev = null;
      return;
    }
    final dtArr = t - _tSample;
    final prevStamp = _stampPrev;
    final linked = prevStamp != null && dtArr < 10;
    final dMs = linked ? (stampMs - prevStamp) & 0xFFFF : 0;
    if (linked && dMs == 0) return; // heartbeat repeating a sample

    if (linked) {
      // The IMU samples on a fixed clock: snap to whole periods.
      final measured = dMs / 1000.0;
      final n = math.max(1, (measured / _period).round());
      final alpha = math.max(0.03, 1 / (++_periodCount + 1));
      if (measured < 0.15) _period += alpha * (measured / n - _period);
      final T = n * _period;

      _botTime += T;
      final off = t - sampleAge - _botTime;
      final prevOff = _clockOff;
      _clockOff = prevOff == null ? off : math.min(prevOff + 0.01 * dtArr.clamp(0.0, 0.2), off);
      _tSampleTrue = _botTime + _clockOff! - downlink;
    } else {
      _tSampleTrue = t;
      _clockOff = null;
      _botTime = 0;
    }
    final rawNow = headingSign * rawHeading;
    _rawNow = rawHeading;
    _stampPrev = stampMs;
    _tSample = t;
    _gyroRate = headingSign * rateImu;
    _psi = wrap360(rawNow + headingOffset);
  }

  /// This tick's command for the bot.
  BotCommand command({required DriveInputs input, required CoreConfig cfg, required double maxRate}) {
    final thr = shapeStick(input.throttle, cfg.expo);
    final st = shapeStick(input.steer, cfg.expo);
    switch (_mode) {
      case AssistMode.disarmed:
        return DirectCommand(mix(thr * cfg.maxSpeed, st * cfg.turnSpeed, pivot: cfg.pivot));
      case AssistMode.stability:
        return RateCommand(thr * cfg.maxSpeed, st * maxRate);
      case AssistMode.tare:
        final knob = input.knobHeading;
        if (knob != null) {
          _holdImu = toImu(knob);
        } else if (_holdImu == null && _rawNow != null) {
          _holdImu = _rawNow; // entering TARE: hold where it points now
        }
        final hold = _holdImu;
        if (hold == null) return const RateCommand(0, 0); // no heading yet: stay put
        return HeadingCommand(input.knobThrottle * cfg.maxSpeed, hold);
    }
  }

  /// Forget transient state (disconnect).
  void halt() {
    _holdImu = null;
    _psi = null;
    _stampPrev = null;
    _rawNow = null;
  }
}
