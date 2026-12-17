#if os(iOS)
import ActivityKit
import BackgroundTasks
import UIKit
#else
import AppKit
#endif
import Contacts
import CoreBluetooth
import CoreLocation
import EventKit
import UserNotifications
import WidgetKit

/// Features are switched on the site; this starts and stops whatever the server's latest settings
/// changed, and does the one thing only the phone can: ask iOS for a permission.
@MainActor
final class FeatureManager {
  static let shared = FeatureManager()

  private(set) var enabled: Set<Feature> = Feature.enabled

  func isOn(_ feature: Feature) -> Bool { enabled.contains(feature) }

  /// The server's settings, as just fetched. Options can change while a feature stays on, so the
  /// ones that read them are restarted too.
  ///
  /// Settings that come back the same, as they almost always do, change nothing here: restarting
  /// location, the Siri phrases and the widgets each time is main-thread work, and a launch fetches
  /// the settings more than once.
  func apply(features: Set<Feature>, preferences: Preferences, hotLinks: [HotLink], watchOnly: [HotLink], places: HotLink.Places) {
    let before = enabled
    let preferencesChanged = preferences != Preferences.current
    let linksChanged = hotLinks != HotLink.all || watchOnly != HotLink.watchOnly || places != HotLink.places
    guard features != before || preferencesChanged || linksChanged else { return }

    enabled = features
    Feature.enabled = features
    Preferences.current = preferences
    HotLink.all = hotLinks
    HotLink.watchOnly = watchOnly
    HotLink.places = places
    for feature in features.subtracting(before) { start(feature) }
    for feature in before.subtracting(features) { stop(feature) }
    if preferencesChanged, features.contains(.location), before.contains(.location) { LocationService.shared.start() }
    QuickActions.refresh()
    WatchLink.shared.update()
    // Siri learns hot link and ritual names only when told the list changed. Being told sends it
    // asking every picker for its suggestions, so it's told only then.
    if linksChanged { FamiliarShortcuts.updateAppShortcutParameters() }
    WidgetCenter.shared.reloadAllTimelines()
  }

  /// Asked from a page in the app ("Allow on this iPhone"). The server hears it was asked for
  /// either way: allowed, it switches on and its settings come back with it; not yet, it waits,
  /// and switches on at whichever sync first reports it allowed.
  ///
  /// Said before asking too: macOS quits the app to apply some permissions (screen and audio
  /// recording), and one asked for then would otherwise be forgotten.
  func requestPermission(_ feature: Feature) async -> PermissionState {
    await DeviceSync.push(turnOn: [feature])
    _ = await permit(feature)
    let state = await Permissions.state(feature)
    await DeviceSync.push(turnOn: [feature])
    return state
  }

  /// One of the phone's own tasks, from a page in the app or a push from the site.
  func run(task: String) async {
    switch task {
    case "send_battery": BatteryMonitor.shared.report(force: true)
    case "check_workouts": await HealthService.shared.sendNewWorkouts()
    case "sync_calendar": await NativeSync.shared.syncCalendar()
    case "resend_calendar":
      NativeSync.shared.reset("calendar")
      await NativeSync.shared.syncCalendar()
    case "sync_reminders": await NativeSync.shared.syncReminders()
    case "sync_contacts": await NativeSync.shared.syncContacts()
    case "resend_contacts":
      NativeSync.shared.reset("contacts")
      await NativeSync.shared.syncContacts()
    case "refresh_widgets": WidgetCenter.shared.reloadAllTimelines()
    case "test_live_activity": Task { await TimerSync.startTest() }
    default: ActivityLog.add("Unknown device task: \(task)")
    }
  }

  private func permit(_ feature: Feature) async -> Bool {
    switch feature {
    case .push, .actionableNotifications:
      return await PushService.shared.enable()
    case .liveActivities:
      #if os(macOS)
      return false
      #else
      return ActivityAuthorizationInfo().areActivitiesEnabled
      #endif
    case .alarms:
      return await AlarmBridge.requestAuthorization()
    case .location:
      return LocationService.allowed(await LocationService.shared.requestAlways())
    case .health:
      return await HealthService.shared.requestAuthorization()
    case .calendar:
      return await NativeSync.shared.requestCalendar()
    case .reminders:
      return await NativeSync.shared.requestReminders()
    case .contacts:
      return await NativeSync.shared.requestContacts()
    case .bluetoothBattery:
      return await BatteryMonitor.shared.requestBluetooth()
    case .calls:
      return await CallWatcher.requestAccess()
    case .battery, .hotLinks, .widgets, .quickCommands, .share:
      return true
    }
  }

