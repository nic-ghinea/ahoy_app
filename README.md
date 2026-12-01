# Robot Controller (`ahoy_app`)

A landscape-only Flutter controller app for small combat robots over **Bluetooth Low Energy (BLE)**. Built for a dual **N20 gear-motor** drivetrain with a **servo flipper** and an onboard **BNO085 IMU** running on an ESP32, it drives at **50 Hz** (20 ms tick) and syncs calibration and stability parameters directly with the robot's flash memory.

## Features

- **Three Drive Modes** (top segmented switch):
  - **DISARMED**: Manual arcade drive with a vertical throttle stick, horizontal steering stick, and hold-to-fire **FLIP** button. Applies a 6% stick deadzone, cubic expo, stall-prevention minimum power lift, per-wheel trims, optional single-wheel pivot turns, and motor channel mapping.
  - **STABILITY**: Rate-stabilized manual drive — the bot holds straight lines and turns at the commanded yaw rate (up to `Max turn rate`).
  - **TARE**: Absolute-heading drive using a single **Heading Knob** (point where you want the bot to face and push outward for throttle) plus a centered **FLIP** button. When **Follow phone compass** is enabled and both phone compass and bot magnetometer are active, up on the knob matches where your phone points; otherwise it references magnetic north.
- **Guided Calibration & Auto-Tuning** (stored in bot flash):
  - **Motor & IMU Installation**: One-time ramped turn test that integrates all 3 raw gyro axes (`Z`, `X`, `Y`) to automatically detect the vertical IMU axis, motor stall threshold (`minPower`), motor wiring (normal, swapped, or inverted), and IMU orientation (upright or inverted) from a single *"Did the bot turn right?"* confirmation.
  - **Heading Calibration**: Turnable top-down bot dial to align the nose mount offset (`-180°` to `+180°`).
  - **PIDS Learning**: Two-stage automated tuner — performs one brief forward drive to compute left/right wheel trims, followed by up to 5 alternating ±120° in-place sharp turns ramping acceleration, braking, and PID gains until oscillation or overshoot, saving the fastest clean configuration to bot flash.
- **Telemetry & Link Diagnostics**:
  - Parses a 28-byte BLE telemetry stream (with a 100 ms read-polling fallback if notifications stall).
  - Measures live round-trip BLE latency (`LinkLatency`) via command sequence echoes and extrapolates heading using gyro rate.
  - Displays live connection and IMU health status banners.
- **Settings Drawer**:
  - **Bot Flash**: Calibration triggers, `Heading offset`, `Reverse drive direction`, `Pivot turns`, and stability parameters (`Max turn rate`, `Turn slope`, `Acceleration ramp`, `Braking`, `Sharp turn beyond`, `Turn deadzone`, `Rate P`, `Rate I`, `Heading P`, `Left trim`, `Right trim`, `Minimum power`).
  - **Device (`SharedPreferences`)**: `Follow phone compass`, `Max speed`, `Turn speed (manual)`, `Expo`, and flipper `Rest` / `Fire` servo positions (`200`–`1200`).
- **BLE Connection Dialog**: Filters scan results by the bot's GATT service UUID, sorts by signal strength (RSSI bars), marks the last connected device, and surfaces clear Bluetooth permission/adapter status messages.

## Getting Started

### Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `^3.12.2`)
- A mobile device with Bluetooth LE (iOS or Android)

### Build, Run & Test
```bash
git clone https://github.com/StevenRCE0/ahoy_app.git
cd ahoy_app
flutter pub get
flutter run                # run on a connected device
flutter test               # run physics-simulated control & tuning tests
flutter build apk --release
```

The release APK is written to `build/app/outputs/flutter-apk/app-release.apk`.

## First-Time Setup

