import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:robot_controller/ble/robot_link.dart';
import 'package:robot_controller/control/assist_core.dart';
import 'package:robot_controller/control/bot_config.dart';
import 'package:robot_controller/control/link_latency.dart';
import 'package:robot_controller/control/mixer.dart';
import 'package:robot_controller/control/motor_setup.dart';
import 'package:robot_controller/control/pid_learning.dart';
import 'package:robot_controller/core/angles.dart';

typedef Wiring = ({bool swap, bool invL, bool invR});
const identity = (swap: false, invL: false, invR: false);

/// Physical wheels from channel commands.
({double left, double right}) wire(Wiring hw, double a, double b) {
  final l = (hw.swap ? b : a) * (hw.invL ? -1 : 1);
  final r = (hw.swap ? a : b) * (hw.invR ? -1 : 1);
  return (left: l, right: r);
}

/// Simulated bot running DIRECT or closed-loop HEADING commands (mirroring
/// firmware MC/Bot/stability.c), reporting 50 Hz telemetry.
class SimBot {
  SimBot({
    this.rateAtFull = 450,
    this.tau = 0.10,
    this.friction = 0.08,
    this.imuAxis = 0, // 0 = Z, 1 = X, 2 = Y vertical
    this.imuSign = 1,
    this.wiring = identity,
    this.gainL = 1,
    this.gainR = 1,
    BotConfig? config,
    int seed = 1,
  })  : config = config ?? BotConfig.defaults(),
        rnd = math.Random(seed);

  final double rateAtFull, tau, friction, imuSign, gainL, gainR;
  final int imuAxis;
  final Wiring wiring;
  final math.Random rnd;
  BotConfig config;
  static const cmdDelay = 0.013;

  double heading = 0, rate = 0, t = 0;
  // Queued commands: (arriveAt, mode, a, b, headingImu, seq)
  final _cmds = Queue<(double, int, double, double, double, int)>();
  int _mode = 1; // 1 = DIRECT, 3 = HEADING
  double _a = 0, _b = 0, _targetImu = 0;
  int _rxSeq = 0;
  double _rxAt = 0;
  double _nextSample = 0.02, _lastDeliver = 0;
  final _pending = Queue<(double, Telemetry)>();

  // Stability controller state (mirror of stab_ctrl_t).
  double _rateRef = 0, _integ = 0;
  bool _onTarget = false;

  void commandDirect(double a, double b, int seq) => _cmds.add((t + cmdDelay, 1, a, b, 0, seq));
  void commandHeading(double headingImu, int seq) => _cmds.add((t + cmdDelay, 3, 0, 0, headingImu, seq));

  void applyConfig(BotConfig c) {
    config = c;
    _rateRef = 0;
    _integ = 0;
    _onTarget = false;
  }