  private func start(_ feature: Feature) {
    switch feature {
    case .push, .actionableNotifications:
      PushService.shared.register()
    case .liveActivities, .alarms:
      Task { await TimerSync.reconcile() }
    case .hotLinks:
      QuickActions.refresh()
    case .battery:
      BatteryMonitor.shared.start()
    case .bluetoothBattery:
      BatteryMonitor.shared.startAccessories()
    case .calls:
      CallWatcher.shared.start()
    case .location:
      LocationService.shared.start()
    case .health:
      HealthService.shared.start()
      Task { await HealthService.shared.sendNewWorkouts() }
    case .calendar, .reminders, .contacts:
      NativeSync.shared.startObserving()
      Task { await syncAll(reason: "enabled") }
    case .widgets, .quickCommands, .share:
      break
    }
    BackgroundWork.schedule()
  }

  private func stop(_ feature: Feature) {
    switch feature {
    case .push:
      AppPlatform.unregisterForPush()
    case .liveActivities:
      #if !os(macOS)
      Task {
        for activity in Activity<TimerActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
      }
      #endif
    case .alarms:
      Task { await AlarmBridge.cancelMissing(keeping: []) }
    case .hotLinks:
      QuickActions.refresh()
    case .battery:
      BatteryMonitor.shared.stop()
    case .bluetoothBattery:
      BatteryMonitor.shared.stopAccessories()
    case .calls:
      CallWatcher.shared.stop()
    case .location:
      LocationService.shared.stop()
    case .health:
      HealthService.shared.stop()
    case .calendar:
      NativeSync.shared.reset("calendar")
    case .reminders:
      NativeSync.shared.reset("reminders")
    case .contacts:
      NativeSync.shared.reset("contacts")
    case .actionableNotifications, .widgets, .quickCommands, .share:
      break
    }
  }

  /// Everything that was on last time starts again at launch — including a relaunch by iOS for a
  /// location event or a background upload, when there's no UI at all.
  nonisolated func resumeEnabledFeatures() {
    Task { @MainActor in
      TimerSync.observeTokens()
      for feature in enabled { start(feature) }
      await Outbox.flush()
    }
  }

  /// One pass that brings everything up to date, used on foreground, background refresh and a
  /// server "sync" push alike.
  func syncAll(reason: String) async {
    guard Session.isSignedIn else { return }
    await Outbox.flush()
    if isOn(.battery) { BatteryMonitor.shared.report(force: reason == "refresh") }
    if isOn(.bluetoothBattery) { BatteryMonitor.shared.readAccessories() }
    if isOn(.health) {
      await HealthService.shared.sendNewWorkouts()
      await HealthService.shared.sendDailyTotals()
    }
    if isOn(.calendar) { await NativeSync.shared.syncCalendar() }
    if isOn(.reminders) { await NativeSync.shared.syncReminders() }
    if isOn(.contacts) { await NativeSync.shared.syncContacts() }
    if isOn(.liveActivities) || isOn(.alarms) { await TimerSync.reconcile() }
    if isOn(.location) { LocationService.shared.refreshRegions() }
    await Outbox.flush()
  }
}

enum PermissionState: String {
  case granted
  case denied
  case undetermined
}

/// What iOS currently allows, read without asking, so the site can show which features are
/// waiting on a tap and which iOS has refused.
@MainActor
enum Permissions {
  static func state(_ feature: Feature) async -> PermissionState {
    switch feature {
    case .push:
      switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
      case .authorized, .provisional, .ephemeral: return .granted
      case .denied: return .denied
      default: return .undetermined
      }
    case .alarms:
      return AlarmBridge.authorizationState
    case .location:
      let status = LocationService.shared.manager.authorizationStatus
      if LocationService.allowed(status) { return .granted }
      return [.denied, .restricted].contains(status) ? .denied : .undetermined
    case .health:
      return await HealthService.shared.authorizationState()
    case .calendar:
      return events(EKEventStore.authorizationStatus(for: .event))
    case .reminders:
      return events(EKEventStore.authorizationStatus(for: .reminder))
    case .contacts:
      switch CNContactStore.authorizationStatus(for: .contacts) {
      case .authorized, .limited: return .granted
      case .denied, .restricted: return .denied
      default: return .undetermined
      }
    case .bluetoothBattery:
      switch CBCentralManager.authorization {
      case .allowedAlways: return .granted
      case .denied, .restricted: return .denied
      default: return .undetermined
      }
    case .calls:
      return await CallWatcher.accessState()
    case .actionableNotifications, .liveActivities, .hotLinks, .widgets, .quickCommands, .battery, .share:
      return .granted
    }
  }

  /// What this kind of device can't run at all, so the site leaves it off this device's page.
  static func unavailable() -> [Feature] {
    var missing: [Feature] = []
    if DeviceKind.current == .mac {
      missing += [.liveActivities, .alarms]
    } else {
      missing.append(.calls)
      if #unavailable(iOS 26) { missing.append(.alarms) }
    }
    if !HealthService.shared.isAvailable { missing.append(.health) }
    return missing
  }

  static func all() async -> [String: String] {
    var states: [String: String] = [:]
    for feature in Feature.allCases where feature.requiresPermission {
      states[feature.rawValue] = await state(feature).rawValue
    }
    return states
  }

  private static func events(_ status: EKAuthorizationStatus) -> PermissionState {
    switch status {
    case .fullAccess: return .granted
    case .denied, .restricted, .writeOnly: return .denied
    default: return .undetermined
    }
  }
}

