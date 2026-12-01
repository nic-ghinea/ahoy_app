import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ble/robot_link.dart';
import '../control/assist_core.dart';
import '../control/drive_engine.dart';
import 'calibration_dialog.dart';
import 'connect_sheet.dart';
import 'settings_panel.dart';
import 'theme.dart';
import 'widgets/axis_stick.dart';
import 'widgets/flip_button.dart';
import 'widgets/heading_knob.dart';
import 'widgets/mode_switch.dart';

class DriveScreen extends StatefulWidget {
  const DriveScreen({super.key, required this.engine});
  final DriveEngine engine;

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen> {
  DriveEngine get e => widget.engine;
  RobotLink get link => e.link;

  @override
  void initState() {
    super.initState();
    link.addListener(_onLinkError);
  }

  @override
  void dispose() {
    link.removeListener(_onLinkError);
    super.dispose();
  }

  String? _shownError;
  void _onLinkError() {
    final err = link.error;
    if (err != null && err != _shownError && mounted) {
      _shownError = err;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Connection failed: $err')));
    }
    if (err == null) _shownError = null;
  }

  Future<void> _selectMode(AssistMode m) async {
    if (m == AssistMode.tare && !e.headingCalibrated && e.sensorOk) {
      await showInstallationCalibration(context, e);
      if (!e.headingCalibrated) return;
    }
    e.setMode(m);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([e, link]),
          builder: (context, _) => Column(
            children: [
              _topBar(),
              _statusLine(),
              Expanded(child: _controls()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
      child: Row(
        children: [
          Expanded(child: Align(alignment: Alignment.centerLeft, child: _ConnectionPill(link: link))),
          ModeSwitch(mode: e.mode, onChanged: _selectMode),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: 'Heading calibration',
                  onPressed: link.connected ? () => showHeadingCalibration(context, e) : null,
                  icon: Icon(
                    e.headingCalibrated ? Icons.explore : Icons.explore_outlined,
                    color: !link.connected
                        ? Palette.faint
                        : (e.headingCalibrated ? Palette.tare : Palette.muted),
                  ),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: () => showSettingsPanel(context, e),
                  icon: const Icon(Icons.tune, color: Palette.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusLine() {
    String? text;
    var color = Palette.muted;
    VoidCallback? onTap;

    if (link.connected) {
      final problem = e.sensorProblem;
      final blocked = e.assistBlocked;
      if (blocked != null) {
        text = blocked;
        color = Palette.danger;
        if (!e.headingCalibrated && e.sensorOk) onTap = () => showInstallationCalibration(context, e);
      } else if (problem != null) {
        final fallback = switch (e.mode) {
          AssistMode.tare => ' — holding still',
          AssistMode.stability => ' — manual steering',
          AssistMode.disarmed => '',
        };
        text = '$problem$fallback';
        color = e.mode == AssistMode.disarmed ? Palette.muted : Palette.danger;
      } else if (!e.headingCalibrated) {
        text = 'Tap to calibrate motor & IMU installation';
        color = Palette.tare;
        onTap = () => showInstallationCalibration(context, e);
      }
    }
    return SizedBox(
      height: 26,
      child: text == null
          ? null
          : Center(
              child: GestureDetector(
                onTap: onTap,
                child: Text(text, style: kLabel.copyWith(color: color, letterSpacing: 1.2)),
              ),
            ),
    );
  }

  Widget _controls() {
    final tare = e.mode == AssistMode.tare;
    final color = e.mode.color;
    return LayoutBuilder(builder: (context, box) {
      final half = box.maxWidth / 2;
      final h = box.maxHeight;
      return Row(
        children: [
          SizedBox(
            width: half,
            height: h,
            child: Center(
              child: tare
                  ? HeadingKnob(
                      heading: e.heading,
                      emptyLabel: e.sensorProblem ?? 'WAITING FOR SENSOR',
                      size: math.min(h * 0.92, half * 0.85),
                      color: color,
                      onChanged: (deg, thr) {
                        e.input.knobHeading = deg;
                        e.input.knobThrottle = thr;
                      },
                      onReleased: () {
                        e.input.knobHeading = null;
                        e.input.knobThrottle = 0;
                      },
                    )
                  : AxisStick(
                      vertical: true,
                      length: math.min(h * 0.88, 300),
                      color: color,
                      onChanged: (v) => e.input.throttle = v,
                    ),
            ),
          ),
          SizedBox(
            width: half,
            height: h,
            child: tare
                ? Center(child: FlipButton(size: 140, onChanged: (v) => e.flip = v))
                : Stack(
                    children: [
                      Align(
                        alignment: const Alignment(0.55, -0.7),
                        child: FlipButton(size: 116, onChanged: (v) => e.flip = v),
                      ),
                      Align(
                        alignment: const Alignment(0, 0.75),
                        child: AxisStick(
                          vertical: false,
                          length: math.min(half * 0.82, 320),
                          color: color,
                          onChanged: (v) => e.input.steer = v,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      );
    });
  }
}

class _ConnectionPill extends StatelessWidget {
  const _ConnectionPill({required this.link});
  final RobotLink link;

  @override
  Widget build(BuildContext context) {
    final (dot, label) = switch (link.state) {
      LinkState.connected => (Palette.ok, link.name ?? 'Bot'),
      LinkState.connecting => (Palette.tare, 'Connecting…'),
      LinkState.disconnected => (Palette.danger, 'Connect'),
    };
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () async {
        if (link.state == LinkState.disconnected) {
          await showConnectSheet(context, link);
        } else {
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              backgroundColor: Palette.surface,
              title: Text('Disconnect ${link.name ?? ''}?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Disconnect')),
              ],
            ),
          );
          if (ok == true) await link.disconnect();
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Palette.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            ),
          ],
        ),
      ),
    );
  }
}
