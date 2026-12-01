import 'dart:math' as math;

/// How logical wheels (left/right) map onto the two motor channels (A = the
/// first pair in the drive packet, B = the second).
class MotorMap {
  final bool swap, invA, invB;
  const MotorMap({this.swap = false, this.invA = false, this.invB = false});

  static const identity = MotorMap();

  /// Map from the steer-right test.
  ///
  /// [sA]/[sB]: yaw sign (+1 = clockwise) when channel A/B alone is driven
  /// forward. Turning is fully determined by them; forward vs backward is
  /// not (swapped wires and both-inverted spin identically), so the simplest
  /// wiring is assumed and [reverse] picks the other one.
  factory MotorMap.fromSigns(int sA, int sB, {bool reverse = false}) {
    final useSwap = (sA < 0 && sB > 0) != reverse;
    return useSwap
        ? MotorMap(swap: true, invA: sA > 0, invB: sB < 0)
        : MotorMap(swap: false, invA: sA < 0, invB: sB > 0);
  }

  /// Logical (left, right) → channel commands (a, b).
  ({double a, double b}) apply(double left, double right) {
    final a = swap ? right : left;
    final b = swap ? left : right;
    return (a: invA ? -a : a, b: invB ? -b : b);
  }
}

enum MotorTestPhase {
  waiting,
  settle,
  turn,
  coast,
  askTurn,
  failed,
}

/// Motor & IMU installation calibration programme.
///
/// Commands a single right turn (channel A forward, channel B backward) by
/// ramping power up while integrating all 3 raw gyro axes (Z, X, Y). The axis
/// that changed the most is selected first ([detectedAxis]: 0 = Z, 1 = X, 2 = Y),
/// and together with the user's answer ("Did the bot turn right?") determines
/// both the motor installation mode (normal vs swapped) and the IMU sign
/// (upright vs mirrored), plus [minPower] and [turnGain].
class MotorTest {
  MotorTest();

  MotorTestPhase phase = MotorTestPhase.waiting;

  // Results.
  int detectedAxis = 0; // 0 = Z, 1 = X, 2 = Y
  double dYaw = 0; // signed integrated deg on detectedAxis (raw -gyro*RAD2DEG)
  double minPower = 0.12;
  double turnGain = 0; // deg/s per unit of logical turn

  static const _settle = 0.2, _coast = 0.4;
  static const _rampRate = 0.8, _rampMax = 0.8, _turnLimit = 45.0;
  static const _moveRate = 20.0; // deg/s: "it started turning"
  static const _lag = 0.08; // s: command → yaw response

  double _t0 = 0;
  double? _lastT;
  double _dZ = 0, _dX = 0, _dY = 0;
  double _turnFraction = 0;
  double? _startPower;
  final _cmdHist = <(double, double)>[]; // (t, power) during the ramp
  // Line fit |rate| = s·(p − p0) after motion starts.
  int _n = 0;
  double _sp = 0, _sr = 0, _spp = 0, _spr = 0;
  double? _movedAt;
  double _slope = 0;

  bool get awaitingAnswer => phase == MotorTestPhase.askTurn;

  /// 0..1 progress for the UI.
  double get progress => switch (phase) {
        MotorTestPhase.waiting || MotorTestPhase.failed => 0,
        MotorTestPhase.settle => 0.1,
        MotorTestPhase.turn => 0.1 + 0.65 * _turnFraction,
        MotorTestPhase.coast => 0.85,
        MotorTestPhase.askTurn => 1,
      };

  void retry() {
    phase = MotorTestPhase.waiting;
    detectedAxis = 0;
    dYaw = 0;
    _dZ = _dX = _dY = 0;
    _lastT = null;
    _startPower = null;
    _turnFraction = 0;
  }

  void _go(MotorTestPhase p, double t) {
    phase = p;
    _t0 = t;
  }

  double _lagged(double t) {
    for (var i = _cmdHist.length - 1; i >= 0; i--) {
      if (_cmdHist[i].$1 <= t - _lag) return _cmdHist[i].$2;
    }
    return 0;
  }

