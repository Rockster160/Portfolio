#if !os(macOS)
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

  /// Takes one timer's news, or the whole set after a fetch, and sends the watch the set when it
  /// differs from the last one sent. While Hot Links is on the face, the complication's own channel
  /// wakes the watch to redraw it at once, within an allowance the face sets per day; without it,
  /// the set waits for the watch app's next wake. A push can wake the app before the watch session
  /// is up, so the set is kept either way and goes once the session is.
  func sendTimers(_ timer: TimerData? = nil, all: [TimerData]? = nil) {
    if let all {
      WatchTimers.all = WatchTimers.kept(all)
    } else if let timer {
      WatchTimers.all = WatchTimers.merging(timer, into: WatchTimers.all)
    }
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
          let data = try? SharedStore.encoder.encode(WatchTimers.all),
          data != UserDefaults.standard.data(forKey: Self.sentTimersKey) else { return }
    // Only the newest set matters; an older one still waiting would land after it.
    for transfer in session.outstandingUserInfoTransfers where transfer.userInfo[WatchTimers.key] != nil {
      transfer.cancel()
    }
    let info = [WatchTimers.key: data]
    if session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0 {
      session.transferCurrentComplicationUserInfo(info)
    } else {
      session.transferUserInfo(info)
    }
    UserDefaults.standard.set(data, forKey: Self.sentTimersKey)
  }

  private static let sentTimersKey = "watch_timers_sent"

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    update()
    sendTimers()
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  /// A different watch was paired; the next one gets its own copy.
  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func sessionWatchStateDidChange(_ session: WCSession) {
    update()
    sendTimers()
  }
}

#else
/// A Mac has no paired watch; the watch keeps taking its sign-in and links from the phone.
final class WatchLink {
  static let shared = WatchLink()
  func start() {}
  func update() {}
  func sendTimers(_ timer: TimerData? = nil, all: [TimerData]? = nil) {}
}
#endif
