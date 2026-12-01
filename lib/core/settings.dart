import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../control/assist_core.dart';

/// App-side settings. Heading calibration and PIDS learning live in the bot's
/// flash (BotConfig).
class DriveSettings extends ChangeNotifier {
  static const _key = 'drive_settings_v2';

  double maxSpeed = 1.0;
  double turnSpeed = 0.7;
  double expo = 0.3;

  bool useCompass = true;

  int flipRest = 600;
  int flipFire = 950;

  AssistMode mode = AssistMode.disarmed;

  SharedPreferences? _prefs;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_key);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      double d(String k, double v) => (j[k] as num?)?.toDouble() ?? v;
      bool b(String k, bool v) => j[k] as bool? ?? v;
      maxSpeed = d('maxSpeed', maxSpeed);
      turnSpeed = d('turnSpeed', turnSpeed);
      expo = d('expo', expo);
      useCompass = b('useCompass', useCompass);
      flipRest = (j['flipRest'] as num?)?.toInt() ?? flipRest;
      flipFire = (j['flipFire'] as num?)?.toInt() ?? flipFire;
      final m = j['mode'] as String?;
      mode = AssistMode.values.firstWhere((e) => e.name == m, orElse: () => mode);
    } catch (_) {
      // Corrupt settings: keep defaults.
    }
  }

  void update(void Function(DriveSettings s) change) {
    change(this);
    notifyListeners();
    _prefs?.setString(_key, jsonEncode(_toJson()));
  }

  Map<String, dynamic> _toJson() => {
        'maxSpeed': maxSpeed,
        'turnSpeed': turnSpeed,
        'expo': expo,
        'useCompass': useCompass,
        'flipRest': flipRest,
        'flipFire': flipFire,
        'mode': mode.name,
      };
}
