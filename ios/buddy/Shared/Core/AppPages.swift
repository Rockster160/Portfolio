import Foundation

/// Buddy's own pages in the shared web view (`WebShell`), and what those pages can read about the
/// app. Every app that uses `WebShell` has an `AppPages` of its own.
enum AppPages {
  /// Set on `window` before a page's scripts run.
  static let nativeGlobal = "BuddyNative"

  /// Which phone this is and which features are on.
  static var nativeInfo: [String: Any] {
    [
      "platform": "ios",
      "mac": ProcessInfo.processInfo.isMacCatalystApp,
      // A field the page focuses takes typing as fully as one clicked into (`FocusPolicy`).
      "scriptFocusTypes": ProcessInfo.processInfo.isMacCatalystApp,
      "deviceId": Session.current?.deviceId ?? NSNull(),
      "features": Feature.enabled.map(\.rawValue).sorted(),
    ]
  }

  /// The kind of Buddy page a link is: the chat at the root of Buddy's subdomain (or `/byte`, which
  /// redirects there), a board, or the kiosk. Nil for every other page.
  static func buddyPage(_ url: URL) -> String? {
    guard WebShell.isSite(url), let host = url.host else { return nil }
    let onBuddy = host == "byte.\(AppIdentity.serverURL.host ?? "")"
    let path = url.path
    if (onBuddy && (path.isEmpty || path == "/")) || path == "/byte" { return "chat" }
    if (onBuddy && path.hasPrefix("/board")) || path == "/byte/board" { return path }
    if (onBuddy && path.hasPrefix("/kiosk")) || path == "/byte/kiosk" { return "kiosk" }
    return nil
  }

  /// The Buddy page this device opens to (Opens to): the chat, any thread of it, or one board.
  static var homePage: String {
    let opensTo = Preferences.current.opensTo
    guard opensTo.hasPrefix("board:") else { return "chat" }
    return "/board/\(opensTo.dropFirst("board:".count))"
  }

  /// The app's own screens: the Buddy page it opens to, and the app's login, settings, hot links
  /// and queue. They're served on either host, since a link on a Buddy page resolves against its
  /// subdomain.
  static func isAppPage(_ url: URL) -> Bool {
    guard WebShell.isSite(url) else { return false }
    if buddyPage(url) == homePage { return true }
    let path = url.path
    return path.hasPrefix("/app/") || path == "/account/app_devices" || path.hasPrefix("/account/app_devices/")
      || path.hasPrefix("/api/ios/")
  }

  /// A page whose own script may bring the keyboard up as it opens: the quick prompt.
  static func opensKeyboard(_ url: URL) -> Bool {
    url.path == "/app/compose"
  }
}
