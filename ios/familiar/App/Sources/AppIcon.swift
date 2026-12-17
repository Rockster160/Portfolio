import Foundation
#if os(iOS)
import UIKit
#endif

/// The home-screen icon wears a pet: the one in the chat or hearth this device opens to, otherwise
/// the person's own Familiar (the server works out which). Byte is the app's own icon; every other
/// pet's ships in the app as `AppIcon-<theme>`, so a pet without one stays Byte.
///
/// iOS only switches while the app is in front, and says so with an alert each time, so it's
/// asked only when the pet actually changed. The Mac keeps the one icon.
@MainActor
enum AppIcon {
  static func wear(_ theme: String?) {
    #if os(iOS)
    let app = UIApplication.shared
    guard let theme, app.supportsAlternateIcons, app.applicationState == .active else { return }
    let name = available.contains("AppIcon-\(theme)") ? "AppIcon-\(theme)" : nil
    guard app.alternateIconName != name else { return }
    app.setAlternateIconName(name) { error in
      if let error { ActivityLog.add("App icon not changed: \(error.localizedDescription)") }
    }
    #endif
  }

  #if os(iOS)
  /// The alternate icons built into this copy of the app.
  private static var available: Set<String> {
    let keys = ["CFBundleIcons", "CFBundleIcons~ipad"]
    let names = keys.flatMap { key -> [String] in
      let icons = Bundle.main.object(forInfoDictionaryKey: key) as? [String: Any]
      let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
      return alternates.map { Array($0.keys) } ?? []
    }
    return Set(names)
  }
  #endif
}
