import 'dart:collection';
import 'dart:math' as math;

/// Measures BLE round-trip latency from command-sequence echoes.
///
/// Each drive packet carries a sequence number; telemetry echoes the last
/// one the bot received plus how long the bot held it before replying, so
///
///   RTT = arrival − send − hold
///
/// is pure link time (uplink + downlink), measured on every packet.
class LinkLatency {
  final _sent = List<double?>.filled(256, null);
  int _seq = 0;
  final _window = Queue<(double, double)>(); // (time, rtt)

  /// Smallest RTT over the last few seconds (the link's floor), seconds.
  double? rttMin;

  /// Typical RTT right now (fast EMA), seconds.
  double? rttAvg;

  /// Long-run typical RTT (slow EMA) — what the learned model is used to.
  double? rttBaseline;

  /// Next sequence number for an outgoing packet (1..255; 0 = none yet).
  int nextSeq() => _seq = _seq % 255 + 1;

  /// Records that packet [seq] actually left at phone time [t].
  void sent(int seq, double t) => _sent[seq] = t;

  void onEcho({required int seq, required double holdS, required double t}) {
    if (seq == 0) return;
    final ts = _sent[seq];
    if (ts == null) return;
    final rtt = t - ts - holdS;
    if (rtt <= 0 || rtt > 0.5) return; // stale seq (wrapped) or garbage

    _window.add((t, rtt));
    while (_window.isNotEmpty && _window.first.$1 < t - 3) {
      _window.removeFirst();
    }
    rttMin = _window.map((e) => e.$2).reduce(math.min);
    rttAvg = rttAvg == null ? rtt : rttAvg! + 0.1 * (rtt - rttAvg!);
    // Drifts at the same pace the turn model forgets (λ = 0.997 ≈ 330
    // samples), so "extra" lag hands over smoothly to the learned delay.
    rttBaseline = rttBaseline == null ? rtt : rttBaseline! + 0.003 * (rtt - rttBaseline!);
  }

  bool get measured => rttMin != null;

  /// Best-case one-way delay (half the floor RTT, symmetric link).
  double get downlinkMin => (rttMin ?? 0.03) / 2;

  /// How much slower the link is right now than usual (one way), seconds.
  double get extraLag {
    final avg = rttAvg, base = rttBaseline;
    if (avg == null || base == null) return 0;
    return ((avg - base) / 2).clamp(0.0, 0.1);
  }

  /// One-way jitter the predictor can't remove, seconds (null = unknown).
  double? get jitter {
    final avg = rttAvg, min = rttMin;
    if (avg == null || min == null) return null;
    return math.max(0.0, (avg - min) / 2);
  }
}
