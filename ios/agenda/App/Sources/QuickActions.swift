#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// New event, which opens the calendar with its event form up: the app icon's long-press menu on
/// the phone, File > New Event (⌘N) and the Dock icon's menu on the Mac.
@MainActor
enum QuickActions {
  static var newEventURL: URL? {
    URL(string: "\(AppModel.indexPath)?add=1", relativeTo: AppIdentity.serverURL)?.absoluteURL
  }

  static func newEvent() {
    guard let url = newEventURL else { return }
    AppModel.shared.handle(url: url)
  }

  #if os(macOS)
  /// The Mac has no icon menu to keep current; the Dock's is built each time it opens.
  static func apply() {}
  static func clear() {}

  static func dockMenu() -> NSMenu? {
    guard Session.isSignedIn else { return nil }
    let menu = NSMenu()
    menu.addItem(DockItem(title: "New Event", action: newEvent))
    return menu
  }

  /// A Dock menu item that runs a closure, since the menu has no responder chain of its own.
  private final class DockItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, action run: @escaping () -> Void) {
      self.run = run
      super.init(title: title, action: #selector(chosen), keyEquivalent: "")
      target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func chosen() { run() }
  }
  #else
  static func apply() {
    guard Session.isSignedIn, let url = newEventURL else {
      clear()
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

  static func clear() {
    UIApplication.shared.shortcutItems = []
  }

  nonisolated static func url(_ item: UIApplicationShortcutItem) -> URL? {
    (item.userInfo?["url"] as? String).flatMap(URL.init(string:))
  }

  static func perform(_ item: UIApplicationShortcutItem) {
    guard let url = url(item) else { return }
    AppModel.shared.handle(url: url)
  }
  #endif
}
