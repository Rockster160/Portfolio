import Foundation
import WatchConnectivity

/// Keeps Buddy on Apple Watch up to date with this phone: its sign-in, the hot links picked for
/// the watch and what its folders open, and whether the watch sends its battery. Sent whenever
/// the server's settings arrive and on signing in or out.
final class WatchLink: NSObject, WCSessionDelegate {
  static let shared = WatchLink()

  func start() {
    guard WCSession.isSupported() else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  func update() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
    let signedIn = Session.isSignedIn
    let shown = signedIn && Feature.hotLinks.isEnabled
    let library = shown ? HotLink.all.filter(\.action.kind.runsOnWatch) + HotLink.folders : []
    let context = WatchContext(
      token: signedIn ? Session.token : nil,
      session: signedIn ? Session.current : nil,
      links: HotLink.places.watch.compactMap { id in library.first { $0.id == id } },
      library: library,
      sendsBattery: Feature.battery.isEnabled,
    )
    try? session.updateApplicationContext(context.dictionary)
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    update()
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  /// A different watch was paired; the next one gets its own copy.
  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func sessionWatchStateDidChange(_ session: WCSession) {
    update()
  }
}