  List<Telemetry> step() {
    const dt = 0.001;
    while (_cmds.isNotEmpty && _cmds.first.$1 <= t) {
      final c = _cmds.removeFirst();
      _mode = c.$2;
      _a = c.$3;
      _b = c.$4;
      _targetImu = c.$5;
      _rxSeq = c.$6;
      _rxAt = t;
    }

    double chA = _a, chB = _b;
    if (_mode == 3) {
      final ys = config.headingSign;
      final h = ys * (imuSign * heading);
      final r = ys * (imuSign * rate);
      final e = wrap180(ys * _targetImu - h);
      final ae = e.abs();
      double rateCmd = 0;
      if (_onTarget) {
        if (ae >= config[BotConfig.deadband]) {
          _onTarget = false;
          rateCmd = e.sign *
              math.min(config[BotConfig.maxRate],
                  math.min(config[BotConfig.headKp] * ae, math.sqrt(2 * config[BotConfig.brakeDecel] * ae)));
        }
      } else if (ae < 0.5) {
        _onTarget = true;
      } else {
        rateCmd = e.sign *
            math.min(config[BotConfig.maxRate],
                math.min(config[BotConfig.headKp] * ae, math.sqrt(2 * config[BotConfig.brakeDecel] * ae)));
      }
      final step = config[BotConfig.rateAccel] * dt;
      final speedingUp = rateCmd.abs() > _rateRef.abs() && (_rateRef == 0 || rateCmd.sign == _rateRef.sign);
      final s = speedingUp ? step : 2 * step;
      _rateRef += (rateCmd - _rateRef).clamp(-s, s);

      final er = _rateRef - r;
      var u = config[BotConfig.rateKff] * _rateRef +
          config[BotConfig.rateKp] * er +
          config[BotConfig.rateKi] * _integ;
      if (_rateRef.abs() > 1) u += _rateRef.sign * config[BotConfig.friction];
      final sat = u.abs() >= 1;
      if (_rateRef.abs() < 1 && er.abs() < 10) {
        _integ *= 0.98;
      } else if (!sat) {
        _integ += er * dt;
      }
      if (config[BotConfig.rateKi] > 1e-6) {
        final lim = 0.3 / config[BotConfig.rateKi];
        _integ = _integ.clamp(-lim, lim);
      }
      u = u.clamp(-1.0, 1.0);
      final w = mix(0, u, pivot: false);
      final mp = config[BotConfig.minPower];
      final l = applyMinPower(w.left, mp) * config[BotConfig.trimL];
      final rr = applyMinPower(w.right, mp) * config[BotConfig.trimR];
      final ch = config.motorMap.apply(l, rr);
      chA = ch.a;
      chB = ch.b;
    } else {
      _rateRef = 0;
      _integ = 0;
      _onTarget = false;
    }

    final w = wire(wiring, chA, chB);
    final l = w.left * gainL, r = w.right * gainR;
    final u = (l - r) / 2;
    final fwd = (l + r) / 2;
    final fr = friction * (1 - fwd.abs() / 0.3).clamp(0.0, 1.0);
    final eff = u.abs() <= fr ? 0.0 : u.sign * (u.abs() - fr) / (1 - friction);
    rate += (rateAtFull * eff - rate) / tau * dt;
    heading = wrap360(heading + rate * dt);
    t += dt;

    if (t >= _nextSample) {
      _nextSample += 0.02;
      final q = wrap360((imuSign * heading * 10).roundToDouble() / 10);
      final axisRate = imuSign * rate + (rnd.nextDouble() - 0.5);
      final noise1 = (rnd.nextDouble() - 0.5) * 2.0;
      final noise2 = (rnd.nextDouble() - 0.5) * 2.0;
      final tel = Telemetry(
        heading: q,
        pitch: 0,
        roll: 0,
        imuReady: true,
        hasSample: true,
        gameRv: false,
        stalled: false,
        accuracy: 3,
        resets: 0,
        stampMs: (t * 1000).floor() & 0xFFFF,
        echoSeq: _rxSeq,
        holdS: t - _rxAt,
        sampleAgeS: 0.0004,
        rateDps: axisRate,
        gxDps: imuAxis == 1 ? axisRate : noise1,
        gyDps: imuAxis == 2 ? axisRate : noise2,
        gzDps: imuAxis == 0 ? axisRate : noise1,
        turn: 0,
      );
      _lastDeliver = math.max(_lastDeliver, t + 0.008 + rnd.nextDouble() * 0.03);
      _pending.add((_lastDeliver, tel));
    }
    final out = <Telemetry>[];
    while (_pending.isNotEmpty && _pending.first.$1 <= t) {
      out.add(_pending.removeFirst().$2);
    }
    return out;
  }
}

/// Drives the real AssistCore + LinkLatency like DriveEngine does (DIRECT).
class Rig {
  Rig(this.bot);
  final SimBot bot;
  final core = AssistCore();
  final lat = LinkLatency();

