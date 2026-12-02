import 'dart:math' as math;

import '../core/angles.dart';
import 'bot_config.dart';

enum PidLearningPhase {
  waiting,
  fwdSettle,
  fwdDrive,
  fwdCoast,
  pidApply,
  pidTurn,
  done,
  failed,
}

class PidTrialResult {
  final int index;
  final double scale;
  final BotConfig config;
  final bool settled;
  final double settleTime;
  final double overshootDeg;
  final int oscillations;

  const PidTrialResult({
    required this.index,
    required this.scale,
    required this.config,
    required this.settled,
    required this.settleTime,
    required this.overshootDeg,
    required this.oscillations,
  });

  bool get clean => settled && overshootDeg <= 12.0 && oscillations <= 2;
}

class PidStepResult {
  /// Stage 1: raw channel commands (a, b) for the brief straight-drive veer test.
  final ({double a, double b})? directChannels;

  /// Stage 2: target heading (IMU frame, deg) for closed-loop in-place sharp turns.
  final double? targetHeadingImu;

  /// Non-null when a new BotConfig should be written to the bot.
  final BotConfig? applyConfig;

  const PidStepResult({this.directChannels, this.targetHeadingImu, this.applyConfig});

  static const stop = PidStepResult(directChannels: (a: 0.0, b: 0.0));
}

/// Two-stage PIDS learning programme:
///
/// 1. One brief forward drive until the bot veers obviously → sets wheel trims.
/// 2. Several in-place sharp turns (±120°), ramping acceleration & PID gains
///    upward until the bot oscillates/overshoots, then immediately stopping
///    and saving the last clean (fastest non-oscillating) config to bot flash.
class PidLearning {
  PidLearning(this.base);

  final BotConfig base;

  static const int maxTrials = 5;
  static const _settleTime = 0.15;
  static const _coastTime = 0.20;
  static const _applyWait = 0.08;
  static const _fwdRate = 1.4, _fwdMax = 0.85, _fwdVeerLimit = 12.0, _fwdMaxTime = 0.65;
  static const _lag = 0.08;
  static const _stepDeg = 120.0; // > sharpAngle (90°): always spins in place
  static const _settleBand = 4.0;
  static const _settleRate = 15.0;
  static const _settleHold = 0.15;
  static const _trialTimeout = 2.0;

  PidLearningPhase phase = PidLearningPhase.waiting;

  // Stage 1 results.
  double trimL = 1.0, trimR = 1.0;

  // Stage 2 state & results.
  int trial = 0;
  final List<PidTrialResult> trials = [];
  PidTrialResult? bestTrial;
  BotConfig? bestConfig;

  BotConfig? _trimmedBase;
  double _t0 = 0, _psi0 = 0;
  final _cmdHist = <(double, double)>[];
  double _fpp = 0, _fpr = 0;

  // Ramp-until-oscillation state.
  double _scale = 0.7;
  PidTrialResult? _lastClean;
  BotConfig? _curConfig;
  int _dir = 1;
  double _targetPsi = 0;
  double _targetImu = 0;
  double _overshoot = 0;
  int _oscillations = 0;
  int _lastErrSign = 0;
  bool _enteredNear = false;
  double? _settledSince;
  bool _trialActive = false;

  bool get finished => phase == PidLearningPhase.done || phase == PidLearningPhase.failed;

  double get progress => switch (phase) {
        PidLearningPhase.waiting || PidLearningPhase.failed => 0,
        PidLearningPhase.fwdSettle => 0.05,
        PidLearningPhase.fwdDrive => 0.15,
        PidLearningPhase.fwdCoast => 0.22,
        PidLearningPhase.pidApply || PidLearningPhase.pidTurn =>
          0.25 + 0.75 * (trial / maxTrials).clamp(0.0, 1.0),
        PidLearningPhase.done => 1,
      };

