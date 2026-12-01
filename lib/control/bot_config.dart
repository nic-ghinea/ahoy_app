import 'dart:typed_data';

import 'motor_setup.dart';

/// Stability & calibration parameters stored in the bot's flash (firmware stability.h).
/// Wire format: [0xC1, flags, 16, 16 × float32 little-endian].
class BotConfig {
  // Parameter indices — same order as the firmware's STAB_* enum.
  static const rateKp = 0, rateKi = 1, rateKff = 2, friction = 3, headKp = 4;
  static const maxRate = 5, accelTime = 6, rateAccel = 7, deadband = 8;
  static const sharpAngle = 9, brakeDecel = 10, trimL = 11, trimR = 12, minPower = 13;
  static const mountOffset = 14, imuAxis = 15;
  static const count = 16;

  // Flags.
  static const flagSwap = 0x01, flagInvA = 0x02, flagInvB = 0x04;
  static const flagPivot = 0x08, flagYawNeg = 0x10;
  static const flagHeadingCal = 0x20, flagPidLearned = 0x40;

  /// Valid ranges (mirror of the firmware's k_min / k_max).
  static const min = <double>[0, 0, 0, 0, 0, 30, 0, 100, 0, 30, 100, 0.5, 0.5, 0, -180, 0];
  static const max = <double>[0.05, 0.5, 0.05, 0.5, 50, 2000, 2, 50000, 15, 180, 100000, 1, 1, 0.5, 180, 2];

  final List<double> v;
  final int flags;

  BotConfig(List<double> values, this.flags) : v = List.unmodifiable(values) {
    assert(values.length == count);
  }

  /// Firmware defaults (stab_default_params).
  factory BotConfig.defaults() => BotConfig(
        const [0.0015, 0.0100, 0.0025, 0.08, 6.0, 360, 0.35, 2400, 4.0, 90, 3000, 1.0, 1.0, 0.12, 0.0, 0.0],
        flagPivot,
      );

  double operator [](int i) => v[i];

  bool flag(int f) => flags & f != 0;

  bool get headingCalibrated => flag(flagHeadingCal);
  bool get pidLearned => flag(flagPidLearned);
  double get headingSign => flag(flagYawNeg) ? -1.0 : 1.0;

  /// Selected vertical IMU axis: 0 = Z, 1 = X, 2 = Y.
  int get imuAxisIndex => v[imuAxis].round().clamp(0, 2);
  String get imuAxisLabel => const ['Z', 'X', 'Y'][imuAxisIndex];

  /// Reversed drive direction relative to the default motor map (both channels inverted).
  bool get reverseDrive => flag(flagInvA) && flag(flagInvB);

  MotorMap get motorMap => MotorMap(
        swap: flag(flagSwap),
        invA: flag(flagInvA),
        invB: flag(flagInvB),
      );

  /// Flips forward/backward drive direction while keeping turning unchanged.
  BotConfig withReversedDrive() =>
      withFlags(flags ^ (flagSwap | flagInvA | flagInvB));

  BotConfig withValue(int i, double value) {
    final n = [...v];
    n[i] = value.clamp(min[i], max[i]);
    return BotConfig(n, flags);
  }

  BotConfig withFlags(int f) => BotConfig(v, f & 0xFF);

  BotConfig withFlag(int f, bool on) => withFlags(on ? flags | f : flags & ~f);

  bool get valid {
    for (var i = 0; i < count; i++) {
      final x = v[i];
      if (!(x >= min[i] && x <= max[i])) return false;
    }
    return true;
  }

  static const length = 3 + 4 * count;

  List<int> encode() {
    final b = ByteData(length)
      ..setUint8(0, 0xC1)
      ..setUint8(1, flags)
      ..setUint8(2, count);
    for (var i = 0; i < count; i++) {
      b.setFloat32(3 + 4 * i, v[i], Endian.little);
    }
    return b.buffer.asUint8List();
  }

  static BotConfig? decode(List<int> bytes) {
    if (bytes.length != length || bytes[0] != 0xC1 || bytes[2] != count) return null;
    final b = ByteData.sublistView(Uint8List.fromList(bytes));
    final c = BotConfig([for (var i = 0; i < count; i++) b.getFloat32(3 + 4 * i, Endian.little)], bytes[1]);
    return c.valid ? c : null;
  }

  @override
  bool operator ==(Object other) {
    if (other is! BotConfig || other.flags != flags) return false;
    for (var i = 0; i < count; i++) {
      if ((other.v[i] - v[i]).abs() > 1e-6 * (1 + v[i].abs())) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(flags, Object.hashAll(v.map((e) => (e * 1e4).round())));
}
