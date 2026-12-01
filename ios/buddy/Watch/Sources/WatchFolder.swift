import Foundation

/// A hot link folder as a watch face button needs it: enough to name it and open the watch app at
/// it. The watch app writes them whenever the phone's copy arrives; the watch face reads them.
struct WatchFolder: Codable, Hashable, Identifiable {
  var id: String
  var title: String
  var icon: String

  private static let key = "watch_folders"
  private static let host = "watch-hot-links"

  static var all: [WatchFolder] {
    get {
      guard let data = defaults.data(forKey: key) else { return [] }
      return (try? JSONDecoder().decode([WatchFolder].self, from: data)) ?? []
    }
    set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
  }

  private static var defaults: UserDefaults { UserDefaults(suiteName: BuddyConfig.appGroup) ?? .standard }

  /// Opens the watch app at this folder, or at the top of its hot links for nil.
  static func url(_ folder: WatchFolder?) -> URL {
    var parts = URLComponents()
    parts.scheme = BuddyConfig.urlScheme
    parts.host = host
    parts.queryItems = folder.map { [URLQueryItem(name: "folder", value: $0.id)] }
    return parts.url!
  }

  /// The folder a URL from a watch face button opens, as a path of folder ids; nil for a URL
  /// from anywhere else.
  static func path(_ url: URL) -> [String]? {
    let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    guard parts?.host == host else { return nil }
    return (parts?.queryItems?.first { $0.name == "folder" }?.value).map { [$0] } ?? []
  }
}
