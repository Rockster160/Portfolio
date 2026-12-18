import Foundation

/// `ardesian-calendar://open?path=<page>` links, which widgets open the app through. Named for
/// Familiar's own so its agenda widget (`AgendaWidget.swift`, shared with Familiar) links here.
enum DeepLink {
  static func web(_ path: String) -> URL {
    var components = URLComponents()
    components.scheme = AppIdentity.urlScheme
    components.host = "open"
    components.queryItems = [URLQueryItem(name: "path", value: path)]
    return components.url!
  }

  /// The page a link in the app's scheme names, absolute or not. Nil for any other link.
  static func page(for url: URL) -> URL? {
    guard url.scheme == AppIdentity.urlScheme else { return nil }
    let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value
    return URL(string: path ?? "/", relativeTo: AppIdentity.serverURL)?.absoluteURL
  }
}

/// Where the widget extension keeps its push token (iOS 26), which the app sends with the rest of
/// the device.
enum CalendarWidgetPush {
  static let tokenKey = "widget_push_token"
}
