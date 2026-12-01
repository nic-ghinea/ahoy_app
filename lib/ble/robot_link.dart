import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Decoded telemetry packet from the bot (firmware link.c).
class Telemetry {
  /// Raw IMU heading, degrees clockwise, 0..360.
  final double heading;
  final double pitch, roll;
  final bool imuReady, hasSample, gameRv;

  /// Firmware saw no new IMU sample for 200 ms.
  final bool stalled;

  /// Bot is running its stability control (RATE / HEADING command).
  final bool assist;

  /// Bot is spinning in place toward a far-off heading.
  final bool sharp;

  /// Gyro samples are flowing.
  final bool gyroLive;
  final int accuracy;

  /// BNO085 resets since bot boot (wrapping byte).
  final int resets;

  /// Seq of the last drive packet the bot received (0 = none yet).
  final int echoSeq;

  /// Bot time from receiving [echoSeq] to sending this packet (s).
  final double holdS;

  /// Age of the IMU sample when this packet was sent (s).
  final double sampleAgeS;

  /// Bot-side sample time, millis() as uint16 (wraps every 65 s).
  final int stampMs;

  /// IMU-frame yaw rate from the gyro, deg/s (CW+, selected yaw axis).
  final double rateDps;

  /// Raw 3-axis gyro rates, deg/s (-gyro * RAD2DEG), for IMU axis detection.
  final double gxDps, gyDps, gzDps;

  /// Logical turn the bot applied.
  final double turn;

  const Telemetry({
    required this.heading,
    required this.pitch,
    required this.roll,
    required this.imuReady,
    required this.hasSample,
    required this.gameRv,
    required this.stalled,
    required this.accuracy,
    required this.resets,
    required this.stampMs,
    this.assist = false,
    this.sharp = false,
    this.gyroLive = false,
    this.echoSeq = 0,
    this.holdS = 0,
    this.sampleAgeS = 0,
    this.rateDps = 0,
    this.gxDps = 0,
    this.gyDps = 0,
    this.gzDps = 0,
    this.turn = 0,
  });

  bool get valid => imuReady && hasSample;

  /// [0xAB, 0xD2, yaw(2), pitch(2), roll(2), flags, acc, ms(2), resets,
  /// echoSeq, hold(2), sampleAge(2), rate(2), turn, gx(2), gy(2), gz(2), xor].
  static Telemetry? parse(List<int> d) {
    if (d.length != 28 || d[0] != 0xAB || d[1] != 0xD2) return null;
    var x = 0;
    for (var i = 0; i < 27; i++) {
      x ^= d[i];
    }
    if ((x & 0xFF) != d[27]) return null;
    int s16(int hi, int lo) {
      final v = (hi << 8) | lo;
      return v >= 0x8000 ? v - 0x10000 : v;
    }

    final flags = d[8];
    final turn = d[20] >= 0x80 ? d[20] - 0x100 : d[20];
    return Telemetry(
      heading: (s16(d[2], d[3]) / 10.0) % 360.0,
      pitch: s16(d[4], d[5]) / 10.0,
      roll: s16(d[6], d[7]) / 10.0,
      imuReady: flags & 0x01 != 0,
      hasSample: flags & 0x02 != 0,
      gameRv: flags & 0x04 != 0,
      stalled: flags & 0x08 != 0,
      assist: flags & 0x10 != 0,
      sharp: flags & 0x20 != 0,
      gyroLive: flags & 0x40 != 0,
      accuracy: d[9],
      stampMs: (d[10] << 8) | d[11],
      resets: d[12],
      echoSeq: d[13],
      holdS: ((d[14] << 8) | d[15]) / 10000.0,
      sampleAgeS: ((d[16] << 8) | d[17]) / 10000.0,
      rateDps: s16(d[18], d[19]) / 10.0,
      gxDps: s16(d[21], d[22]) / 10.0,
      gyDps: s16(d[23], d[24]) / 10.0,
      gzDps: s16(d[25], d[26]) / 10.0,
      turn: turn / 127.0,
    );
  }
}

enum LinkState { disconnected, connecting, connected }

/// BLE connection to the bot: drive packets (write), telemetry (notify),
/// stability config (read / write / notify).
class RobotLink extends ChangeNotifier {
  static final service = Guid('4fafc201-1fb5-459e-8fcc-c5c9c331914b');
  static final _cmdUuid = Guid('beb5483e-36e1-4688-b7f5-ea07361b26a8');
  static final _telUuid = Guid('beb5483e-36e1-4688-b7f5-ea07361b26a9');
  static final _cfgUuid = Guid('beb5483e-36e1-4688-b7f5-ea07361b26aa');
  static const _lastKey = 'last_bot_id';

  RobotLink() {
    // Touching the adapter starts CoreBluetooth (and the one-time iOS
    // permission prompt) at launch, so it's ready by the first tap.
    _adapterSub = FlutterBluePlus.adapterState.listen((_) {});
  }

  StreamSubscription<BluetoothAdapterState>? _adapterSub;

