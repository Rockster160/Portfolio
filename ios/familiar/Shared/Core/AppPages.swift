import Foundation

/// Familiar's own pages in the shared web view (`WebShell`), and what those pages can read about the
/// app. Every app that uses `WebShell` has an `AppPages` of its own.
enum AppPages {
  /// Set on `window` before a page's scripts run.
  static let nativeGlobal = "FamiliarNative"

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

  /// The kind of Familiar page a link is: the chat at the root of Familiar's subdomain (or `/familiar`, which
  /// redirects there), a hearth, or the kiosk. Nil for every other page.
  static func familiarPage(_ url: URL) -> String? {
    guard WebShell.isSite(url), let host = url.host else { return nil }
    let onFamiliar = host == "familiar.\(AppIdentity.serverURL.host ?? "")"
    let path = url.path
    if (onFamiliar && (path.isEmpty || path == "/")) || path == "/familiar" { return "chat" }
    if (onFamiliar && path.hasPrefix("/hearth")) || path == "/familiar/hearth" { return path }
    if (onFamiliar && path.hasPrefix("/kiosk")) || path == "/familiar/kiosk" { return "kiosk" }
    return nil
  }

  /// The Familiar page this device opens to (Opens to): the chat, any thread of it, or one hearth,
  /// which the server keeps as `hearth:<id>`.
  static var homePage: String {
    let opensTo = Preferences.current.opensTo
    guard opensTo.hasPrefix("hearth:") else { return "chat" }
    return "/hearth/\(opensTo.dropFirst("hearth:".count))"
  }

  /// The app's own screens: the Familiar page it opens to, and the app's login, settings, hot links
  /// and queue. They're served on either host, since a link on a Familiar page resolves against its
  /// subdomain.
  static func isAppPage(_ url: URL) -> Bool {
    guard WebShell.isSite(url) else { return false }
    if familiarPage(url) == homePage { return true }
    let path = url.path
    return path.hasPrefix("/app/") || path == "/account/app_devices" || path.hasPrefix("/account/app_devices/")
      || path.hasPrefix("/api/ios/")
  }

  /// A page whose own script may bring the keyboard up as it opens: the quick prompt.
  static func opensKeyboard(_ url: URL) -> Bool {
    url.path == "/app/compose"
  }
}