1. Tap **Connect** in the top-left pill and pick your robot.
2. Run **Motor & IMU installation** once (tap the status banner prompt or **Settings → Motor & IMU installation**) — tap **Turn right** and confirm whether the bot turned clockwise.
3. Tap the compass icon (or **Settings → Heading calibration**) and drag the dial until the arrow matches where the bot's nose points.
4. Open **Settings → PIDS learning** to automatically trim wheel balance and tune stability gains.
5. Switch between **DISARMED**, **STABILITY**, and **TARE** in the top bar, and adjust drive, flipper, or stability sliders in the **Settings** drawer as needed.

## BLE Protocol

- **Service UUID**: `4fafc201-1fb5-459e-8fcc-c5c9c331914b`

| Characteristic | UUID | Access | Format |
| --- | --- | --- | --- |
| **Drive Command** | `beb5483e-36e1-4688-b7f5-ea07361b26a8` | Write (no response, 50 Hz) | `0x01` DIRECT (8 B): `[0x01, dirA, pwmA, dirB, pwmB, servoHi, servoLo, seq]`<br>`0x02` RATE (9 B): `[0x02, thr_i8, rateHi, rateLo, 0, 0, servoHi, servoLo, seq]`<br>`0x03` HEADING (9 B): `[0x03, thr_i8, 0, 0, hdgHi, hdgLo, servoHi, servoLo, seq]` (`hdg` in 0.1° units, `0..3599`) |
| **Telemetry** | `beb5483e-36e1-4688-b7f5-ea07361b26a9` | Notify / Read (28 B) | `[0xAB, 0xD2, yaw(i16), pitch(i16), roll(i16), flags, acc, stampMs(u16), resets, echoSeq, hold(u16), sampleAge(u16), rate(i16), turn(i8), gx(i16), gy(i16), gz(i16), xor]` |
| **Stability Config** | `beb5483e-36e1-4688-b7f5-ea07361b26aa` | Read / Write / Notify (67 B) | `[0xC1, flags, 16, 16 × float32 LE]` (`rateKp`, `rateKi`, `rateKff`, `friction`, `headKp`, `maxRate`, `accelTime`, `rateAccel`, `deadband`, `sharpAngle`, `brakeDecel`, `trimL`, `trimR`, `minPower`, `mountOffset`, `imuAxis`) |

## Project Structure

```text
assets/icon/app_icon.png      # Master 1000x1000 launcher icon
lib/
  main.dart                   # App entry point, landscape/immersive setup
  ble/
    robot_link.dart           # BLE GATT link, telemetry parser, config sync
  control/
    assist_core.dart          # Drive modes (DISARMED/STABILITY/TARE), heading & timing
    bot_config.dart           # Flash-stored bot stability & calibration parameters
    drive_engine.dart         # 50 Hz command loop, calibration & PIDS orchestration
    link_latency.dart         # Sequence-echo BLE RTT & downlink delay estimator
    mixer.dart                # Stick deadzone/expo, arcade mix, min-power lift
    motor_setup.dart          # Motor channel map & 3-axis installation turn test
    pid_learning.dart         # Two-stage straight-veer trim & sharp-turn PIDS tuner
  core/
    angles.dart               # Angle wrapping helpers
    settings.dart             # App-side settings persisted via SharedPreferences
  sensors/
    phone_compass.dart        # Native phone heading EventChannel + circular EMA
  ui/
    calibration_dialog.dart   # Motor & IMU installation + turnable heading dial
    connect_sheet.dart        # BLE scanner & device picker dialog
    drive_screen.dart         # Main landscape controller layout
    pid_learning_dialog.dart  # PIDS auto-learning UI
    settings_panel.dart       # Slide-in bot & drive settings drawer
    theme.dart                # Dark theme & mode color palette
    widgets/
      axis_stick.dart         # Single-axis throttle / steering stick
      flip_button.dart        # Hold-to-fire flipper button
      heading_knob.dart       # Absolute-heading TARE joystick dial
      mode_switch.dart        # DISARMED / STABILITY / TARE segmented switch
test/
  assist_sim_test.dart        # Physics-simulated bot test suite
legacy/
  main_v1.dart.txt            # Previous single-file implementation archive
```
