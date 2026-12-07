import Foundation

/// One of the person's lists as `GET /api/ios/lists` describes it: enough to draw a widget button
/// or a long-press menu entry.
struct ListSummary: Codable, Equatable, Hashable, Identifiable {
  var id: Int
  var name: String
  var url: String?
  var icon: String?
  var color: String?
  var iconPngUrl: String?
  var unchecked: Int?
  /// Its place in the app icon's long-press menu (0 to 3), or nil when it isn't in it.
  var menuPosition: Int?
  /// Off when the person turned this list's count off on the device page.
  var showCount: Bool?
  var version: Int?

  var link: URL { ListLink.list(id) }

  /// How many items are left, for a widget to show, or nil when this list's count is turned off.
  var shownCount: Int? {
    showCount == false ? nil : unchecked ?? 0
  }
}

/// The person's lists, in their own order, as the server last said. Kept as a file in the App
/// Group, so widgets and their pickers draw with no signal.
enum ListCatalog {
  private static let fileName = "lists.json"

  static var cached: [ListSummary] {
    SharedStore.readFile([ListSummary].self, name: fileName) ?? []
  }

  @discardableResult
  static func refresh() async throws -> [ListSummary] {
    struct Reply: Decodable {
      var lists: [ListSummary]
    }
    let lists = try await APIClient.shared.get("api/ios/lists", as: Reply.self).lists
    SharedStore.mutateFile([ListSummary].self, name: fileName, empty: []) { $0 = lists }
    return lists
  }

  /// The server's copy when there's signal, otherwise the last one kept, and whether it's that.
  static func current() async -> (lists: [ListSummary], stale: Bool) {
    if let fresh = try? await refresh() { return (fresh, false) }
    return (cached, true)
  }

  /// The lists picked on the device page for the long-press menu, in their order.
  static func menu(_ lists: [ListSummary]) -> [ListSummary] {
    lists.filter { $0.menuPosition != nil }.sorted { ($0.menuPosition ?? 0) < ($1.menuPosition ?? 0) }
  }

  static func find(_ id: Int) -> ListSummary? {
    cached.first { $0.id == id }
  }

  static func forget() {
    SharedStore.mutateFile([ListSummary].self, name: fileName, empty: []) { $0 = [] }
  }
}

/// The lists opened most recently in the app, newest first: what the long-press menu shows when
/// none were picked for it.
enum ListRecents {
  struct Entry: Codable, Equatable {
    var id: Int
    var name: String
  }

  static let limit = 8
  private static let key = "list_recents"

  static var all: [Entry] {
    SharedStore.load([Entry].self, key: key) ?? []
  }

  static func opened(id: Int, name: String) {
    var entries = all.filter { $0.id != id }
    entries.insert(Entry(id: id, name: name), at: 0)
    SharedStore.save(Array(entries.prefix(limit)), key: key)
  }

  static func forget() {
    SharedStore.save(Optional<[Entry]>.none, key: key)
  }
}

/// Where the widget extension keeps its push token (iOS 26), which the app sends with the rest of
/// the device.
enum ListsWidgetPush {
  static let tokenKey = "widget_push_token"
}

/// `lists://` links: `lists://list/<id>` opens one list, and `lists://` the index.
enum ListLink {
  static var index: URL {
    URL(string: "\(AppIdentity.urlScheme)://")!
  }

  static func list(_ id: Int) -> URL {
    URL(string: "\(AppIdentity.urlScheme)://list/\(id)")!
  }

  /// The page a link opens: one list, or the index for anything else in the scheme.
  static func path(for url: URL) -> String? {
    guard url.scheme == AppIdentity.urlScheme else { return nil }
    guard url.host == "list" else { return "/lists" }
    let fromPath = url.pathComponents.first { $0 != "/" }
    let fromQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    guard let id = (fromPath ?? fromQuery).flatMap(Int.init) else { return "/lists" }
    return "/lists/\(id)"
  }
}
