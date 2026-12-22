import EventKit
import UserNotifications
import WidgetKit

/// Native push: asks permission, hands the token to the server, and carries out the silent
/// instructions the server sends (dismiss, badge, timers, widget refresh).
final class PushService {
  static let shared = PushService()

  var environment: String {
    #if DEBUG
    return "development"
    #else
    return "production"
    #endif
  }

  func enable() async -> Bool {
    let center = UNUserNotificationCenter.current()
    let options: UNAuthorizationOptions = [.alert, .badge, .sound, .providesAppNotificationSettings]
    let granted = (try? await center.requestAuthorization(options: options)) ?? false
    await MainActor.run { AppPlatform.registerForPush() }
    return granted
  }

  /// A push token needs no permission, only alerts do, so every signed-in phone has one: the site
  /// reaches it with silent pushes (settings changed, a task to run) even with notifications off.
  func register() {
    Task { @MainActor in AppPlatform.registerForPush() }
  }

  func didRegister(_ token: Data) {
    let hex = token.map { String(format: "%02x", $0) }.joined()
    SharedStore.defaults.set(hex, forKey: SharedStore.Key.apnsToken)
    Task { await DeviceSync.push() }
  }

  /// The silent half of the server's push contract.
  func handleBackground(_ info: [AnyHashable: Any]) async {
    let preferences = Preferences.current
    // Everything in Familiar was read: its notifications go, and a timer's, a chore's or a summons' stay.
    if info["clear_all"] as? Bool == true, preferences.pushBadges {
      let center = UNUserNotificationCenter.current()
      let read = await center.deliveredNotifications().filter { ($0.request.content.userInfo["channel"] as? String) == "familiar" }
      center.removeDeliveredNotifications(withIdentifiers: read.map(\.request.identifier))
    }
    if let tags = info["remove_tags"] as? [String], !tags.isEmpty, preferences.pushBadges {
      await NotificationLedger.remove(tags: Set(tags))
    }
    if let conversation = info["remove_conversation"], preferences.pushBadges {
      let id = "\(conversation)"
      let center = UNUserNotificationCenter.current()
      let read = await center.deliveredNotifications().filter { notification in
        notification.request.content.userInfo["conversation_id"].map { "\($0)" } == id
      }
      center.removeDeliveredNotifications(withIdentifiers: read.map(\.request.identifier))
    }
    if let badge = info["badge"] as? Int, preferences.pushBadges {
      try? await UNUserNotificationCenter.current().setBadgeCount(badge)
    }
    if let timer = info["timer"] as? [String: Any],
       let data = try? JSONSerialization.data(withJSONObject: timer),
       let decoded = try? SharedStore.decoder.decode(TimerData.self, from: data) {
      WatchLink.shared.sendTimers(decoded)
      await TimerSync.apply(decoded)
    }
    if info["timers_changed"] as? Bool == true {
      await TimerSync.reconcile()
    }
    if let title = info["locate_ping"] as? String {
      await AlarmBridge.ping(title: title)
    }
    if info["reload_widgets"] as? Bool == true {
      WidgetCenter.shared.reloadAllTimelines()
    }
    if info["refresh_catalog"] as? Bool == true {
      _ = try? await Catalog.refresh()
    }
    if info["sync"] as? Bool == true {
      await FeatureManager.shared.syncAll(reason: "push")
    }
    if info["settings"] as? Bool == true {
      await DeviceSync.push()
    }
    if let task = info["device_task"] as? String {
      await FeatureManager.shared.run(task: task)
    }
    if let style = info["call_answer"] as? String {
      // A button pressed on Familiar's question about a call this Mac noticed.
      await CallWatcher.shared.answer(style: style, device: nil, call: info["call"] as? String)
    }
    await Outbox.flush()
  }
}