  /// One tick. [gx], [gy], [gz]: raw 3-axis gyro rates in deg/s (-gyro*RAD2DEG),
  /// null without a live sensor. Returns raw channel commands (a, b), −1..1.
  ({double a, double b}) step(
    double t, {
    required double? gx,
    required double? gy,
    required double? gz,
    required bool running,
  }) {
    const stop = (a: 0.0, b: 0.0);
    if (awaitingAnswer || phase == MotorTestPhase.failed) return stop;

    if (!running || gx == null || gy == null || gz == null) {
      phase = MotorTestPhase.waiting;
      _turnFraction = 0;
      _lastT = null;
      return stop;
    }
    if (phase == MotorTestPhase.waiting) _go(MotorTestPhase.settle, t);
    final el = t - _t0;
    final dt = _lastT == null ? 0.0 : (t - _lastT!).clamp(0.0, 0.1);
    _lastT = t;

    switch (phase) {
      case MotorTestPhase.settle:
        if (el >= _settle) {
          _dZ = _dX = _dY = 0;
          _cmdHist.clear();
          _n = 0;
          _sp = _sr = _spp = _spr = 0;
          _movedAt = null;
          _startPower = null;
          _slope = 0;
          _turnFraction = 0;
          _go(MotorTestPhase.turn, t);
        }
        return stop;
      case MotorTestPhase.turn:
        _dZ += gz * dt;
        _dX += gx * dt;
        _dY += gy * dt;
        final domRate = math.max(gz.abs(), math.max(gx.abs(), gy.abs()));
        final p = math.min(_rampMax, _rampRate * el);
        _cmdHist.add((t, p));
        final pl = _lagged(t);
        if (domRate > _moveRate) {
          _movedAt ??= t;
          _startPower ??= pl;
        }
        if (_movedAt != null && t - _movedAt! > 0.15 && pl > 0) {
          _n++;
          _sp += pl;
          _sr += domRate;
          _spp += pl * pl;
          _spr += pl * domRate;
        }
        final turned = math.max(_dZ.abs(), math.max(_dX.abs(), _dY.abs()));
        final maxTime = _rampMax / _rampRate;
        _turnFraction = math.max(turned / _turnLimit, el / maxTime).clamp(0.0, 1.0);
        if (turned >= _turnLimit || el >= maxTime) {
          final fit = _fitLine();
          _slope = fit.slope;
          if (fit.start != null) _startPower = fit.start;
          _go(MotorTestPhase.coast, t);
        }
        return (a: p, b: -p);
      case MotorTestPhase.coast:
        _dZ += gz * dt;
        _dX += gx * dt;
        _dY += gy * dt;
        if (el >= _coast) {
          // Select whichever IMU axis changed the most first.
          final az = _dZ.abs(), ax = _dX.abs(), ay = _dY.abs();
          if (ax >= az && ax >= ay) {
            detectedAxis = 1;
            dYaw = _dX;
          } else if (ay >= az && ay >= ax) {
            detectedAxis = 2;
            dYaw = _dY;
          } else {
            detectedAxis = 0;
            dYaw = _dZ;
          }
          if (_startPower == null || dYaw.abs() < 3) {
            phase = MotorTestPhase.failed;
          } else {
            minPower = (0.9 * _startPower!).clamp(0.0, 0.35);
            turnGain = _slope;
            phase = MotorTestPhase.askTurn;
          }
        }
        return stop;
      default:
        return stop;
    }
  }

  /// Least squares |rate| = s·p + c → slope s and start power p0 = −c/s.
  ({double slope, double? start}) _fitLine() {
    final den = _n * _spp - _sp * _sp;
    if (_n < 5 || den <= 0) return (slope: _n > 0 && _spp > 0 ? _spr / _spp : 0.0, start: null);
    final s = (_n * _spr - _sp * _sr) / den;
    final c = (_sr - s * _sp) / _n;
    if (s <= 0) return (slope: 0.0, start: null);
    final p0 = -c / s;
    return (slope: s, start: (p0 >= 0 && p0 <= _rampMax) ? p0 : null);
  }
}
