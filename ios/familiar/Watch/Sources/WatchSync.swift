import WatchConnectivity
import WatchKit
import WidgetKit

/// Receives the phone's latest copy of what the watch needs: the sign-in, the hot links picked for
/// the watch, whether to send the battery, and the running timers the watch face counts down.
final class WatchSync: NSObject, WCSessionDelegate {
  static let shared = WatchSync()

  private var held: [WKWatchConnectivityRefreshBackgroundTask] = []

  func start() {
    guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  /// The system woke the watch to deliver a copy; it stays awake until the copy has arrived.
  func hold(_ task: WKWatchConnectivityRefreshBackgroundTask) {
    start()
    DispatchQueue.main.async {
      self.held.append(task)
      self.releaseWhenDelivered()
    }
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    apply(session.receivedApplicationContext)
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    apply(applicationContext)
  }

  /// The phone's copy is handed over again each time the app starts. One already taken is left
  /// alone, so a refresh straight from the server isn't undone by the phone's older copy.
  private func apply(_ dictionary: [String: Any]) {
    let data = dictionary["context"] as? Data
    let fresh = data != nil && data != UserDefaults.standard.data(forKey: Self.takenKey)
    let context = fresh ? WatchContext(dictionary: dictionary) : nil
    DispatchQueue.main.async {
      if let context {
        WatchStore.shared.apply(context)
        UserDefaults.standard.set(data, forKey: Self.takenKey)
      }
      self.releaseWhenDelivered()
    }
  }

  private static let takenKey = "watch_phone_context_taken"

  /// The phone's timers, sent whenever they change. The Hot Links complication redraws with them.
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
    if let data = userInfo[WatchTimers.key] as? Data,
       let timers = try? SharedStore.decoder.decode([TimerData].self, from: data) {
      WatchTimers.all = timers
      WidgetCenter.shared.reloadTimelines(ofKind: WatchTimers.complicationKind)
    }
    DispatchQueue.main.async { self.releaseWhenDelivered() }
  }


  private func releaseWhenDelivered() {
    guard WCSession.default.activationState == .activated, !WCSession.default.hasContentPending else { return }
    held.forEach { $0.setTaskCompletedWithSnapshot(false) }
    held = []
  }
}