/// Background refresh: the system wakes the app now and then to send anything queued and catch up
/// the syncs. A backstop behind the pushes and change notifications, never the main mechanism.
///
/// Only the phone's: the Mac app keeps running with its window closed, so it's never woken.
enum BackgroundWork {
  static let refreshId = "com.ardesian.arcana-familiar.refresh"
  static let flushId = "com.ardesian.arcana-familiar.flush"

  static func register() {
    #if os(iOS)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshId, using: nil) { task in
      schedule()
      let work = Task { @MainActor in
        await FeatureManager.shared.syncAll(reason: "refresh")
        task.setTaskCompleted(success: true)
      }
      task.expirationHandler = { work.cancel() }
    }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: flushId, using: nil) { task in
      let work = Task {
        await Outbox.flush()
        task.setTaskCompleted(success: Outbox.pendingCount == 0)
      }
      task.expirationHandler = { work.cancel() }
    }
    #endif
  }

  static func schedule() {
    #if os(iOS)
    let refresh = BGAppRefreshTaskRequest(identifier: refreshId)
    refresh.earliestBeginDate = Date().addingTimeInterval(30 * 60)
    try? BGTaskScheduler.shared.submit(refresh)
    if Outbox.pendingCount > 0 {
      let flush = BGProcessingTaskRequest(identifier: flushId)
      flush.requiresNetworkConnectivity = true
      try? BGTaskScheduler.shared.submit(flush)
    }
    #endif
  }
}

/// The hot links picked for the app icon's menu: the Home Screen's quick actions on the phone, the
/// Dock icon's menu on the Mac.
enum QuickActions {
  #if os(iOS)
  static var pending: UIApplicationShortcutItem?
  #endif

  @MainActor
  static var links: [HotLink] {
    Feature.hotLinks.isEnabled ? HotLink.links(HotLink.places.phoneMenu) : []
  }

  @MainActor
  static func refresh() {
    #if os(iOS)
    UIApplication.shared.shortcutItems = links.map { link in
      UIApplicationShortcutItem(
        type: "hot-link",
        localizedTitle: link.title,
        localizedSubtitle: link.subtitle,
        icon: UIApplicationShortcutIcon(systemImageName: link.icon),
        userInfo: ["id": link.id as NSString],
      )
    }
    #endif
  }

  @MainActor
  static func perform(id: String) async {
    guard let link = HotLink.all.first(where: { $0.id == id }) else { return }
    await AppModel.shared.run(link.pressed, title: link.title, source: "hot_link")
  }

  #if os(iOS)
  @MainActor
  static func perform(_ item: UIApplicationShortcutItem) async {
    guard let id = item.userInfo?["id"] as? String else { return }
    await perform(id: id)
  }
  #endif

  @MainActor
  static func performPending() async {
    #if os(iOS)
    guard let item = pending else { return }
    pending = nil
    await perform(item)
    #endif
  }

  #if os(macOS)
  /// Read each time the Dock icon's menu opens, so it's never behind the settings.
  @MainActor
  static func dockMenu() -> NSMenu? {
    let links = links
    guard !links.isEmpty else { return nil }
    let menu = NSMenu()
    for link in links {
      let item = NSMenuItem(title: link.title, action: #selector(DockMenuTarget.pressed(_:)), keyEquivalent: "")
      item.target = DockMenuTarget.shared
      item.representedObject = link.id
      item.image = PlatformImage.symbol(link.icon)
      menu.addItem(item)
    }
    return menu
  }
  #endif
}

#if os(macOS)
/// What a Dock menu item calls, since a menu item needs an object to send its action to.
final class DockMenuTarget: NSObject {
  static let shared = DockMenuTarget()

  @objc func pressed(_ item: NSMenuItem) {
    guard let id = item.representedObject as? String else { return }
    Task { @MainActor in await QuickActions.perform(id: id) }
  }
}
#endif
