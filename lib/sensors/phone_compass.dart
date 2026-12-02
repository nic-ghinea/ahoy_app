import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/angles.dart';

/// Phone compass heading (magnetic, degrees CW, direction the screen's top
/// faces in the current landscape orientation). Native side: AppDelegate.swift
/// / MainActivity.kt on the `.../heading` event channel.
class PhoneCompass {
  static const _channel = EventChannel('com.example.robot_controller/heading');

  /// Smoothed heading; null when unavailable or stale.
  final ValueNotifier<double?> heading = ValueNotifier(null);

  /// False once the platform reports no compass.
  bool available = true;

  StreamSubscription<dynamic>? _sub;
  double _x = 0, _y = 0;
  bool _seeded = false;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _staleTimer;

  // Generous: a still phone may report rarely; holding the last reading
  // beats snapping the frame back to north.
  bool get fresh => heading.value != null && DateTime.now().difference(_last).inMilliseconds < 10000;

  void start() {
    if (_sub != null || !available) return;
    _sub = _channel.receiveBroadcastStream().listen(
      (e) {
        if (e is! num) return;
        final r = e.toDouble() * math.pi / 180;
        // Circular EMA: smooth on the unit circle so 359°→1° doesn't jump.
        const a = 0.3;
        if (!_seeded) {
          _x = math.sin(r);
          _y = math.cos(r);
          _seeded = true;
        } else {
          _x += a * (math.sin(r) - _x);
          _y += a * (math.cos(r) - _y);
        }
        _last = DateTime.now();
        heading.value = wrap360(math.atan2(_x, _y) * 180 / math.pi);
      },
      onError: (Object _) {
        available = false;
        heading.value = null;
        stop();
      },
    );
    _staleTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (heading.value != null && !fresh) heading.value = null;
    });
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _staleTimer?.cancel();
    _staleTimer = null;
    _seeded = false;
    heading.value = null;
  }

  void dispose() {
    stop();
    heading.dispose();
  }
}
