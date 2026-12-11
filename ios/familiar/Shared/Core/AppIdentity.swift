import Foundation

/// Which app this is, read from every target's Info.plist (set from Config/Shared.xcconfig), so
/// the code under Shared/Core serves any app that lists it: the app and its extensions agree on
/// the App Group, keychain, server, URL scheme and the name pages reach the phone by.
///
/// Each fallback is the value Familiar used before these were read from Info.plist.
enum AppIdentity {
  /// What the app calls itself in the few messages written by the phone rather than the site.
  static let name = infoString("AppName", fallback: "Arcana Familiar")
  static let appGroup = infoString("AppGroup", fallback: "group.com.ardesian.arcana-familiar")
  static let keychainGroup = infoString("AppKeychainGroup", fallback: "")
  /// Keeps the device token apart from any other app's on the same phone.
  static let keychainService = infoString("AppKeychainService", fallback: "com.ardesian.arcana-familiar")
  static let bundleServerURL = infoString("AppServerURL", fallback: "https://ardesian.com")
  static let urlScheme = infoString("AppScheme", fallback: "familiar")
  /// Added to the web view's user agent and leading the API client's, which is how the server
  /// knows which app a sign-in comes from.
  static let userAgent = infoString("AppUserAgent", fallback: "ArcanaFamiliar")
  /// The message handler pages call (`window.webkit.messageHandlers.<name>`).
  static let bridgeName = infoString("AppBridgeName", fallback: "familiar")
  static let backgroundSessionPrefix = infoString(
    "AppBackgroundSessionPrefix",
    fallback: "com.ardesian.arcana-familiar.outbox",
  )

  /// The server the app talks to; a gitignored Config/Local.xcconfig points a build at a dev server.
  static let serverURL = URL(string: bundleServerURL) ?? URL(string: "https://ardesian.com")!

  /// When this build was made: the date on the app's own binary, which every build moves on, so the
  /// site can tell an install a change was waiting on has happened.
  static let builtAt: Date? = Bundle.main.executableURL.flatMap {
    try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }

  private static func infoString(_ key: String, fallback: String) -> String {
    let value = Bundle.main.object(forInfoDictionaryKey: key) as? String
    guard let value, !value.isEmpty, !value.contains("$(") else { return fallback }
    return value
  }
}
