import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble/robot_link.dart';
import 'theme.dart';

/// Scan-and-pick dialog. Only shows devices advertising the bot service.
/// Opens immediately; waits for Bluetooth to come up (iOS reports "unknown"
/// briefly at startup and while asking permission) before scanning.
Future<void> showConnectSheet(BuildContext context, RobotLink link) async {
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _ConnectDialog(link: link),
  );
  await FlutterBluePlus.stopScan();
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.link});
  final RobotLink link;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  String? _lastId;
  BluetoothAdapterState _adapter = FlutterBluePlus.adapterStateNow;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  bool _scanned = false;

  @override
  void initState() {
    super.initState();
    widget.link.lastDeviceId().then((id) {
      if (mounted) setState(() => _lastId = id);
    });
    _adapterSub = FlutterBluePlus.adapterState.listen((s) {
      if (!mounted) return;
      setState(() => _adapter = s);
      if (s == BluetoothAdapterState.on && !_scanned) {
        _scanned = true;
        _scan();
      }
    });
  }

  @override
  void dispose() {
    _adapterSub?.cancel();
    super.dispose();
  }

  /// Message while Bluetooth isn't usable (null once it's on).
  String? get _adapterMessage => switch (_adapter) {
        BluetoothAdapterState.on => null,
        BluetoothAdapterState.off || BluetoothAdapterState.turningOff => 'Bluetooth is off — turn it on in Control Center',
        BluetoothAdapterState.unauthorized => 'Allow Bluetooth for this app in Settings',
        BluetoothAdapterState.unavailable => 'This device has no Bluetooth LE',
        _ => null, // unknown / turning on: still starting, just wait
      };

  bool get _starting =>
      _adapter == BluetoothAdapterState.unknown || _adapter == BluetoothAdapterState.turningOn;

  void _scan() {
    unawaited(FlutterBluePlus.startScan(
      withServices: [RobotLink.service],
      timeout: const Duration(seconds: 12),
    ));
  }

  String _name(ScanResult r) {
    final n = r.device.platformName.isNotEmpty ? r.device.platformName : r.advertisementData.advName;
    return n.isEmpty ? 'Unnamed bot' : n;
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Palette.bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Palette.line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 360),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Text('Connect', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  StreamBuilder<bool>(
                    stream: FlutterBluePlus.isScanning,
                    initialData: true,
                    builder: (context, snap) => (snap.data == true || _starting)
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Palette.muted),
                            ),
                          )
                        : IconButton(
                            onPressed: _adapter == BluetoothAdapterState.on ? _scan : null,
                            icon: const Icon(Icons.refresh, color: Palette.muted),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Flexible(
                child: StreamBuilder<List<ScanResult>>(
                  stream: FlutterBluePlus.onScanResults,
                  initialData: const [],
                  builder: (context, snap) {
                    final results = [...?snap.data]..sort((a, b) => b.rssi.compareTo(a.rssi));
                    final msg = _adapterMessage;
                    if (msg != null || results.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 36),
                        child: Text(
                          msg ?? (_starting ? 'Starting Bluetooth…' : 'Looking for bots…'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: msg != null ? Palette.tare : Palette.muted),
                        ),
                      );
                    }
                    return ListView(
                      shrinkWrap: true,
                      children: [
                        for (final r in results)
                          ListTile(
                            contentPadding: const EdgeInsets.only(left: 4, right: 8),
                            leading: _Signal(rssi: r.rssi),
                            title: Text(_name(r), style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: r.device.remoteId.str == _lastId
                                ? const Text('Last used', style: TextStyle(color: Palette.muted, fontSize: 12))
                                : null,
                            trailing: const Icon(Icons.chevron_right, color: Palette.muted),
                            onTap: () {
                              FlutterBluePlus.stopScan();
                              Navigator.of(context).pop();
                              widget.link.connect(r.device, _name(r));
                            },
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Signal extends StatelessWidget {
  const _Signal({required this.rssi});
  final int rssi;

  @override
  Widget build(BuildContext context) {
    final bars = rssi > -60 ? 3 : (rssi > -75 ? 2 : 1);
    return SizedBox(
      width: 22,
      height: 18,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 1; i <= 3; i++)
            Container(
              width: 5,
              height: 6.0 * i,
              decoration: BoxDecoration(
                color: i <= bars ? Palette.text : Palette.line,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
        ],
      ),
    );
  }
}
