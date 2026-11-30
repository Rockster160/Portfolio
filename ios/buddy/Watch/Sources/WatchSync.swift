import WatchConnectivity
import WatchKit

/// Receives the phone's latest copy of what the watch needs: the sign-in, the hot links picked for
/// the watch, and whether to send the battery.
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

  private func apply(_ dictionary: [String: Any]) {
    let context = WatchContext(dictionary: dictionary)
    DispatchQueue.main.async {
      if let context { WatchStore.shared.apply(context) }
      self.releaseWhenDelivered()
    }
  }

  private func releaseWhenDelivered() {
    guard WCSession.default.activationState == .activated, !WCSession.default.hasContentPending else { return }
    held.forEach { $0.setTaskCompletedWithSnapshot(false) }
    held = []
  }
}
