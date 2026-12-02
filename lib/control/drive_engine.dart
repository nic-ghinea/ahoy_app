import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ble/robot_link.dart';
import '../core/angles.dart';
import '../core/settings.dart';
import '../sensors/phone_compass.dart';
import 'assist_core.dart';
import 'bot_config.dart';
import 'link_latency.dart';
import 'mixer.dart';
import 'motor_setup.dart';
import 'pid_learning.dart';

enum CompassState { off, noPhoneCompass, botNoMagnetometer, linked }

enum SensorStatus { noLink, noTelemetry, imuNotFound, imuStarting, imuStalled, ok }

/// Sends the driver's intent at 50 Hz and syncs the bot's flash config
/// (heading calibration + PIDS learning). No background learning while driving.
class DriveEngine extends ChangeNotifier {
  DriveEngine({
    required this.link,
    required this.settings,
    PhoneCompass? compass,
  }) : compass = compass ?? PhoneCompass() {
    _core.mode = settings.mode;
    settings.addListener(_syncCompass);
    _syncCompass();
    link.addListener(_onLink);
    _telSub = link.telemetry.listen(_onTelemetry);
    _cfgSub = link.config.listen(_onConfig);
    _timer = Timer.periodic(const Duration(milliseconds: 20), (_) => _tick());
    if (link.connected) _onLink();
  }

  final RobotLink link;
  final DriveSettings settings;
  final PhoneCompass compass;

  final AssistCore _core = AssistCore();

  /// Live BLE round-trip measurement.
  final LinkLatency latency = LinkLatency();
  final Stopwatch _clock = Stopwatch()..start();
  double get _now => _clock.elapsedMicroseconds / 1e6;

  late final Timer _timer;
  late final StreamSubscription<Telemetry> _telSub;
  late final StreamSubscription<List<int>> _cfgSub;

  /// Driver inputs (written by the UI).
  final DriveInputs input = DriveInputs();
  bool flip = false;

  /// Calibrated bot heading for display (null = no sensor).
  final ValueNotifier<double?> heading = ValueNotifier(null);

  BotConfig? _botConfig;
  bool _calibrating = false;
  AssistMode _modeBeforeCal = AssistMode.disarmed;
  double _lastNotify = 0;
  bool _lastSensorOk = false;
  bool _botMagnetic = false; // bot IMU in RV mode (magnetometer on)
  CompassState _lastCompass = CompassState.off;
  Telemetry? _lastTel;
  double _lastTelAt = -1e9;
  SensorStatus _lastStatus = SensorStatus.noLink;
  bool _wasConnected = false;

  // --- heading calibration (single turn-right) ---
  MotorTest? _motorTest;
  MotorTestPhase? _lastMotorPhase;
  bool motorTestRunning = false;

  // --- PIDS learning (straight veer + closed-loop turn tests) ---
  PidLearning? _pidLearning;
  PidLearningPhase? _lastPidPhase;
  int _lastPidTrial = -1;
  BotConfig? _configBeforePid;
  bool pidLearningRunning = false;

  double _psiUnwrapped = 0;
  double? _rawPrevForUnwrap;

  // --- state for the UI ---------------------------------------------------

  AssistMode get mode => _calibrating ? _modeBeforeCal : _core.mode;
  bool get sensorOk => _core.sensorFresh(_now);
  bool get calibrating => _calibrating;

  /// Bot's flash config (null until read from the bot on connect).
  BotConfig? get botConfig => _botConfig;

  /// Heading calibration stored in bot flash (motor + IMU + mount offset).
  bool get headingCalibrated => _botConfig?.headingCalibrated ?? false;

  /// PIDS learning stored in bot flash (trims + stability gains).
  bool get pidLearned => _botConfig?.pidLearned ?? false;

  bool get reverseDrive => _botConfig?.reverseDrive ?? false;

  MotorTest? get motorTest => _motorTest;
  PidLearning? get pidLearning => _pidLearning;

  SensorStatus get sensorStatus {
    if (!link.connected) return SensorStatus.noLink;
    final t = _lastTel;
    if (t == null || _now - _lastTelAt > 1.0) return SensorStatus.noTelemetry;
    if (!t.imuReady) return SensorStatus.imuNotFound;
    if (!t.hasSample) return SensorStatus.imuStarting;
    if (t.stalled || !sensorOk) return SensorStatus.imuStalled;
    return SensorStatus.ok;
  }

  String? get sensorProblem {
    final resets = _lastTel?.resets ?? 0;
    return switch (sensorStatus) {
      SensorStatus.ok => null,
      SensorStatus.noLink => 'NOT CONNECTED',
      SensorStatus.noTelemetry => 'NO TELEMETRY FROM BOT',
      SensorStatus.imuNotFound => 'BOT IMU NOT FOUND',
      SensorStatus.imuStarting => 'BOT IMU STARTING',
      SensorStatus.imuStalled => resets > 0 ? 'BOT IMU STALLED · $resets RESETS' : 'BOT IMU STALLED',
    };
  }

