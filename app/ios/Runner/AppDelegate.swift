import Flutter
import ReplayKit
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let captureChannelName = "com.astracast/capture"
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
      case "checkIosBroadcastReady":
        result(self.hasValidBroadcastExtensionAndAppGroup())
      case "showIosBroadcastPicker":
        result(false)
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

  /// Verifies BOTH an active provisioned App Group container AND an embedded Broadcast
  /// Upload Extension (.appex). Calling flutter_webrtc's `deviceId: 'broadcast'` without
  /// a valid App Group container causes a NULL pointer crash inside FlutterSocketConnection.
  private func hasValidBroadcastExtensionAndAppGroup() -> Bool {
    guard let groupId = Bundle.main.object(forInfoDictionaryKey: "RTCAppGroupIdentifier") as? String,
          !groupId.isEmpty,
          FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId) != nil else {
      return false
    }

    guard let plugInsURL = Bundle.main.builtInPlugInsURL,
          let items = try? FileManager.default.contentsOfDirectory(
            at: plugInsURL,
            includingPropertiesForKeys: nil
          ) else {
      return false
    }

    return items.contains { url in
      url.pathExtension == "appex" && url.lastPathComponent.localizedCaseInsensitiveContains("Broadcast")
    }
  }
}
