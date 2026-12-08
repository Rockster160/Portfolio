import BackgroundTasks
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    UNUserNotificationCenter.current().delegate = self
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

  /// The system relaunched the app to report on changes it was sending in the background.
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

  /// `.badge` is what lets the icon count land while the app is open, which is when it most often
  /// changes; without it iOS drops the push's badge.
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound, .badge]
  }

  @MainActor
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          let raw = response.notification.request.content.userInfo["url"] as? String,
          let url = URL(string: raw, relativeTo: AppIdentity.serverURL)?.absoluteURL else { return }
    AppModel.shared.handle(url: url)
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
  static let flushId = "com.ardesian.lists.flush"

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
