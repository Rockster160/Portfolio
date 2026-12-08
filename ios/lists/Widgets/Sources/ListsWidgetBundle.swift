import AppIntents
import SwiftUI
import WidgetKit

@main
struct ListsWidgetBundle: WidgetBundle {
  var body: some Widget {
    // The order the widget gallery lists them in.
    ListsWidget()
    ListItemsWidget()
    ListAccessoryWidget()
    if #available(iOS 18.2, *) {
      OpenListControl()
    }
  }
}

/// Lets the server reload the widgets the moment a list changes, instead of each waiting for its
/// next timeline. The token goes to the server on the device record. Before iOS 26 a silent push
/// to the app does it instead.
@available(iOS 26, *)
struct ListsWidgetPushHandler: WidgetPushHandler {
  init() {}

  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    let token = pushInfo.token.map { String(format: "%02x", $0) }.joined()
    SharedStore.defaults.set(token, forKey: ListsWidgetPush.tokenKey)
    Task {
      _ = try? await APIClient.shared.patch("api/ios/device", body: ["widget_push_token": token], as: JSONValue.self)
    }
  }
}

extension WidgetConfiguration {
  /// Reloads when the server pushes, where iOS can (26 on).
  func reloadsOnPush() -> some WidgetConfiguration {
    if #available(iOS 26, *) { return pushHandler(ListsWidgetPushHandler.self) }
    return self
  }
}

/// What every Lists widget draws from: the person's lists, fetched on each timeline with the
/// device's sign-in, or the last copy kept when there's no signal.
struct ListsSnapshot {
  var lists: [ListSummary]
  var stale: Bool
  var signedIn: Bool

  static let sample = ListsSnapshot(
    lists: [
      ListSummary(id: 1, name: "Groceries", icon: "cart", unchecked: 6),
      ListSummary(id: 2, name: "Hardware", icon: "hammer", unchecked: 2),
      ListSummary(id: 3, name: "Packing", icon: "suitcase", unchecked: 0),
      ListSummary(id: 4, name: "Gifts", icon: "gift", unchecked: 3),
    ],
    stale: false,
    signedIn: true,
  )

  /// Each timeline is also a chance to send what the app couldn't: changes left on the phone when
  /// the app was swiped away go out here, beside the fetch.
  static func load() async -> ListsSnapshot {
    guard Session.isSignedIn else { return ListsSnapshot(lists: [], stale: false, signedIn: false) }
    async let sent = Outbox.flush()
    let (lists, stale) = await ListCatalog.current()
    _ = await sent
    return ListsSnapshot(lists: lists, stale: stale, signedIn: true)
  }

  /// The lists picked for a widget, in the order picked; with none picked, the first ones in the
  /// person's own order.
  func picked(_ entities: [ListEntity]?, count: Int) -> [ListSummary] {
    guard let entities, !entities.isEmpty else { return Array(lists.prefix(count)) }
    let byId = Dictionary(lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return Array(entities.compactMap { byId[$0.id] }.prefix(count))
  }
}

enum ListIcon {
  /// A list's icon when a widget can draw it (a site `ti-*` glyph, an SF Symbol or an emoji), and
  /// a plain list glyph when it can't.
  static func drawable(_ icon: String?) -> String {
    guard let icon = icon?.trimmingCharacters(in: .whitespaces), !icon.isEmpty else { return fallback }
    if IconFont.glyph(icon) != nil || icon.hasPrefix("sf:") || IconFont.isSymbol(icon) { return icon }
    let emoji = icon.count <= 2 && icon.unicodeScalars.contains { $0.properties.isEmojiPresentation }
    return emoji ? icon : fallback
  }

  static let fallback = "list.bullet"
}
