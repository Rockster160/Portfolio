import BackgroundTasks
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    // Registered before any invitation can arrive, since one shown without its category has no
    // buttons.
    center.setNotificationCategories([Invitation.notificationCategory])
    BackgroundWork.register()
    if Session.isSignedIn { PushService.shared.register() }
    return true
  }

  // MARK: Push

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PushService.shared.didRegister(deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    ActivityLog.add("Push registration failed: \(error.localizedDescription)")
  }

  func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    Task {
      await PushService.shared.handleBackground(userInfo)
      completionHandler(.newData)
    }
  }

  /// The system relaunched the app to report on answers it was sending in the background.
  func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
    BackgroundUploader.shared.reconnect(identifier: identifier, completion: completionHandler)
  }

  // MARK: Launch

  /// A quick action or a link that launched the app names the page it opens to, before the first
  /// page loads.
  func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let url = options.shortcutItem.flatMap(QuickActions.url) ?? options.urlContexts.first?.url
    MainActor.assumeIsolated { LaunchTarget.url = url }
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }

  // MARK: Notifications

  /// `.badge` is what lets the icon count land while the app is open; without it iOS drops the
  /// push's badge.
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound, .badge]
  }

  /// A tap opens the page the notification names; a button answers it without opening the app.
  @MainActor
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    switch response.actionIdentifier {
    case UNNotificationDefaultActionIdentifier:
      guard let raw = info["url"] as? String,
            let url = URL(string: raw, relativeTo: AppIdentity.serverURL)?.absoluteURL else { return }
      AppModel.shared.handle(url: url)
    case UNNotificationDismissActionIdentifier:
      return
    default:
      await Invitation.answer(response.actionIdentifier, info: info)
    }
  }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
  func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
    MainActor.assumeIsolated { QuickActions.perform(shortcutItem) }
    completionHandler(true)
  }
}

/// Whatever the background session hasn't delivered yet goes out the next time the system gives
/// the app a moment with a network. A backstop behind the background session itself.
enum BackgroundWork {
  static let flushId = "com.ardesian.calendar.flush"

  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: flushId, using: nil) { task in
      let work = Task {
        await Outbox.flush()
        task.setTaskCompleted(success: Outbox.pendingCount == 0)
      }
      task.expirationHandler = { work.cancel() }
    }
  }

  static func schedule() {
    guard Outbox.pendingCount > 0 else { return }
    let flush = BGProcessingTaskRequest(identifier: flushId)
    flush.requiresNetworkConnectivity = true
    try? BGTaskScheduler.shared.submit(flush)
  }
}
