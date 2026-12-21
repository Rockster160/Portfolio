import UIKit
import UserNotifications
import WidgetKit

/// Native push: hands the token to the server and carries out the silent instructions it sends
/// (settings changed, widgets to redraw, a task to run).
final class PushService {
  static let shared = PushService()

  var environment: String {
    #if DEBUG
    return "development"
    #else
    return "production"
    #endif
  }

  /// Asks to show notifications. A silent push needs no permission, only an alert does.
  func enable() async -> Bool {
    let options: UNAuthorizationOptions = [.alert, .badge, .sound]
    let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: options)) ?? false
    register()
    return granted
  }

  /// What iOS allows, as the server files it.
  func permission() async -> String {
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .authorized, .provisional, .ephemeral: return "granted"
    case .denied: return "denied"
    default: return "undetermined"
    }
  }

  /// Every signed-in phone has a push token, so the site reaches it with silent pushes (the
  /// long-press menu changed, a list moved) even with notifications off.
  func register() {
    Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
  }

  func didRegister(_ token: Data) {
    let hex = token.map { String(format: "%02x", $0) }.joined()
    SharedStore.defaults.set(hex, forKey: SharedStore.Key.apnsToken)
    Task { await DeviceSync.push() }
  }

  /// The silent half of the server's push contract.
  func handleBackground(_ info: [AnyHashable: Any]) async {
    let flag = { (key: String) in info[key] as? Bool == true }
    if flag("settings") {
      await DeviceSync.push()
    }
    if flag("settings") || flag("refresh_catalog") || flag("reload_widgets") {
      await QuickActions.refresh()
    }
    if flag("reload_widgets") || flag("refresh_catalog") {
      WidgetCenter.shared.reloadAllTimelines()
    }
    if let task = info["device_task"] as? String {
      await DeviceTasks.run(task)
    }
    await Outbox.flush()
  }
}

/// Keeps the server's copy of this device current (its tokens, what iOS allows) and takes back
/// what the site says about it.
enum DeviceSync {
  struct Body: Encodable {
    var name: String
    var platform: String
    var model: String
    var osVersion: String
    var appVersion: String
    var timezone: String
    var apnsToken: String?
    var apnsEnvironment: String
    var widgetPushToken: String?
    var permissions: [String: String]
    var turnOn: [String]

    /// When this build was made (`AppIdentity.builtAt`).
    var builtAt: Date?
  }

  struct Settings: Decodable {
    var features: [String]
    var darkMode: Bool?
    var preferences: Preferences?
  }

  /// The one device-page choice the app reads itself; the rest are drawn by the site.
  struct Preferences: Decodable {
    var opensTo: String?
  }

  static func push(turnOn: [String] = []) async {
    guard Session.isSignedIn else { return }
    let (deviceName, kind, model, osVersion) = await MainActor.run {
      (DeviceKind.deviceName, DeviceKind.current, DeviceKind.model, UIDevice.current.systemVersion)
    }
    let body = Body(
      name: Session.current?.deviceName ?? deviceName,
      platform: kind.platform,
      model: model,
      osVersion: osVersion,
      appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1",
      timezone: TimeZone.current.identifier,
      apnsToken: SharedStore.defaults.string(forKey: SharedStore.Key.apnsToken),
      apnsEnvironment: PushService.shared.environment,
      widgetPushToken: SharedStore.defaults.string(forKey: ListsWidgetPush.tokenKey),
      permissions: ["push": await PushService.shared.permission()],
      turnOn: turnOn,
      builtAt: AppIdentity.builtAt,
    )
    do {
      let settings = try await APIClient.shared.patch("api/ios/device", body: body, as: Settings.self)
      SharedStore.save(settings.features.sorted(), key: SharedStore.Key.features)
      // None for an account that follows the device.
      SharedStore.defaults.set(settings.darkMode, forKey: SharedStore.Key.darkMode)
      if let opensTo = settings.preferences?.opensTo {
        OpensTo.setting = opensTo
      }
    } catch {
      ActivityLog.add("Device sync failed: \(error.localizedDescription)")
    }
  }
}
