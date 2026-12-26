import Flutter
import ReplayKit
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let captureChannelName = "com.astracast/capture"
  private let stopDarwinNotification = "com.astracast.broadcast.stop" as CFString
  private var activeBroadcastPicker: RPSystemBroadcastPickerView?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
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
        result(self.hasEmbeddedBroadcastExtension())
      case "showIosBroadcastPicker":
        self.presentBroadcastPicker(result: result)
      case "stopScreenCapture":
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName(self.stopDarwinNotification),
          nil,
          nil,
          true
        )
        result(true)
      case "requestNotificationPermission":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          DispatchQueue.main.async {
            result(granted)
          }
        }
      case "showDuelNotice":
        let args = call.arguments as? [String: Any]
        let title = (args?["title"] as? String) ?? "AstroDX 赛场提示"
        let body = (args?["body"] as? String) ?? ""
        self.postLocalDuelNotice(title: title, body: body)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func postLocalDuelNotice(title: String, body: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    let req = UNNotificationRequest(
      identifier: "astracast.duel.\(UUID().uuidString)",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
  }

  /// Checks whether `PlugIns/AstraBroadcastExtension.appex` is embedded in the app bundle.
  /// Our ReplayKit extension uses loopback config + direct TCP VideoToolbox ingest, so it
  /// requires ZERO App Group entitlement and works on Free Apple ID sideloaded IPAs!
  private func hasEmbeddedBroadcastExtension() -> Bool {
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

  /// Programmatically presents Apple's native RPSystemBroadcastPickerView with our embedded
  /// extension pre-selected (computing the extension Bundle ID dynamically so it matches even
  /// after Sideloadly / AltStore / SideStore rewrites the main Bundle ID!).
  private func presentBroadcastPicker(result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(false)
        return
      }

      let windowScene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
        ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

      let hostWindow = windowScene?.windows.first { $0.isKeyWindow }
        ?? windowScene?.windows.first
        ?? self.window

      guard let rootView = hostWindow?.rootViewController?.view else {
        result(false)
        return
      }

      self.activeBroadcastPicker?.removeFromSuperview()

      let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
      if let mainBundleId = Bundle.main.bundleIdentifier, !mainBundleId.isEmpty {
        picker.preferredExtension = "\(mainBundleId).AstraBroadcastExtension"
      }
      picker.showsMicrophoneButton = false
      picker.alpha = 0.01
      picker.isUserInteractionEnabled = true
      rootView.addSubview(picker)
      self.activeBroadcastPicker = picker

      var triggered = false
      for subview in picker.subviews {
        if let button = subview as? UIButton {
          button.sendActions(for: .touchUpInside)
          triggered = true
          break
        }
      }

      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak picker] in
        picker?.removeFromSuperview()
        if self?.activeBroadcastPicker === picker {
          self?.activeBroadcastPicker = nil
        }
      }

      result(triggered)
    }
  }
}