  void retry() {
    phase = PidLearningPhase.waiting;
    trimL = 1.0;
    trimR = 1.0;
    trial = 0;
    trials.clear();
    bestTrial = null;
    bestConfig = null;
    _trimmedBase = null;
    _scale = 0.7;
    _lastClean = null;
  }

  /// Builds a candidate PIDS config at acceleration scale [scale] (~0.4..3.5).
  /// Ramps angular acceleration & braking (rateAccel / brakeDecel) and tracking
  /// gains while keeping max turn speed (maxRate) fixed.
  static BotConfig candidateConfig(BotConfig base, double scale) {
    final s = scale.clamp(0.4, 3.5);
    final mp = base[BotConfig.minPower];
    return base
        .withValue(BotConfig.rateKp, 0.0015 * s)
        .withValue(BotConfig.rateKi, 0.0100 * s)
        .withValue(BotConfig.rateKff, 0.0022)
        .withValue(BotConfig.friction, mp.clamp(0.02, 0.25))
        .withValue(BotConfig.headKp, 6.0 * s)
        .withValue(BotConfig.rateAccel, (2000.0 * s).clamp(600.0, 20000.0))
        .withValue(BotConfig.brakeDecel, (2500.0 * s).clamp(800.0, 25000.0));
  }

  void _go(PidLearningPhase p, double t) {
    phase = p;
    _t0 = t;
  }

  double _lagged(double t) {
    for (var i = _cmdHist.length - 1; i >= 0; i--) {
      if (_cmdHist[i].$1 <= t - _lag) return _cmdHist[i].$2;
    }
    return 0;
  }

  /// One tick at 50 Hz.
  PidStepResult step(
    double t,
    double? psi,
    double? rate,
    double? rawHeading, {
    required bool running,
  }) {
    if (finished) return PidStepResult.stop;
    if (!running || psi == null || rate == null || rawHeading == null) {
      phase = PidLearningPhase.waiting;
      return PidStepResult.stop;
    }
    if (phase == PidLearningPhase.waiting) _go(PidLearningPhase.fwdSettle, t);
    final el = t - _t0;

    switch (phase) {
      // --- Stage 1: one brief forward drive until obvious veer ---
      case PidLearningPhase.fwdSettle:
        if (el >= _settleTime) {
          _psi0 = psi;
          _cmdHist.clear();
          _fpp = 0;
          _fpr = 0;
          _go(PidLearningPhase.fwdDrive, t);
        }
        return PidStepResult.stop;

      case PidLearningPhase.fwdDrive:
        final mp = base[BotConfig.minPower];
        final p = math.min(_fwdMax, mp + _fwdRate * el);
        _cmdHist.add((t, p));
        final pl = _lagged(t);
        if (pl > mp + 0.05) {
          _fpp += pl * pl;
          _fpr += pl * rate;
        }
        if ((psi - _psi0).abs() >= _fwdVeerLimit || p >= _fwdMax || el >= _fwdMaxTime) {
          _go(PidLearningPhase.fwdCoast, t);
        }
        final c = base.motorMap.apply(p, p);
        return PidStepResult(directChannels: c);

      case PidLearningPhase.fwdCoast:
        if (el >= _coastTime) {
          _evaluateTrims();
          return _beginTrial(t, psi, rawHeading);
        }
        return PidStepResult.stop;

      // --- Stage 2: in-place sharp turns, ramping up until oscillation ---
      case PidLearningPhase.pidApply:
        if (el >= _applyWait) {
          _trialStart(t, psi, rawHeading);
          return PidStepResult(targetHeadingImu: _targetImu);
        }
        return PidStepResult.stop;

      case PidLearningPhase.pidTurn:
        if (!_trialActive) return PidStepResult.stop;
        final err = _targetPsi - psi;
        final ae = err.abs();
        final ar = rate.abs();

        final past = -_dir * err;
        if (past > _overshoot) _overshoot = past;

        if (ae < 20.0) _enteredNear = true;
        if (_enteredNear && ae > 1.5) {
          final sgn = err > 0 ? 1 : -1;
          if (_lastErrSign != 0 && sgn != _lastErrSign) _oscillations++;
          _lastErrSign = sgn;
        }

        if (ae <= _settleBand && ar <= _settleRate) {
          _settledSince ??= t;
        } else if (ae > _settleBand + 1.5 || ar > _settleRate + 10.0) {
          _settledSince = null;
        }

        final settled = _settledSince != null && (t - _settledSince!) >= _settleHold;
        if (settled || el >= _trialTimeout) {
          return _finishTrial(t, psi, rawHeading, settled: settled);
        }
        return PidStepResult(targetHeadingImu: _targetImu);

      default:
        return PidStepResult.stop;
    }
  }

