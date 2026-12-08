import Foundation

/// Where the app opens from its icon, as set on the device page (AppDevices::ListOpensTo): blank
/// for wherever it was left, `lists` for every list, or `list:<id>` for one.
enum OpensTo {
  /// How long the app has to be away before coming back counts as opening it again. Shorter, and
  /// a quick look at another app would lose the list being worked on.
  static let awayLimit: TimeInterval = 5 * 60
  /// How long away before coming back puts the cursor in the list's field, ready for the next item.
  /// Shorter, and a quick switch away and back would bring up a keyboard nobody asked for.
  static let focusLimit: TimeInterval = 60

  private static let settingKey = "opens_to"
  private static let lastPathKey = "last_path"

  static var setting: String {
    get { SharedStore.defaults.string(forKey: settingKey) ?? "" }
    set { SharedStore.defaults.set(newValue, forKey: settingKey) }
  }

  /// The lists page showing when the app was last used, kept for "Where it was left" after the
  /// app has been closed.
  static var lastPath: String? {
    get { SharedStore.defaults.string(forKey: lastPathKey) }
    set { SharedStore.defaults.set(newValue, forKey: lastPathKey) }
  }

  /// The page the setting names, or nil for wherever it was left.
  static var fixedPath: String? {
    if setting == "lists" { return AppModel.indexPath }
    guard setting.hasPrefix("list:"), let id = Int(setting.dropFirst("list:".count)) else { return nil }
    return "\(AppModel.indexPath)/\(id)"
  }

  /// The page a cold start opens.
  static var startPath: String {
    fixedPath ?? lastPath ?? AppModel.indexPath
  }

  static func forget() {
    SharedStore.defaults.removeObject(forKey: settingKey)
    SharedStore.defaults.removeObject(forKey: lastPathKey)
  }
}
