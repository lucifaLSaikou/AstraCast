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
      case "checkNotificationPermission":
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          let status: String
          switch settings.authorizationStatus {
          case .authorized, .provisional, .ephemeral:
            status = "granted"
          case .denied:
            status = "denied"
          case .notDetermined:
            status = "not_determined"
          @unknown default:
            status = "not_determined"
          }
          DispatchQueue.main.async {
            result(status)
          }
        }
      case "openNotificationSettings":
        DispatchQueue.main.async {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            result(true)
          } else {
            result(false)
          }
        }
      case "requestNotificationPermission":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          DispatchQueue.main.async {
            result(granted)
          }
        }
      case "showDuelNotice":
        let args = call.arguments as? [String: Any]
        let id = (args?["id"] as? String) ?? ""
        let title = (args?["title"] as? String) ?? "AstroDX 赛场提示"
        let body = (args?["body"] as? String) ?? ""
        self.postLocalDuelNotice(id: id, title: title, body: body)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private var recentNoticeKeys: [String: TimeInterval] = [:]

  private func postLocalDuelNotice(id: String, title: String, body: String) {
    let now = ProcessInfo.processInfo.systemUptime
    let dedupeKey = id.isEmpty ? "\(title)|\(body)" : id
    if let last = recentNoticeKeys[dedupeKey], (now - last) < 3.5 {
      return
    }
    recentNoticeKeys[dedupeKey] = now
    if recentNoticeKeys.count > 64 {
      recentNoticeKeys = recentNoticeKeys.filter { (now - $0.value) < 10.0 }
    }

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    if #available(iOS 15.0, *) {
      content.interruptionLevel = .active
    }
    let identifier = id.isEmpty ? "astracast.duel.\(UUID().uuidString)" : "astracast.duel.\(id)"
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.12, repeats: false)
    let req = UNNotificationRequest(
      identifier: identifier,
      content: content,
      trigger: trigger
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
