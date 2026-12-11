#if !targetEnvironment(macCatalyst)
import Foundation
import WatchConnectivity

/// Keeps Familiar on Apple Watch up to date with this phone: its sign-in, the hot links picked for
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
    let context = WatchContext(
      token: signedIn ? Session.token : nil,
      session: signedIn ? Session.current : nil,
      hotLinks: HotLink.all,
      watchOnly: HotLink.watchOnly,
      places: HotLink.places,
      shown: signedIn && Feature.hotLinks.isEnabled,
      sendsBattery: Feature.battery.isEnabled,
    )
    // Each send wakes the watch, and this runs on every settings fetch, so only a change goes.
    let fresh = context.dictionary
    guard fresh[WatchContext.key] as? Data != session.applicationContext[WatchContext.key] as? Data else { return }
    try? session.updateApplicationContext(fresh)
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

#else
/// A Mac has no paired watch; the watch keeps taking its sign-in and links from the phone.
final class WatchLink {
  static let shared = WatchLink()
  func start() {}
  func update() {}
}
#endif
