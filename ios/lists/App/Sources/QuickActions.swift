import UIKit

/// The app icon's long-press menu: the lists picked for it on the device page, or, with none
/// picked, the lists opened most recently. Each opens its list.
@MainActor
enum QuickActions {
  static let limit = 4

  /// Fetches the person's lists, then redraws the menu from them.
  static func refresh() async {
    _ = try? await ListCatalog.refresh()
    apply()
  }

  /// Redraws the menu from the lists kept on the phone.
  static func apply() {
    guard Session.isSignedIn else {
      UIApplication.shared.shortcutItems = []
      return
    }
    let lists = ListCatalog.cached
    var shown = ListCatalog.menu(lists)
    if shown.isEmpty {
      shown = ListRecents.all.map { recent in
        lists.first { $0.id == recent.id } ?? ListSummary(id: recent.id, name: recent.name)
      }
    }
    UIApplication.shared.shortcutItems = shown.prefix(limit).map { list in
      UIApplicationShortcutItem(
        type: "list",
        localizedTitle: list.name,
        localizedSubtitle: nil,
        icon: UIApplicationShortcutIcon(systemImageName: symbol(list.icon)),
        userInfo: ["url": list.link.absoluteString as NSString],
      )
    }
  }

  /// The menu only draws SF Symbols, so a list's icon shows when it is one and a plain list
  /// glyph stands in otherwise.
  private static func symbol(_ icon: String?) -> String {
    let name = icon.map { $0.hasPrefix("sf:") ? String($0.dropFirst(3)) : $0 } ?? ""
    return !name.isEmpty && UIImage(systemName: name) != nil ? name : "list.bullet"
  }

  static func url(_ item: UIApplicationShortcutItem) -> URL? {
    (item.userInfo?["url"] as? String).flatMap(URL.init(string:))
  }

  static func perform(_ item: UIApplicationShortcutItem) {
    guard let url = url(item) else { return }
    AppModel.shared.handle(url: url)
  }
}
