import Flutter
import ReplayKit
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let captureChannelName = "com.astracast/capture"
  private let broadcastExtensionBundleId = "com.astracast.astracast.AstraBroadcastExtension"
  private let stopDarwinNotification = "com.astracast.broadcast.stop" as CFString

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: captureChannelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "prepareScreenCapture":
        result(true)
      case "showIosBroadcastPicker":
        DispatchQueue.main.async {
          let triggered = self.presentSystemBroadcastPicker()
          result(triggered)
        }
      case "stopScreenCapture":
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName(self.stopDarwinNotification),
          nil,
          nil,
          true
        )
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Programmatically opens the iOS ReplayKit system broadcast sheet pinned to AstraBroadcastExtension.
  private func presentSystemBroadcastPicker() -> Bool {
    let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    picker.preferredExtension = broadcastExtensionBundleId
    picker.showsMicrophoneButton = false

    for subview in picker.subviews {
      if let button = subview as? UIButton {
        button.sendActions(for: .allTouchEvents)
        return true
      }
    }
    return false
  }
}
