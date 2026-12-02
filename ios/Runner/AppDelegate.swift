import CoreLocation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let headingHandler = HeadingStreamHandler()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HeadingPlugin") {
      let channel = FlutterEventChannel(
        name: "com.example.robot_controller/heading",
        binaryMessenger: registrar.messenger()
      )
      channel.setStreamHandler(headingHandler)
    }
  }
}

final class HeadingStreamHandler: NSObject, FlutterStreamHandler, CLLocationManagerDelegate {
  private let locationManager = CLLocationManager()
  private var eventSink: FlutterEventSink?

  override init() {
    super.init()
    locationManager.delegate = self
    // Every reading, not just 1-degree changes: a still phone must keep
    // sending, or the app treats the compass as stale.
    locationManager.headingFilter = kCLHeadingFilterNone
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    guard CLLocationManager.headingAvailable() else {
      events(FlutterError(code: "UNAVAILABLE", message: "Compass heading not available on this device", details: nil))
      return nil
    }
    updateHeadingOrientation()
    if locationManager.authorizationStatus == .notDetermined {
      locationManager.requestWhenInUseAuthorization()
    }
    locationManager.startUpdatingHeading()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    locationManager.stopUpdatingHeading()
    eventSink = nil
    return nil
  }

  private func updateHeadingOrientation() {
    let orientation = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first?
      .interfaceOrientation ?? .landscapeRight

    switch orientation {
    case .landscapeLeft:
      locationManager.headingOrientation = .landscapeLeft
    case .landscapeRight:
      locationManager.headingOrientation = .landscapeRight
    case .portraitUpsideDown:
      locationManager.headingOrientation = .portraitUpsideDown
    default:
      locationManager.headingOrientation = .portrait
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
    updateHeadingOrientation()
    // Magnetic, to share a reference with the bot's BNO085 rotation vector.
    let heading = newHeading.magneticHeading
    if heading >= 0 {
      eventSink?(heading)
    }
  }

  func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
    return false
  }
}