  /// Why STABILITY / TARE would send zero power right now (null = it drives).
  String? get assistBlocked {
    if (!link.connected || mode == AssistMode.disarmed) return null;
    if (_botConfig == null) return 'NO CONFIG FROM BOT — assist off';
    if (!headingCalibrated) return 'HEADING NOT CALIBRATED — assist off';
    return null;
  }

  CompassState get compassState {
    if (!settings.useCompass) return CompassState.off;
    if (!compass.available || !compass.fresh) return CompassState.noPhoneCompass;
    if (!_botMagnetic) return CompassState.botNoMagnetometer;
    return CompassState.linked;
  }

  /// The bot's IMU (BNO085, ENU frame) reports heading = -yaw_ENU, i.e. the
  /// compass heading of its x axis minus 90 deg. Add it back, plus the mount.
  static const _imuToCompass = 90.0;

  /// Heading offset (deg, -180..180) stored in the bot's flash.
  double get headingOffset => wrap180(_botConfig?[BotConfig.mountOffset] ?? 0);
  set headingOffset(double v) {
    final c = _botConfig;
    if (c == null) return;
    _botConfig = c.withValue(BotConfig.mountOffset, wrap180(v));
    final phone = compassState == CompassState.linked ? compass.heading.value : null;
    _core.setHeadingOffset(_imuToCompass * _core.headingSign + headingOffset - (phone ?? 0));
    heading.value = _core.headingAt(_now);
    notifyListeners();
  }

  /// Writes the current heading offset to the bot's flash.
  void commitHeadingOffset() {
    final c = _botConfig;
    if (c == null || !link.connected) return;
    editConfig(c);
  }

  void setMode(AssistMode m) {
    if (_calibrating) {
      _modeBeforeCal = m;
    } else {
      _core.mode = m;
    }
    input.knobHeading = null;
    input.knobThrottle = 0;
    settings.update((s) => s.mode = m);
    notifyListeners();
  }

  // --- bot config -----------------------------------------------------------

  /// Edits the bot's config. [commit]: write to the bot's flash (sliders commit
  /// on release).
  void editConfig(BotConfig c, {bool commit = true}) {
    _botConfig = c;
    if (_core.headingSign != c.headingSign) {
      _core.headingSign = c.headingSign;
      _rawPrevForUnwrap = null;
    }
    if (commit) link.writeConfig(c.encode());
    notifyListeners();
  }

  set reverseDrive(bool v) {
    final c = _botConfig;
    if (c == null || c.reverseDrive == v) return;
    editConfig(c.withReversedDrive());
  }

  void _onConfig(List<int> bytes) {
    final c = BotConfig.decode(bytes);
    if (c == null) return;
    _botConfig = c;
    if (_core.headingSign != c.headingSign) {
      _core.headingSign = c.headingSign;
      _rawPrevForUnwrap = null;
    }
    notifyListeners();
  }

  // --- heading calibration --------------------------------------------------

  void beginCalibration() {
    if (_calibrating) return;
    _calibrating = true;
    _modeBeforeCal = _core.mode;
    _core.mode = AssistMode.disarmed;
    notifyListeners();
  }

  void endCalibration() {
    if (!_calibrating) return;
    _calibrating = false;
    _motorTest = null;
    motorTestRunning = false;
    _core.mode = _modeBeforeCal;
    notifyListeners();
  }

  /// Starts the heading calibration programme. Call after [beginCalibration].
  void beginMotorTest() {
    _motorTest = MotorTest();
    _lastMotorPhase = null;
    motorTestRunning = false;
    notifyListeners();
  }

  void retryMotorTest() {
    motorTestRunning = false;
    _motorTest?.retry();
    notifyListeners();
  }

  /// "Turn right": run the single right-turn test until it asks its question.
  void startMotorTest() {
    if (_motorTest == null || !sensorOk) return;
    motorTestRunning = true;
    notifyListeners();
  }

  void stopMotorTest() {
    motorTestRunning = false;
    notifyListeners();
  }