/// Keeps the server's copy of this device current (tokens, what iOS allows, the calendars there
/// are to pick from) and takes back the settings chosen on the site.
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
    var pushToStartTokens: [String: String]
    var widgetPushToken: String?
    var permissions: [String: String]
    var sources: Sources
    var turnOn: [String]
    var unavailable: [String]

    /// When this build was made (`AppIdentity.builtAt`).
    var builtAt: Date?
  }

  struct Sources: Encodable {
    var calendars: [Source]
    var reminderLists: [Source]
  }

  struct Source: Encodable {
    var id: String
    var title: String
    var color: String
  }

  struct Settings: Decodable {
    var features: [String]
    var preferences: Preferences
    var hotLinks: [HotLink]
    var hotLinkPlaces: HotLink.Places?
    var hotLinkFolders: [HotLink]?
    /// Folders and voice links: the links only the watch runs.
    var hotLinkWatchOnly: [HotLink]?
    var darkMode: Bool?
    var appIcon: String?
  }

  @MainActor private static var current: Task<Void, Never>?
  @MainActor private static var following: Task<Void, Never>?
  @MainActor private static var followingTurnOn: Set<Feature> = []

  /// One sync at a time. A launch asks from several places at once (coming to the front, the push
  /// token arriving, the Live Activity token, the page opening); one asked for while another is
  /// out waits for a single sync after it, which carries every feature they asked to turn on and
  /// whatever changed meanwhile.
  @MainActor
  static func push(turnOn: [Feature] = []) async {
    guard Session.isSignedIn else { return }
    guard let current else {
      await run(turnOn: Set(turnOn))
      return
    }
    followingTurnOn.formUnion(turnOn)
    if following == nil {
      following = Task {
        await current.value
        let features = followingTurnOn
        followingTurnOn = []
        following = nil
        await run(turnOn: features)
      }
    }
    await following?.value
  }

  @MainActor
  private static func run(turnOn: Set<Feature>) async {
    let task = Task { await send(turnOn: Array(turnOn)) }
    current = task
    await task.value
    if current == task { current = nil }
  }

  private static func send(turnOn: [Feature]) async {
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
      pushToStartTokens: SharedStore.load([String: String].self, key: "push_to_start_tokens") ?? [:],
      widgetPushToken: SharedStore.defaults.string(forKey: "widget_push_token"),
      permissions: await Permissions.all(),
      sources: await MainActor.run { sources() },
      turnOn: turnOn.map(\.rawValue),
      unavailable: await Permissions.unavailable().map(\.rawValue),
      builtAt: AppIdentity.builtAt,
    )
    do {
      let settings = try await APIClient.shared.patch("api/ios/device", body: body, as: Settings.self)
      await apply(settings)
    } catch {
      ActivityLog.add("Device sync failed: \(error.localizedDescription)")
    }
  }

  @MainActor
  private static func apply(_ settings: Settings) {
    // None for an account that follows the device.
    SharedStore.defaults.set(settings.darkMode, forKey: SharedStore.Key.darkMode)
    FeatureManager.shared.apply(
      features: Set(settings.features.compactMap(Feature.init(rawValue:))),
      preferences: settings.preferences,
      hotLinks: settings.hotLinks,
      watchOnly: settings.hotLinkWatchOnly ?? settings.hotLinkFolders ?? [],
      places: settings.hotLinkPlaces ?? HotLink.Places(links: settings.hotLinks),
    )
    AppModel.shared.shell.refreshNativeInfo()
    AppIcon.wear(settings.appIcon)
    // A device page showing a feature that waits on a permission redraws it: this sync may be
    // the one that switched it on.
    AppModel.shared.shell.emit("familiar:device-synced")
  }

  /// The calendars and reminder lists on the phone, so the site can offer them by name.
  @MainActor
  private static func sources() -> Sources {
    func list(_ entity: EKEntityType) -> [Source] {
      let allowed = EKEventStore.authorizationStatus(for: entity) == .fullAccess
      guard allowed else { return [] }
      return NativeSync.shared.events.calendars(for: entity).map { calendar in
        Source(id: calendar.calendarIdentifier, title: calendar.title, color: hex(calendar.cgColor))
      }
    }
    return Sources(calendars: list(.event), reminderLists: list(.reminder))
  }

  private static func hex(_ color: CGColor?) -> String {
    guard let components = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
          components.count >= 3 else { return "#8e8e93" }
    return String(format: "#%02x%02x%02x", Int(components[0] * 255), Int(components[1] * 255), Int(components[2] * 255))
  }
}