  void _evaluateTrims() {
    trimL = 1.0;
    trimR = 1.0;
    final kff = base[BotConfig.rateKff];
    final k = kff > 1e-4 ? (1.0 / kff).clamp(150.0, 1200.0) : 400.0;
    if (_fpp > 0) {
      final veer = _fpr / _fpp;
      final delta = (2 * veer / k).clamp(-0.45, 0.45);
      if (delta > 0.02) {
        trimL = 1.0 - delta;
      } else if (delta < -0.02) {
        trimR = 1.0 + delta;
      }
    }
    _trimmedBase = base
        .withValue(BotConfig.trimL, trimL)
        .withValue(BotConfig.trimR, trimR);
  }

  PidStepResult _beginTrial(double t, double psi, double rawHeading) {
    _curConfig = candidateConfig(_trimmedBase!, _scale);
    _trialActive = false;
    _go(PidLearningPhase.pidApply, t);
    return PidStepResult(directChannels: (a: 0.0, b: 0.0), applyConfig: _curConfig);
  }

  void _trialStart(double t, double psi, double rawHeading) {
    _dir = (trial % 2 == 0) ? 1 : -1;
    _targetPsi = psi + _dir * _stepDeg;
    _targetImu = wrap360(rawHeading + base.headingSign * _dir * _stepDeg);
    _overshoot = 0;
    _oscillations = 0;
    _lastErrSign = _dir;
    _enteredNear = false;
    _settledSince = null;
    _trialActive = true;
    _go(PidLearningPhase.pidTurn, t);
  }

  PidStepResult _finishTrial(double t, double psi, double rawHeading, {required bool settled}) {
    _trialActive = false;
    final settleTime = settled ? (_settledSince! - _t0) : _trialTimeout;
    final res = PidTrialResult(
      index: trial,
      scale: _scale,
      config: _curConfig!,
      settled: settled,
      settleTime: settleTime,
      overshootDeg: _overshoot,
      oscillations: _oscillations,
    );
    trials.add(res);
    trial++;

    if (res.clean) {
      _lastClean = res;
      // Stop if we reached max trials or the acceleration ceiling.
      if (trial >= maxTrials || _scale >= 3.5) {
        return _finishWith(_lastClean!);
      }
      // Ramp up acceleration & PID gains for the next in-place sharp turn.
      _scale = (_scale * 1.6).clamp(0.4, 3.5);
      return _beginTrial(t, psi, rawHeading);
    }

    // Oscillated, overshot, or didn't settle: stop immediately and keep the
    // last clean trial. If even the first trial wasn't clean, try one gentle fallback.
    if (_lastClean != null) {
      return _finishWith(_lastClean!);
    }
    if (_scale > 0.45 && trial < maxTrials) {
      _scale = 0.45;
      return _beginTrial(t, psi, rawHeading);
    }
    phase = PidLearningPhase.failed;
    return PidStepResult(directChannels: (a: 0.0, b: 0.0), applyConfig: _trimmedBase);
  }

  PidStepResult _finishWith(PidTrialResult winner) {
    bestTrial = winner;
    bestConfig = winner.config.withFlag(BotConfig.flagPidLearned, true);
    phase = PidLearningPhase.done;
    return PidStepResult(directChannels: (a: 0.0, b: 0.0), applyConfig: bestConfig);
  }
}
