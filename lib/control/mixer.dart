import 'dart:math' as math;

/// Logical wheel speeds, -1..1, before trims/inversion.
class Wheels {
  final double left, right;
  const Wheels(this.left, this.right);
  static const zero = Wheels(0, 0);

  /// Differential turn actually delivered (what the turn model learns on).
  double get turn => (left - right) / 2;
}

/// Arcade mix. Positive [turn] = clockwise.
///
/// With [pivot] on, counter-rotating wheels are converted to a single-wheel
/// pivot that keeps the same differential — matching the firmware's
/// single-wheel-turning rule, so the learned model sees a linear plant.
Wheels mix(double forward, double turn, {bool pivot = true}) {
  var l = forward + turn;
  var r = forward - turn;
  final m = math.max(1.0, math.max(l.abs(), r.abs()));
  l /= m;
  r /= m;
  if (pivot && l * r < 0) {
    final d = l - r;
    if (d > 0) {
      l = math.min(1.0, d);
      r = 0;
    } else {
      r = math.min(1.0, -d);
      l = 0;
    }
  }
  return Wheels(l, r);
}

/// Stick shaping: small deadzone + cubic expo.
double shapeStick(double x, double expo) {
  const dz = 0.06;
  final a = x.abs();
  if (a < dz) return 0;
  final n = (a - dz) / (1 - dz);
  return x.sign * ((1 - expo) * n + expo * n * n * n);
}

/// Lifts non-zero outputs above the motor stall threshold.
double applyMinPower(double v, double minPower) {
  if (v.abs() < 0.02) return 0;
  return v.sign * (minPower + (1 - minPower) * v.abs());
}
