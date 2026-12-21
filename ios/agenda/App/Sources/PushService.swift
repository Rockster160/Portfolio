import UserNotifications
import WidgetKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native push: hands the token to the server and carries out the silent instructions it sends
/// (settings changed, widgets to redraw, a task to run). Invitations are alert pushes, answered
/// through `Invitation`.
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

  /// What the system allows, as the server files it.
  func permission() async -> String {
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .authorized, .provisional, .ephemeral: return "granted"
    case .denied: return "denied"
    default: return "undetermined"
    }
  }

  /// Every signed-in device has a push token, so the site reaches it with silent pushes (an event
  /// changed, widgets to redraw) even with notifications off.
  func register() {
    Task { @MainActor in
      #if os(macOS)
      NSApplication.shared.registerForRemoteNotifications()
      #else
      UIApplication.shared.registerForRemoteNotifications()
      #endif
    }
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
    if flag("reload_widgets") || flag("refresh_catalog") {
      WidgetCenter.shared.reloadAllTimelines()
    }
    if let task = info["device_task"] as? String {
      await DeviceTasks.run(task)
    }
    await Outbox.flush()
  }
}

/// Keeps the server's copy of this device current (its tokens, what the system allows) and takes
/// back what the site says about it.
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
  }

  static func push(turnOn: [String] = []) async {
    guard Session.isSignedIn else { return }
    let (deviceName, kind, model, osVersion) = await MainActor.run {
      (DeviceKind.deviceName, DeviceKind.current, DeviceKind.model, DeviceKind.osVersion)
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
      widgetPushToken: SharedStore.defaults.string(forKey: AgendaWidgetPush.tokenKey),
      permissions: ["push": await PushService.shared.permission()],
      turnOn: turnOn,
      builtAt: AppIdentity.builtAt,
    )
    do {
      let settings = try await APIClient.shared.patch("api/ios/device", body: body, as: Settings.self)
      SharedStore.save(settings.features.sorted(), key: SharedStore.Key.features)
      // None for an account that follows the device.
      SharedStore.defaults.set(settings.darkMode, forKey: SharedStore.Key.darkMode)
    } catch {
      ActivityLog.add("Device sync failed: \(error.localizedDescription)")
    }
  }
}
