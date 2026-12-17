#if os(iOS)
import UIKit
#else
import AppKit
#endif
import UserNotifications
import WidgetKit

#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    UNUserNotificationCenter.current().setNotificationCategories(NotificationActions.baseCategories)
    BackgroundWork.register()
    FeatureManager.shared.resumeEnabledFeatures()
    if Session.isSignedIn {
      PushService.shared.register()
      // Recorded notes still on the phone go up even when iOS woke the app in the background.
      Task { await VoicePieceUploads.shared.flush() }
    }
    WatchLink.shared.start()
    return true
  }

  // MARK: Push registration

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PushService.shared.didRegister(deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    ActivityLog.add("Push registration failed: \(error.localizedDescription)")
  }

  /// Silent pushes: dismissals, badge corrections, timers to ring, widgets to refresh, and a nudge
  /// to send anything still queued.
  func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    Task {
      await PushService.shared.handleBackground(userInfo)
      completionHandler(.newData)
    }
  }

  func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
    BackgroundUploader.shared.reconnect(identifier: identifier, completion: completionHandler)
  }

  // MARK: Quick actions

  func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    if let item = options.shortcutItem { QuickActions.pending = item }
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
  func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
    Task {
      await QuickActions.perform(shortcutItem)
      completionHandler(true)
    }
  }
}
#else
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    UNUserNotificationCenter.current().setNotificationCategories(NotificationActions.baseCategories)
    FeatureManager.shared.resumeEnabledFeatures()
    if Session.isSignedIn {
      PushService.shared.register()
      Task { await VoicePieceUploads.shared.flush() }
    }
  }

  /// The Mac app keeps running with its window closed, so a call is still noticed and a push still
  /// lands; the Dock icon brings the window back.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// Clicking the Dock icon with the window closed opens it again.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows { AppModel.shared.showWindow() }
    return true
  }

  /// What the phone does on coming to the front, and the page told whether it's being looked at:
  /// only a page in front marks a thread read, which takes its notifications off the other devices.
  @MainActor
  func applicationDidBecomeActive(_ notification: Notification) {
    AppModel.shared.shell.emit("familiar:active", detail: ["active": true])
    AppModel.shared.didBecomeActive()
  }

  @MainActor
  func applicationDidResignActive(_ notification: Notification) {
    AppModel.shared.shell.emit("familiar:active", detail: ["active": false])
  }

  /// The page keeps sending its own queue while another app is in front, so its copies are only
  /// handed over when it can't any more.
  @MainActor
  func applicationWillTerminate(_ notification: Notification) {
    Outbox.releaseHeld()
  }

  @MainActor
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    QuickActions.dockMenu()
  }

  // MARK: Push registration

  func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PushService.shared.didRegister(deviceToken)
  }

  func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    ActivityLog.add("Push registration failed: \(error.localizedDescription)")
  }

  /// Silent pushes: dismissals, badge corrections, widgets to refresh, and a nudge to send anything
  /// still queued.
  func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
    Task { await PushService.shared.handleBackground(userInfo) }
  }
}
#endif

// MARK: Notifications

extension AppDelegate: UNUserNotificationCenterDelegate {
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    let info = notification.request.content.userInfo
    NotificationLedger.record(identifier: notification.request.identifier, userInfo: info)
    if let timerId = info["cancel_timer"] as? Int {
      AlarmIds.cancel(timerId: timerId)
      return [.list]
    }
    // A Message for the conversation already on screen doesn't need a banner over it.
    // The Mac's delegate is called off the main thread, the phone's on it.
    let showingFamiliar = await MainActor.run { AppModel.shared.isShowingFamiliar }
    if (info["channel"] as? String) == "familiar", showingFamiliar {
      return [.list]
    }
    return [.banner, .list, .sound]
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    await NotificationResponder.handle(response)
  }
}

/// What happens when a notification, or one of its buttons, is pressed.
enum NotificationResponder {
  @MainActor
  static func handle(_ response: UNNotificationResponse) async {
    let content = response.notification.request.content
    let info = content.userInfo
    let actionId = response.actionIdentifier

    if actionId == UNNotificationDefaultActionIdentifier {
      if let raw = info["url"] as? String {
        AppModel.shared.open(urlString: raw)
      } else if (info["channel"] as? String) == "familiar" {
        AppModel.shared.route = .familiar(conversationId: info["conversation_id"] as? Int)
      }
      return
    }
    if actionId == UNNotificationDismissActionIdentifier { return }

    if actionId == "reply", let text = (response as? UNTextInputNotificationResponse)?.userText {
      Outbox.enqueue(OutboxItem(kind: .familiar, text: text, data: .object(["conversation_id": JSONValue(info["conversation_id"])]), source: "notification"))
      await Outbox.flush()
      return
    }
    if actionId == ActionRunner.sendLaterAction {
      await ActionRunner.sendLater(info)
      return
    }
    if actionId == "mark_read" {
      Outbox.enqueue(OutboxItem(kind: .invoke, key: "ios_notification_action", data: .object([
        "action": .string("mark_read"),
        "tag": JSONValue(info["tag"]),
        "conversation_id": JSONValue(info["conversation_id"]),
      ]), source: "notification"))
      await Outbox.flush()
      return
    }

    // A dynamic button: answer whatever the notification was asking.
    let specs = NotificationActions.parse(info["actions"]) ?? []
    let spec = specs.first { $0.id == actionId }
    let typed = (response as? UNTextInputNotificationResponse)?.userText
    var data: [String: JSONValue] = [
      "action": .string(actionId),
      "title": JSONValue(spec?.title),
      "value": JSONValue(typed ?? spec?.value ?? actionId),
      "tag": JSONValue(info["tag"]),
      "channel": JSONValue(info["channel"]),
    ]
    if let answer = info["answer"] as? [String: Any] {
      for (key, value) in answer { data[key] = JSONValue(value) }
    }
    if let buttonAction = (info["button_actions"] as? [String: Any])?[actionId],
       let json = try? JSONSerialization.data(withJSONObject: buttonAction),
       let action = try? SharedStore.decoder.decode(ButtonAction.self, from: json) {
      switch await ActionRunner.run(action, typed: typed, source: "notification") {
      case .open(let url): AppModel.shared.handle(url: url)
      case .failed(let notSent): await ActionRunner.notify(notSent, title: spec?.title ?? content.title)
      case .queued, .replied: break
      }
      return
    }
    Outbox.enqueue(OutboxItem(kind: .answer, text: spec?.title ?? typed, data: .object(data), source: "notification"))
    await Outbox.flush()
    if spec?.foreground == true, let raw = info["url"] as? String {
      AppModel.shared.open(urlString: raw)
    }
  }
}
