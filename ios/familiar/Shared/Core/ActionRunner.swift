import Foundation
import UserNotifications

/// Carries out a ButtonAction from whichever process was pressed: the app, a widget button, a
/// notification action, a hot link or an intent. Anything that needs the server goes through the
/// outbox, so a press is never lost to a bad connection.
enum ActionRunner {
  enum Outcome {
    /// Saved and (maybe) sent; nothing to show.
    case queued(OutboxItem)
    /// The server answered and the answer should be shown.
    case replied(String)
    /// It waited for an answer and didn't get one. Nothing was queued.
    case failed(NotSent)
    /// The app has to come to the front to finish it.
    case open(URL)
  }

  @discardableResult
  static func run(_ action: ButtonAction, typed: String? = nil, source: String) async -> Outcome {
    if let item = action.outboxItem(typed: typed, source: source) {
      guard action.inline == true else { return .queued(await queue(item)) }
      do {
        let reply = try await Outbox.sendInline(item)
        return .replied(Confirmation.delivered(item, reply: reply.response))
      } catch let notSent as NotSent {
        return .failed(notSent)
      } catch {
        return .failed(NotSent(item: item, error: .offline(error.localizedDescription)))
      }
    }
    switch action.kind {
    case .checkIn:
      return .open(DeepLink.url(host: "check-in", query: ["id": action.value]))
    case .open:
      return .open(DeepLink.url(host: "open", query: ["path": action.value ?? "/"]))
    case .url:
      return .open(URL(string: action.value ?? "") ?? DeepLink.url(host: "open", query: [:]))
    default:
      return .open(DeepLink.compose(action))
    }
  }

  private static func queue(_ item: OutboxItem) async -> OutboxItem {
    let saved = Outbox.enqueue(item)
    await Outbox.flush()
    return saved
  }

  /// A reply to a press made outside the app (a widget, a control), shown as a notification so the
  /// app never has to open to show it.
  static func notify(_ reply: String, title: String) async {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = reply
    let request = UNNotificationRequest(identifier: "reply-\(UUID().uuidString)", content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  static let notSentCategory = "not_sent"
  static let sendLaterAction = "send_later"

  /// Says loudly that a press didn't go, and why. Its Send later button is the only way it gets
  /// queued.
  static func notify(_ notSent: NotSent, title: String) async {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = notSent.localizedDescription
    content.interruptionLevel = .timeSensitive
    if notSent.canSendLater, let json = try? SharedStore.encoder.encode(notSent.item) {
      content.categoryIdentifier = notSentCategory
      content.userInfo = ["not_sent": String(data: json, encoding: .utf8) ?? ""]
    }
    let request = UNNotificationRequest(identifier: "not-sent-\(notSent.item.id.uuidString)", content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  /// The Send later button: the very press that failed, queued under its own id.
  static func sendLater(_ userInfo: [AnyHashable: Any]) async {
    guard let raw = (userInfo["not_sent"] as? String)?.data(using: .utf8),
          var item = try? SharedStore.decoder.decode(OutboxItem.self, from: raw) else { return }
    item.announce = true
    _ = await queue(item)
  }
}

/// familiar:// links. Widgets, notifications and hot links all open the app through these.
enum DeepLink {
  enum Route: Equatable {
    case home
    case familiar(conversationId: Int?)
    /// A site path shown in the app's web view.
    case web(path: String)
    case checkIn(id: String?)
    case compose(ButtonAction)
    case queue
    case settings
    case feature(Feature)
    case hotLink(String)
  }

  static func url(host: String, query: [String: String?]) -> URL {
    var components = URLComponents()
    components.scheme = AppIdentity.urlScheme
    components.host = host
    let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
    if !items.isEmpty { components.queryItems = items }
    return components.url!
  }

  static func web(_ path: String) -> URL { url(host: "open", query: ["path": path]) }

  static func compose(_ action: ButtonAction) -> URL {
    let data = (try? SharedStore.encoder.encode(action)) ?? Data()
    return url(host: "compose", query: ["action": data.base64EncodedString()])
  }

  static func parse(_ url: URL) -> Route? {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    func query(_ name: String) -> String? {
      components?.queryItems?.first(where: { $0.name == name })?.value
    }

    // A link to the site keeps its host, so a Hearth or Kiosk link on Familiar's subdomain isn't read
    // as the same path on the main site.
    if url.scheme == "https" || url.scheme == "http" {
      guard WebShell.isSite(url) else { return nil }
      return .web(path: url.absoluteString)
    }

    guard url.scheme == AppIdentity.urlScheme else { return nil }
    switch url.host {
    case "familiar", "chat":
      return .familiar(conversationId: query("conversation").flatMap(Int.init))
    case "open":
      return .web(path: query("path") ?? "/")
    case "list":
      return .web(path: "/lists/\(query("id") ?? "")")
    case "agenda":
      return .web(path: query("path") ?? "/agenda")
    case "hearth":
      return .web(path: query("path") ?? "/familiar/hearth")
    case "check-in":
      return .checkIn(id: query("id"))
    case "compose":
      guard let raw = query("action"), let data = Data(base64Encoded: raw),
            let action = try? SharedStore.decoder.decode(ButtonAction.self, from: data) else {
        return .compose(ButtonAction(kind: .prompt, sendAs: .command))
      }
      return .compose(action)
    case "queue":
      return .queue
    case "settings":
      return .settings
    case "feature":
      return query("key").flatMap(Feature.init(rawValue:)).map(Route.feature)
    case "hot-link":
      return query("id").map(Route.hotLink)
    default:
      return .home
    }
  }
}