  /// After the single turn-right test. Selects the IMU axis that changed the
  /// most first, then sets installation mode for both the motors (normal vs
  /// swapped) and the IMU sign (upright vs mirrored) and stores it in flash.
  void answerTurn({required bool turnedRight}) {
    final mt = _motorTest, c = _botConfig;
    if (mt == null || c == null || mt.phase != MotorTestPhase.askTurn) return;

    // 1. Select IMU axis that changed the most.
    final axis = mt.detectedAxis;

    // 2. Motor installation mode: test commanded (a = +p, b = -p).
    final map = MotorMap.fromSigns(turnedRight ? 1 : -1, turnedRight ? -1 : 1);

    // 3. IMU sign: mt.dYaw is raw integrated rotation on [axis] (-gyro*RAD2DEG).
    // Physical CW = +1, CCW = -1. If raw sign disagrees, axis points down (yawNeg).
    final physDir = turnedRight ? 1 : -1;
    final rawDir = mt.dYaw >= 0 ? 1 : -1;
    final yawNeg = physDir != rawDir;

    var nc = c
        .withValue(BotConfig.imuAxis, axis.toDouble())
        .withValue(BotConfig.minPower, mt.minPower)
        .withFlag(BotConfig.flagSwap, map.swap)
        .withFlag(BotConfig.flagInvA, map.invA)
        .withFlag(BotConfig.flagInvB, map.invB)
        .withFlag(BotConfig.flagYawNeg, yawNeg)
        .withFlag(BotConfig.flagHeadingCal, true);
    editConfig(nc);

    _motorTest = null;
    motorTestRunning = false;
    notifyListeners();
  }

  // --- PIDS learning --------------------------------------------------------

  void beginPidLearning() {
    if (_calibrating || _botConfig == null) return;
    _calibrating = true;
    _modeBeforeCal = _core.mode;
    _core.mode = AssistMode.disarmed;
    _configBeforePid = _botConfig;
    _pidLearning = PidLearning(_botConfig!);
    _lastPidPhase = null;
    _lastPidTrial = -1;
    pidLearningRunning = false;
    notifyListeners();
  }

  void startPidLearning() {
    if (_pidLearning == null || !sensorOk || !headingCalibrated) return;
    pidLearningRunning = true;
    notifyListeners();
  }

  void stopPidLearning() {
    pidLearningRunning = false;
    notifyListeners();
  }

  void retryPidLearning() {
    pidLearningRunning = false;
    if (_configBeforePid != null) {
      _pidLearning = PidLearning(_configBeforePid!);
      _lastPidPhase = null;
      _lastPidTrial = -1;
    }
    notifyListeners();
  }

  void endPidLearning() {
    if (!_calibrating) return;
    final pl = _pidLearning;
    // If cancelled before finishing, restore the bot's previous flash config.
    if (pl != null && pl.phase != PidLearningPhase.done && _configBeforePid != null && link.connected) {
      editConfig(_configBeforePid!);
    }
    _calibrating = false;
    _pidLearning = null;
    _configBeforePid = null;
    pidLearningRunning = false;
    _core.mode = _modeBeforeCal;
    notifyListeners();
  }

  // --- plumbing -------------------------------------------------------------

  void _onLink() {
    if (link.connected != _wasConnected) {
      _wasConnected = link.connected;
      if (!link.connected) {
        _botConfig = null;
        _lastTel = null;
        _lastTelAt = -1e9;
        _core.halt();
        heading.value = null;
      }
    }
    notifyListeners();
  }

  void _syncCompass() {
    if (settings.useCompass) {
      compass.start();
    } else {
      compass.stop();
    }
  }

  void _onTelemetry(Telemetry t) {
    _lastTel = t;
    _lastTelAt = _now;
    if (t.valid) {
      _botMagnetic = !t.gameRv;
      final raw = _core.headingSign * t.heading;
      final prev = _rawPrevForUnwrap;
      if (prev != null) _psiUnwrapped += wrap180(raw - prev);
      _rawPrevForUnwrap = raw;
    } else {
      _rawPrevForUnwrap = null;
    }
    final now = _now;
    latency.onEcho(seq: t.echoSeq, holdS: t.holdS, t: now);
    _core.onTelemetry(
      rawHeading: t.heading,
      valid: t.valid,
      t: now,
      stampMs: t.stampMs,
      sampleAge: t.sampleAgeS,
      downlink: latency.downlinkMin,
      rateImu: t.rateDps,
    );
  }

  void _tick() {
    final t = _now;

    // Heading frame: the bot's compass heading, seen from the phone
    // (up = where the phone points). No phone compass: north is up.
    final cs = compassState;
    final phone = cs == CompassState.linked ? compass.heading.value : null;
    _core.setHeadingOffset(_imuToCompass * _core.headingSign + headingOffset - (phone ?? 0));
    heading.value = _core.headingAt(t);

    if (link.connected) _send(t);

    // Throttled UI status updates.
    final ok = sensorOk;
    final st = sensorStatus;
    if (t - _lastNotify > 0.25 && (ok != _lastSensorOk || cs != _lastCompass || st != _lastStatus)) {
      _lastNotify = t;
      _lastSensorOk = ok;
      _lastCompass = cs;
      _lastStatus = st;
      notifyListeners();
    }
  }