  LinkState state = LinkState.disconnected;
  String? name;
  String? deviceId;
  String? error;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _cmd;
  BluetoothCharacteristic? _tel;
  BluetoothCharacteristic? _cfg;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _telSub;
  StreamSubscription<List<int>>? _cfgSub;
  Timer? _telPoll;
  DateTime _lastTel = DateTime.fromMillisecondsSinceEpoch(0);
  bool _writing = false;

  final _telemetry = StreamController<Telemetry>.broadcast();
  Stream<Telemetry> get telemetry => _telemetry.stream;

  /// Raw config bytes from the bot (on connect and after every write).
  final _config = StreamController<List<int>>.broadcast();
  Stream<List<int>> get config => _config.stream;

  bool get connected => state == LinkState.connected;

  Future<String?> lastDeviceId() async =>
      (await SharedPreferences.getInstance()).getString(_lastKey);

  Future<void> connect(BluetoothDevice device, String displayName) async {
    if (state != LinkState.disconnected) await disconnect();
    _set(LinkState.connecting, name: displayName, error: null);
    _device = device;
    try {
      await device.connect(timeout: const Duration(seconds: 10));
      _connSub = device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected) _teardown();
      });
      final services = await device.discoverServices();
      for (final s in services.where((s) => s.uuid == service)) {
        for (final c in s.characteristics) {
          if (c.uuid == _cmdUuid) _cmd = c;
          if (c.uuid == _telUuid) _tel = c;
          if (c.uuid == _cfgUuid) _cfg = c;
        }
      }
      if (_cmd == null) throw 'Not a compatible bot (no drive characteristic)';
      if (_cfg == null) throw 'Bot firmware too old (no config characteristic)';
      await _startTelemetry();
      await _startConfig();
      deviceId = device.remoteId.str;
      (await SharedPreferences.getInstance()).setString(_lastKey, deviceId!);
      _set(LinkState.connected);
    } catch (e) {
      await device.disconnect().catchError((_) {});
      _teardown(error: e.toString());
    }
  }

  Future<void> _startTelemetry() async {
    final c = _tel;
    if (c == null) return;
    _telSub = c.onValueReceived.listen(_onTel);
    try {
      await c.setNotifyValue(true);
    } catch (e) {
      debugPrint('Telemetry notify failed: $e');
    }
    // Fallback: poll if notifications stall.
    _telPoll = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (!connected || DateTime.now().difference(_lastTel).inMilliseconds < 400) return;
      try {
        _onTel(await c.read());
      } catch (_) {}
    });
  }

  Future<void> _startConfig() async {
    final c = _cfg!;
    _cfgSub = c.onValueReceived.listen((v) => _config.add(v));
    try {
      await c.setNotifyValue(true);
    } catch (e) {
      debugPrint('Config notify failed: $e');
    }
    // Arrives via onValueReceived. Retry: assist stays off without it.
    for (var i = 0; i < 5; i++) {
      try {
        await c.read();
        return;
      } catch (e) {
        debugPrint('Config read failed (try ${i + 1}): $e');
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  /// Writes the stability config; the bot validates, saves to flash and
  /// notifies the stored values back.
  Future<bool> writeConfig(List<int> bytes) async {
    final c = _cfg;
    if (c == null || !connected) return false;
    try {
      await c.write(bytes, withoutResponse: false, allowLongWrite: bytes.length > 20);
      return true;
    } catch (e) {
      debugPrint('Config write failed: $e');
      return false;
    }
  }

  void _onTel(List<int> data) {
    final t = Telemetry.parse(data);
    if (t == null) return;
    emitTelemetry(t);
  }

  @protected
  void emitTelemetry(Telemetry t) {
    _lastTel = DateTime.now();
    _telemetry.add(t);
  }

  /// Fire-and-forget write. Returns false if dropped because the previous
  /// one is still in flight (the next tick supersedes it anyway).
  bool send(List<int> bytes) {
    final c = _cmd;
    if (c == null || _writing || !connected) return false;
    _writing = true;
    c.write(bytes, withoutResponse: true).catchError((_) {}).whenComplete(() => _writing = false);
    return true;
  }

  Future<void> disconnect() async {
    final d = _device;
    if (d != null) await d.disconnect().catchError((_) {});
    _teardown();
  }

  void _teardown({String? error}) {
    _connSub?.cancel();
    _telSub?.cancel();
    _cfgSub?.cancel();
    _telPoll?.cancel();
    _connSub = null;
    _telSub = null;
    _cfgSub = null;
    _cfg = null;
    _telPoll = null;
    _cmd = null;
    _tel = null;
    _device = null;
    _writing = false;
    if (state == LinkState.disconnected && error == null) return;
    _set(LinkState.disconnected, error: error);
  }

  void _set(LinkState s, {String? name, Object? error = _keep}) {
    state = s;
    if (name != null) this.name = name;
    if (error != _keep) this.error = error as String?;
    notifyListeners();
  }

  static const _keep = Object();

  @override
  void dispose() {
    _adapterSub?.cancel();
    disconnect();
    _telemetry.close();
    _config.close();
    super.dispose();
  }
}
