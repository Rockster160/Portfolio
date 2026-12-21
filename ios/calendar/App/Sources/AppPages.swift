import Foundation

/// The Calendar app's own pages in the shared web view (`WebShell`), and what they can read about
/// the app before their scripts run.
enum AppPages {
  /// Set on `window` before a page's scripts run.
  static let nativeGlobal = "CalendarNative"

  /// Which kind of device this is and which device it's signed in as.
  @MainActor
  static var nativeInfo: [String: Any] {
    [
      "platform": DeviceKind.current.platform,
      "deviceId": Session.current?.deviceId ?? NSNull(),
    ]
  }

  /// Agenda's pages, the app's sign-in and device pages, and the API. Every other page opens in
  /// Safari or its own app.
  static func isAppPage(_ url: URL) -> Bool {
    guard WebShell.isSite(url) else { return false }
    let path = url.path
    return appPrefixes.contains { path == $0 || path.hasPrefix("\($0)/") }
      || path.hasPrefix("/account/app_devices") || path.hasPrefix("/api/ios/")
  }

  private static let appPrefixes = [
    "/agenda", "/calendar", "/app", "/support/agenda", "/privacy-policy/agenda",
  ]

  /// No calendar page brings the keyboard up as it opens; a field shows it when it's tapped.
  static func opensKeyboard(_ url: URL) -> Bool {
    false
  }
}
