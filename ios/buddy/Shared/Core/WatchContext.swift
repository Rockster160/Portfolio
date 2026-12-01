import Foundation

/// What the phone hands Buddy on Apple Watch. The watch keeps the latest copy, so it runs on its
/// own with the phone off or out of range.
struct WatchContext: Codable {
  var token: String?
  var session: Session?
  /// The hot links picked for the watch, in order.
  var links: [HotLink]
  /// Every hot link the watch can run and every folder, for a folder to open its own from.
  var library: [HotLink]?
  var sendsBattery: Bool

  private static let key = "context"

  var dictionary: [String: Any] {
    [Self.key: (try? SharedStore.encoder.encode(self)) ?? Data()]
  }
}

extension WatchContext {
  /// The watch's copy from the hot links as the site saved them: every link it can run and every
  /// folder, and its own picks in order. The phone builds it this way, and so does the watch when
  /// it refreshes from the server by itself.
  init(
    token: String?,
    session: Session?,
    hotLinks: [HotLink],
    folders: [HotLink],
    places: HotLink.Places,
    shown: Bool,
    sendsBattery: Bool,
  ) {
    let library = shown ? hotLinks.filter(\.action.kind.runsOnWatch) + folders : []
    self.init(
      token: token,
      session: session,
      links: places.watch.compactMap { id in library.first { $0.id == id } },
      library: library,
      sendsBattery: sendsBattery,
    )
  }

  init?(dictionary: [String: Any]) {
    guard let data = dictionary[Self.key] as? Data,
          let context = try? SharedStore.decoder.decode(WatchContext.self, from: data) else { return nil }
    self = context
  }
}
