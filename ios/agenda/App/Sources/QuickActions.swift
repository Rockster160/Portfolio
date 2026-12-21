import UIKit

/// The app icon's long-press menu: New event, which opens the calendar with its event form up.
@MainActor
enum QuickActions {
  static func apply() {
    guard Session.isSignedIn, let url = URL(string: "\(AppModel.indexPath)?add=1", relativeTo: AppIdentity.serverURL) else {
      UIApplication.shared.shortcutItems = []
      return
    }
    UIApplication.shared.shortcutItems = [
      UIApplicationShortcutItem(
        type: "new_event",
        localizedTitle: "New event",
        localizedSubtitle: nil,
        icon: UIApplicationShortcutIcon(systemImageName: "calendar.badge.plus"),
        userInfo: ["url": url.absoluteString as NSString],
      ),
    ]
  }

  nonisolated static func url(_ item: UIApplicationShortcutItem) -> URL? {
    (item.userInfo?["url"] as? String).flatMap(URL.init(string:))
  }

  static func perform(_ item: UIApplicationShortcutItem) {
    guard let url = url(item) else { return }
    AppModel.shared.handle(url: url)
  }
}