  void run(double seconds, BotCommand Function(double t) commandFor) {
    final end = bot.t + seconds;
    var next = bot.t;
    while (bot.t < end) {
      for (final tel in bot.step()) {
        lat.onEcho(seq: tel.echoSeq, holdS: tel.holdS, t: bot.t);
        core.onTelemetry(
          rawHeading: tel.heading,
          valid: tel.valid,
          t: bot.t,
          stampMs: tel.stampMs,
          sampleAge: tel.sampleAgeS,
          downlink: lat.downlinkMin,
          rateImu: tel.rateDps,
        );
      }
      if (bot.t >= next) {
        next += 0.02;
        final cmd = commandFor(bot.t);
        final w = cmd is DirectCommand ? cmd.wheels : Wheels.zero;
        final seq = lat.nextSeq();
        lat.sent(seq, bot.t);
        bot.commandDirect(w.left, w.right, seq);
      }
    }
  }

  void excite(double seconds, {int seed = 7}) {
    final rnd = math.Random(seed);
    final input = DriveInputs();
    core.mode = AssistMode.disarmed;
    var change = 0.0;
    run(seconds, (t) {
      if (t >= change) {
        change = t + 0.15 + rnd.nextDouble() * 0.4;
        input.steer = rnd.nextDouble() * 2 - 1;
      }
      return core.command(input: input, cfg: const CoreConfig(pivot: false, expo: 0), maxRate: 360);
    });
  }
}