  void _send(double t) {
    final cfg = _botConfig ?? BotConfig.defaults();
    final servo = (flip && !_calibrating) ? settings.flipFire : settings.flipRest;
    List<int> pkt;

    final mt = _motorTest;
    final pl = _pidLearning;
    if (_calibrating && mt != null) {
      // Installation calibration drives the channels directly and watches all 3 gyro axes.
      final tel = sensorOk ? _lastTel : null;
      final c = mt.step(
        t,
        gx: tel?.gxDps,
        gy: tel?.gyDps,
        gz: tel?.gzDps,
        running: motorTestRunning,
      );
      pkt = _direct(c.a, c.b, servo);
      if (mt.awaitingAnswer || mt.phase == MotorTestPhase.failed) motorTestRunning = false;
      if (mt.phase != _lastMotorPhase) {
        _lastMotorPhase = mt.phase;
        notifyListeners();
      }
    } else if (_calibrating && pl != null) {
      // PIDS learning: Stage 1 straight drive (DIRECT) + Stage 2 closed-loop turns (HEADING).
      final res = pl.step(
        t,
        sensorOk ? _psiUnwrapped : null,
        sensorOk ? _core.yawRate : null,
        sensorOk ? _core.rawHeading : null,
        running: pidLearningRunning,
      );
      if (res.applyConfig != null) {
        editConfig(res.applyConfig!);
      }
      if (res.targetHeadingImu != null) {
        pkt = _assist(0x03, 0, 0, res.targetHeadingImu!, servo);
      } else {
        final dc = res.directChannels ?? (a: 0.0, b: 0.0);
        pkt = _direct(dc.a, dc.b, servo);
      }
      if (pl.finished) pidLearningRunning = false;
      if (pl.phase != _lastPidPhase || pl.trial != _lastPidTrial) {
        _lastPidPhase = pl.phase;
        _lastPidTrial = pl.trial;
        notifyListeners();
      }
    } else if (_calibrating) {
      pkt = _direct(0, 0, servo);
    } else {
      final coreCfg = CoreConfig(
        maxSpeed: settings.maxSpeed,
        turnSpeed: settings.turnSpeed,
        expo: settings.expo,
        pivot: cfg.flag(BotConfig.flagPivot),
      );
      var cmd = _core.command(input: input, cfg: coreCfg, maxRate: cfg[BotConfig.maxRate]);
      // Assist needs the bot's config and heading calibration.
      if (cmd is! DirectCommand && (_botConfig == null || !headingCalibrated)) {
        cmd = const DirectCommand(Wheels.zero);
      }
      pkt = switch (cmd) {
        DirectCommand(:final wheels) => _directWheels(wheels, cfg, servo),
        RateCommand(:final throttle, :final rate) => _assist(0x02, throttle, rate, 0, servo),
        HeadingCommand(:final throttle, :final headingImu) => _assist(0x03, throttle, 0, headingImu, servo),
      };
    }
    final seq = latency.nextSeq();
    if (link.send([...pkt, seq])) latency.sent(seq, t);
  }

  /// Logical wheels → channels with the bot's min power / trims / map.
  List<int> _directWheels(Wheels w, BotConfig c, int servo) {
    final mp = c[BotConfig.minPower];
    final l = applyMinPower(w.left, mp) * c[BotConfig.trimL];
    final r = applyMinPower(w.right, mp) * c[BotConfig.trimR];
    final m = c.motorMap.apply(l, r);
    return _direct(m.a, m.b, servo);
  }

  /// DIRECT: [0x01, dirA, pwmA, dirB, pwmB, servoHi, servoLo] (+ seq).
  List<int> _direct(double a, double b, int servo) {
    int dir(double v) => v >= 0 ? 0 : 1;
    int pwm(double v) => (v.abs() * 255).round().clamp(0, 255);
    return [0x01, dir(a), pwm(a), dir(b), pwm(b), (servo >> 8) & 0xFF, servo & 0xFF];
  }

  /// RATE / HEADING: [mode, thr, rateHi, rateLo, hdgHi, hdgLo, servoHi, servoLo] (+ seq).
  List<int> _assist(int mode, double throttle, double rate, double headingImu, int servo) {
    final thr = (throttle.clamp(-1.0, 1.0) * 127).round() & 0xFF;
    final r = rate.round().clamp(-32767, 32767) & 0xFFFF;
    final h = (wrap360(headingImu) * 10).round() % 3600;
    return [mode, thr, r >> 8, r & 0xFF, h >> 8, h & 0xFF, (servo >> 8) & 0xFF, servo & 0xFF];
  }

  @override
  void dispose() {
    _timer.cancel();
    _telSub.cancel();
    _cfgSub.cancel();
    link.removeListener(_onLink);
    settings.removeListener(_syncCompass);
    compass.dispose();
    heading.dispose();
    super.dispose();
  }
}
