A Flutter app for driving small combat robots over **Bluetooth Low Energy (BLE)**.
It was built for a two-wheel **N20 gear-motor** drivetrain with a **servo flipper**, running on an ESP32, but any BLE microcontroller that speaks the protocol below will work.

## Features

- **Dual-stick tank controls**: a vertical throttle stick, a horizontal steering stick and a hold-to-fire **FLIP** button.
- **Custom layout editor**:
  - Drag controls anywhere on the screen.
  - Resize them with the **+ / −** buttons or by pinching.
  - **Double-tap** a control to rotate it 90°.
  - The layout is saved on the device.
- **Robot tuning**:
  - Dual-rate speed zones (slow and fast) for throttle and steering.
  - Per-motor trim for driving straight and for turning.
  - Invert the left or right motor (for all driving, or for steering only).
  - **Swap N20 motors**, in case the left and right motors are wired the wrong way round.
  - Minimum drive power (stall prevention) and turn sensitivity.
  - Flipper servo rest and fire positions.
- **Presets**: save and load as many tuning profiles as you like.
- **Appearance**: background color, a background image from your gallery, and an accent color.
- Landscape-only UI with a 40 ms (25 Hz) control heartbeat.

### Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `^3.12`)
- A phone with Bluetooth LE

### Build and run
```bash
git clone https://github.com/<your-username>/<your-repo>.git
cd <your-repo>
flutter pub get
flutter run            # with a phone connected
# or build an APK:
flutter build apk --release
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`.


## How to use it

1. Tap the **Bluetooth** icon and pick your robot.
2. Open **⚙ → Robot Settings** to tune the drivetrain:
   - Wheels spin the wrong way: use **Invert Left/ssssRight Motor**.
   - Only turning is backwards: use **Invert Left/Right Motor (Steering)**.
   - Left and right are mixed up: turn on **Swap N20 Motors**.
   - The robot drifts when driving straight: lower the trim on the faster side.
3. Tap the **layout** icon to customize the controls, then tap ✓ to save.

## Project structure
```
lib/main.dart   # the whole app: config, controller screen, joystick, settings
```
