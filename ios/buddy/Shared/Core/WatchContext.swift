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
  init?(dictionary: [String: Any]) {
    guard let data = dictionary[Self.key] as? Data,
          let context = try? SharedStore.decoder.decode(WatchContext.self, from: data) else { return nil }
    self = context
  }
}