void main() {
  group('protocol', () {
    test('parses the firmware telemetry packet', () {
      final p = [
        0xAB, 0xD2, 0x04, 0xD2, 0xFF, 0xF1, 0x00, 0x14, 0x1B, 0x03, 0x12, 0x34, 0x02, //
        0x07, 0x00, 0x0F, 0x00, 0x03, 0xFF, 0x85, 0xC1,
        0x00, 0x64, 0xFF, 0x9C, 0x01, 0x2C, // gx=+10.0, gy=-10.0, gz=+30.0
        0,
      ];
      for (var i = 0; i < 27; i++) {
        p[27] ^= p[i];
      }
      final t = Telemetry.parse(p)!;
      expect(t.heading, closeTo(123.4, 1e-9));
      expect(t.pitch, closeTo(-1.5, 1e-9));
      expect(t.roll, closeTo(2.0, 1e-9));
      expect(t.valid, isTrue);
      expect(t.stalled, isTrue);
      expect(t.assist, isTrue);
      expect(t.sharp, isFalse);
      expect(t.stampMs, 0x1234);
      expect(t.resets, 2);
      expect(t.echoSeq, 7);
      expect(t.holdS, closeTo(0.0015, 1e-9));
      expect(t.sampleAgeS, closeTo(0.0003, 1e-9));
      expect(t.rateDps, closeTo(-12.3, 1e-9));
      expect(t.gxDps, closeTo(10.0, 1e-9));
      expect(t.gyDps, closeTo(-10.0, 1e-9));
      expect(t.gzDps, closeTo(30.0, 1e-9));
      expect(Telemetry.parse([...p.take(27), p[27] ^ 1]), isNull, reason: 'bad checksum');
    });

    test('config round-trips 16 params (including mount offset, imu axis, and cal/pid flags)', () {
      final c = BotConfig.defaults()
          .withValue(BotConfig.maxRate, 420)
          .withValue(BotConfig.mountOffset, -45)
          .withValue(BotConfig.imuAxis, 2)
          .withFlag(BotConfig.flagSwap, true)
          .withFlag(BotConfig.flagHeadingCal, true)
          .withFlag(BotConfig.flagPidLearned, true);
      final bytes = c.encode();
      expect(bytes.length, 67);
      expect(bytes[0], 0xC1);
      expect(bytes[2], 16);
      final back = BotConfig.decode(bytes)!;
      expect(back, c);
      expect(back[BotConfig.maxRate], closeTo(420, 1e-3));
      expect(back[BotConfig.mountOffset], closeTo(-45, 1e-3));
      expect(back.imuAxisIndex, 2);
      expect(back.imuAxisLabel, 'Y');
      expect(back.headingCalibrated, isTrue);
      expect(back.pidLearned, isTrue);
      final bad = [...bytes];
      bad[3 + 4 * BotConfig.trimL + 3] = 0x40; // trimL ≈ 2.x
      expect(BotConfig.decode(bad), isNull);
    });

    test('withReversedDrive flips forward while keeping turning unchanged', () {
      final c = BotConfig.defaults().withFlag(BotConfig.flagSwap, true);
      final rev = c.withReversedDrive();
      final t1 = c.motorMap.apply(1, -1), t2 = rev.motorMap.apply(1, -1);
      final f1 = c.motorMap.apply(1, 1), f2 = rev.motorMap.apply(1, 1);
      expect(t2.a, t1.a);
      expect(t2.b, t1.b);
      expect(f2.a, -f1.a);
      expect(f2.b, -f1.b);
    });

    test('measures round-trip latency from command echoes', () {
      final rig = Rig(SimBot(seed: 2));
      rig.excite(5);
      expect(rig.lat.rttMin!, closeTo(0.021, 0.004));
      expect(rig.lat.rttAvg!, inInclusiveRange(0.021, 0.045));
    });
  });

  group('commands', () {
    Rig settled() {
      final rig = Rig(SimBot(seed: 3));
      rig.excite(2);
      return rig;
    }

    test('STABILITY sends throttle and a turn rate', () {
      final rig = settled();
      rig.core.mode = AssistMode.stability;
      final input = DriveInputs()
        ..throttle = 1
        ..steer = -1;
      final c = rig.core.command(input: input, cfg: const CoreConfig(expo: 0, maxSpeed: 0.8), maxRate: 400) as RateCommand;
      expect(c.throttle, closeTo(0.8, 1e-9));
      expect(c.rate, closeTo(-400, 1e-9));
    });

    test('TARE: knob aims in the phone frame; a released hold is world-fixed', () {
      final rig = settled();
      final core = rig.core;
      core.mode = AssistMode.tare;
      const cfg = CoreConfig();
      final input = DriveInputs();

      var c = core.command(input: input, cfg: cfg, maxRate: 360) as HeadingCommand;
      expect(c.headingImu, closeTo(core.rawHeading!, 1e-9));
      expect(c.throttle, 0);

      core.setHeadingOffset(30);
      input
        ..knobHeading = 0
        ..knobThrottle = 0.5;
      c = core.command(input: input, cfg: cfg, maxRate: 360) as HeadingCommand;
      expect(c.headingImu, closeTo(wrap360(-30), 1e-9));
      expect(c.throttle, closeTo(0.5, 1e-9));

      input
        ..knobHeading = null
        ..knobThrottle = 0;
      core.setHeadingOffset(70);
      c = core.command(input: input, cfg: cfg, maxRate: 360) as HeadingCommand;
      expect(c.headingImu, closeTo(wrap360(-30), 1e-9));

      input.knobHeading = 0;
      c = core.command(input: input, cfg: cfg, maxRate: 360) as HeadingCommand;
      expect(c.headingImu, closeTo(wrap360(-70), 1e-9));
    });

    test('mirrored IMU: screen ↔ IMU conversion stays consistent', () {
      final core = AssistCore()
        ..headingSign = -1
        ..headingOffset = 20;
      for (final s in [0.0, 45.0, 200.0]) {
        expect(core.toScreen(core.toImu(s)), closeTo(s, 1e-9));
      }
    });
  });

  group('heading calibration (motor + IMU)', () {
    final wirings = <Wiring>[
      for (final swap in [false, true])
        for (final invL in [false, true])
          for (final invR in [false, true]) (swap: swap, invL: invL, invR: invR),
    ];

    test('map: turning is always right; one of the two forward choices is right', () {
      for (final hw in wirings) {
        final ta = wire(hw, 1, 0), tb = wire(hw, 0, 1);
        final sA = (ta.left - ta.right) > 0 ? 1 : -1;
        final sB = (tb.left - tb.right) > 0 ? 1 : -1;
        var forwardOk = 0;
        for (final rev in [false, true]) {
          final m = MotorMap.fromSigns(sA, sB, reverse: rev);
          final turn = m.apply(1, -1), fwd = m.apply(1, 1);
          final pt = wire(hw, turn.a, turn.b), pf = wire(hw, fwd.a, fwd.b);
          expect(pt.left - pt.right, greaterThan(0), reason: '$hw rev=$rev turns right');
          if (pf.left > 0 && pf.right > 0) forwardOk++;
        }
        expect(forwardOk, 1, reason: '$hw');
      }
    });

    ({MotorTest mt, int sA, int sB, int axis, double headingSign, int turnPhases}) runCalibration(SimBot bot) {
      final mt = MotorTest();
      Telemetry? lastTel;
      double? turnStart;
      var physTurn = 0.0;
      var next = 0.0;
      var turnPhases = 0;
      MotorTestPhase? prevPhase;

      while (bot.t < 10) {
        for (final tel in bot.step()) {
          lastTel = tel;
        }
        if (bot.t < next) continue;
        next += 0.02;

        if (mt.phase == MotorTestPhase.askTurn || mt.phase == MotorTestPhase.failed) break;

        final c = mt.step(
          bot.t,
          gx: lastTel?.gxDps,
          gy: lastTel?.gyDps,
          gz: lastTel?.gzDps,
          running: true,
        );
        if (mt.phase == MotorTestPhase.turn) {
          if (prevPhase != MotorTestPhase.turn) turnPhases++;
          turnStart ??= bot.heading;
          physTurn = wrap180(bot.heading - turnStart);
        }
        prevPhase = mt.phase;
        bot.commandDirect(c.a, c.b, 0);
      }

      final turnedRight = physTurn > 0;
      final sA = turnedRight ? 1 : -1;
      final sB = turnedRight ? -1 : 1;
      final physDir = turnedRight ? 1 : -1;
      final rawDir = mt.dYaw >= 0 ? 1 : -1;
      final sign = physDir == rawDir ? 1.0 : -1.0;
      return (mt: mt, sA: sA, sB: sB, axis: mt.detectedAxis, headingSign: sign, turnPhases: turnPhases);
    }

    test('turns right once, detects dominant IMU axis (Z/X/Y), and sets motor + IMU sign', () {
      var seed = 30;
      final turnWirings = <Wiring>[
        (swap: false, invL: false, invR: false),
        (swap: true, invL: false, invR: false),
        (swap: false, invL: true, invR: true),
        (swap: true, invL: true, invR: true),
      ];
      for (final hw in turnWirings) {
        for (final imuAxis in [0, 1, 2]) {
          for (final imuSign in [1.0, -1.0]) {
            final bot = SimBot(seed: seed++, imuAxis: imuAxis, imuSign: imuSign, wiring: hw);
            final r = runCalibration(bot);
            expect(r.mt.phase, MotorTestPhase.askTurn, reason: '$hw axis=$imuAxis imu=$imuSign');
            expect(r.turnPhases, 1, reason: 'only turns right once');
            expect(r.axis, imuAxis, reason: 'selects dominant IMU axis first');
            expect(r.headingSign, imuSign, reason: 'IMU sign matches true imuSign');
            final m = MotorMap.fromSigns(r.sA, r.sB);
            final turn = m.apply(1, -1);
            final pt = wire(hw, turn.a, turn.b);
            expect(pt.left - pt.right, greaterThan(0), reason: '$hw axis=$imuAxis imu=$imuSign steers right');
            expect(r.mt.minPower, inInclusiveRange(0.04, 0.14), reason: '$hw minPower ${r.mt.minPower}');
          }
        }
      }
    });

    test('stops the moment running becomes false', () {
      final mt = MotorTest();
      var t = 0.0;
      ({double a, double b}) c = (a: 0, b: 0);
      for (; t < 0.5; t += 0.02) {
        c = mt.step(t, gx: 0, gy: 0, gz: 0, running: true);
      }
      expect(c.a, greaterThan(0));
      expect(c.b, lessThan(0));
      c = mt.step(t, gx: 0, gy: 0, gz: 0, running: false);
      expect(c.a, 0);
      expect(c.b, 0);
      expect(mt.phase, MotorTestPhase.waiting);
    });
  });

  group('PIDS learning', () {
    PidLearning runPidLearning(SimBot bot) {
      final pl = PidLearning(bot.config);
      double unwrapped = 0;
      double? prev;
      double? lastRaw;
      double lastRate = 0;
      var next = 0.0;

      while (bot.t < 20 && !pl.finished) {
        for (final tel in bot.step()) {
          final sign = bot.config.headingSign;
          final signed = sign * tel.heading;
          if (prev != null) unwrapped += wrap180(signed - prev);
          prev = signed;
          lastRaw = tel.heading;
          lastRate = sign * tel.rateDps;
        }
        if (bot.t < next) continue;
        next += 0.02;

        final res = pl.step(bot.t, prev == null ? null : unwrapped, lastRate, lastRaw, running: true);
        if (res.applyConfig != null) bot.applyConfig(res.applyConfig!);
        if (res.targetHeadingImu != null) {
          bot.commandHeading(res.targetHeadingImu!, 0);
        } else {
          final dc = res.directChannels ?? (a: 0.0, b: 0.0);
          bot.commandDirect(dc.a, dc.b, 0);
        }
      }
      return pl;
    }

    test('drives straight to trim a weak wheel, then learns fastest stable PIDS across slow/nominal/fast bots', () {
      for (final (label, k, tau, imuSign) in [
        ('nominal', 450.0, 0.10, 1.0),
        ('fast', 850.0, 0.06, 1.0),
        ('slow', 220.0, 0.18, 1.0),
        ('mirrored', 450.0, 0.10, -1.0),
      ]) {
        final cfg = BotConfig.defaults()
            .withFlag(BotConfig.flagHeadingCal, true)
            .withFlag(BotConfig.flagYawNeg, imuSign < 0);
        final bot = SimBot(rateAtFull: k, tau: tau, imuSign: imuSign, gainL: 1.0, gainR: 0.85, config: cfg, seed: 11);
        final pl = runPidLearning(bot);

        expect(pl.phase, PidLearningPhase.done, reason: label);
        expect(bot.t, lessThan(label == 'slow' ? 9.5 : 6.0),
            reason: '$label PIDS learning stays brief (${bot.t.toStringAsFixed(2)}s)');
        expect(pl.trials.length, inInclusiveRange(1, PidLearning.maxTrials), reason: label);
        expect(pl.bestConfig, isNotNull, reason: label);
        expect(pl.bestConfig![BotConfig.maxRate], cfg[BotConfig.maxRate],
            reason: '$label keeps max turn speed fixed while ramping acceleration');
        expect(pl.bestConfig![BotConfig.deadband], 4.0,
            reason: '$label leaves turn deadzone (±4° default) untouched');
        expect(pl.bestConfig!.pidLearned, isTrue, reason: label);
        expect(pl.bestConfig!.headingCalibrated, isTrue, reason: label);
        expect(pl.trimR, 1.0, reason: '$label right wheel is weaker so trimR=1');
        expect(pl.trimL, lessThan(0.96), reason: '$label left wheel trimmed down to match weaker right');
        expect(pl.bestTrial!.clean, isTrue, reason: '$label best trial is clean (non-oscillating)');
      }
    });
  });

  test('pivot mix keeps the differential and never counter-rotates', () {
    final w = mix(0, 0.4);
    expect(w.left * w.right, greaterThanOrEqualTo(0));
    expect(w.turn, closeTo(0.4, 1e-9));
  });
}
