import Foundation

/// What the phone hands Familiar on Apple Watch. The watch keeps the latest copy, so it runs on its
/// own with the phone off or out of range.
struct WatchContext: Codable {
  var token: String?
  var session: Session?
  /// The hot links picked for the watch, in order.
  var links: [HotLink]
  /// Every hot link the watch can run and every folder, for a folder to open its own from.
  var library: [HotLink]?
  var sendsBattery: Bool

  static let key = "context"

  var dictionary: [String: Any] {
    [Self.key: (try? SharedStore.encoder.encode(self)) ?? Data()]
  }
}

extension WatchContext {
  /// The watch's copy from the hot links as the site saved them: every link it can run, the ones
  /// it runs or draws its own way (folders, voice links, what it does in place of opening a page),
  /// and its own picks in order. The phone builds it this
  /// way, and so does the watch when it refreshes from the server by itself.
  init(
    token: String?,
    session: Session?,
    hotLinks: [HotLink],
    watchOnly: [HotLink],
    places: HotLink.Places,
    shown: Bool,
    sendsBattery: Bool,
  ) {
    // The watch's own version of a link comes in watchOnly, and stands in for the phone's.
    let own = Set(watchOnly.map(\.id))
    let library = shown ? hotLinks.filter { $0.action.kind.runsOnWatch && !own.contains($0.id) } + watchOnly : []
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
