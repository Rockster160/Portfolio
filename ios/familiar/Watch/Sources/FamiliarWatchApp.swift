import SwiftUI
import WatchKit

@main
struct FamiliarWatchApp: App {
  @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate
  @StateObject private var store = WatchStore.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      WatchLinksView()
        .environmentObject(store)
    }
    .onChange(of: scenePhase) { _, phase in
      store.screen(awake: phase == .active)
      if phase == .active { store.becameActive() }
    }
  }
}

/// The system's background work: the queue's uploads finishing, the phone's latest copy of the
/// hot links arriving, and the scheduled refresh that sends the battery and retries the queue.
final class WatchDelegate: NSObject, WKApplicationDelegate {
  func applicationDidFinishLaunching() {
    WatchSync.shared.start()
  }

  func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
    for task in backgroundTasks {
      switch task {
      case let upload as WKURLSessionRefreshBackgroundTask:
        BackgroundUploader.shared.reconnect(identifier: upload.sessionIdentifier) {
          upload.setTaskCompletedWithSnapshot(false)
        }
      case let refresh as WKApplicationRefreshBackgroundTask:
        Task { @MainActor in
          await WatchStore.shared.refreshInBackground()
          refresh.setTaskCompletedWithSnapshot(false)
        }
      case let sync as WKWatchConnectivityRefreshBackgroundTask:
        WatchSync.shared.hold(sync)
      default:
        task.setTaskCompletedWithSnapshot(false)
      }
    }
  }
}
