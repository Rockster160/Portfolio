import SwiftUI
import UserNotifications
import WatchKit

/// The watch's hot links and what became of each one's last press. Quick logs go into the watch's
/// own queue and send whenever it has signal, with or without the phone. A link that waits for its
/// answer is never queued: it fails, loudly, unless Send later is picked.
@MainActor
final class WatchStore: ObservableObject {
  static let shared = WatchStore()

  struct Press: Codable, Equatable {
    enum Status: String, Codable {
      case queued
      case sending
      case done
      case failed
      /// It went out and no answer came back, so it may have run.
      case noAnswer
    }

    var at: Date
    var status: Status
    /// The queued item it's waiting on.
    var itemId: UUID?
  }

  /// A press that waited for its answer and didn't get one, shown full screen.
  struct Failure: Identifiable {
    var id = UUID()
    var linkId: String
    var title: String
    var message: String
    /// What Send later queues; nil when sending it later can't help.
    var item: OutboxItem?
  }

  /// How long a press's marks stay on its button.
  static let markLifetime: TimeInterval = 10 * 60

  private static let linksKey = "watch_links"
  private static let pressesKey = "watch_presses"
  private static let batteryKey = "watch_sends_battery"

  @Published private(set) var links: [HotLink]
  @Published private(set) var signedIn = Session.isSignedIn
  @Published private(set) var presses: [String: Press]
  /// Quick logs waiting for signal.
  @Published private(set) var queued = 0
  @Published private(set) var flushing = false
  @Published var failure: Failure?

  static var sendsBattery: Bool { SharedStore.defaults.bool(forKey: batteryKey) }

  private init() {
    links = SharedStore.load([HotLink].self, key: Self.linksKey) ?? []
    presses = SharedStore.load([String: Press].self, key: Self.pressesKey) ?? [:]
    NotificationCenter.default.addObserver(forName: .buddyOutboxChanged, object: nil, queue: .main) { _ in
      Task { @MainActor in WatchStore.shared.settle() }
    }
    settle()
  }

  /// The phone's latest copy.
  func apply(_ context: WatchContext) {
    if let token = context.token, let session = context.session {
      Session.token = token
      Session.current = session
    } else {
      Session.signOut()
    }
    signedIn = Session.isSignedIn
    links = signedIn ? context.links : []
    SharedStore.save(links, key: Self.linksKey)
    SharedStore.defaults.set(context.sendsBattery, forKey: Self.batteryKey)
  }

  func becameActive() {
    WatchSync.shared.start()
    settle()
    WatchBattery.report()
    flush()
    scheduleRefresh()
  }

  func refreshInBackground() async {
    WatchBattery.report()
    await Outbox.flush()
    settle()
    scheduleRefresh()
  }

  /// watchOS has no battery change event to hang a send on, so the battery is read when the app
  /// opens and on the system's background refresh, which it runs about this often at most.
  private func scheduleRefresh() {
    WKApplication.shared().scheduleBackgroundRefresh(
      withPreferredDate: Date(timeIntervalSinceNow: 15 * 60),
      userInfo: nil,
    ) { _ in }
  }

  func press(_ link: HotLink, typed: String? = nil) {
    var action = link.pressed
    if action.kind == .prompt {
      guard let typed, !typed.isEmpty else { return }
      action = ButtonAction(kind: action.sendAs ?? .buddy, prefix: action.prefix, data: action.data, inline: action.inline)
    }
    guard let item = action.outboxItem(typed: typed, source: "watch") else { return }
    WKInterfaceDevice.current().play(.click)
    if action.inline == true {
      record(link.id, Press(at: item.pressedAt, status: .sending))
      Task { await sendNow(item, link: link) }
    } else {
      Outbox.enqueue(item)
      record(link.id, Press(at: item.pressedAt, status: .queued, itemId: item.id))
      flush()
    }
  }

  private func sendNow(_ item: OutboxItem, link: HotLink) async {
    do {
      let reply = try await Outbox.sendInline(item)
      guard reply.status == "failed" else {
        record(link.id, Press(at: item.pressedAt, status: .done))
        WKInterfaceDevice.current().play(.success)
        return
      }
      fail(link, Press(at: item.pressedAt, status: .failed), message: reply.response ?? "It didn't run.", item: nil)
    } catch let notSent as NotSent {
      let press = Press(at: item.pressedAt, status: notSent.mayHaveRun ? .noAnswer : .failed)
      fail(link, press, message: notSent.localizedDescription, item: notSent.canSendLater ? notSent.item : nil)
    } catch {
      fail(link, Press(at: item.pressedAt, status: .failed), message: error.localizedDescription, item: item)
    }
  }

  private func fail(_ link: HotLink, _ press: Press, message: String, item: OutboxItem?) {
    record(link.id, press)
    WKInterfaceDevice.current().play(.failure)
    failure = Failure(linkId: link.id, title: link.title, message: message, item: item)
  }

  /// Queues the press that failed, under its own id, and says so when it finally goes.
  func sendLater(_ failure: Failure) {
    guard var item = failure.item else { return }
    item.announce = true
    Outbox.enqueue(item)
    record(failure.linkId, Press(at: item.pressedAt, status: .queued, itemId: item.id))
    Task {
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
    flush()
  }

  func flush() {
    guard !flushing, signedIn else { return }
    flushing = true
    Task {
      await Outbox.flush()
      flushing = false
      settle()
    }
  }

  /// Brings each queued press up to date with the queue: gone from it is sent, refused is failed.
  /// A refused one leaves the queue once its button shows it, since the watch has nowhere else to
  /// list it.
  func settle() {
    let items = Outbox.items
    queued = items.filter { $0.state == .pending && $0.source != "battery" }.count
    var changed = presses
    for (linkId, press) in presses where press.status == .queued {
      guard let itemId = press.itemId else { continue }
      if let item = items.first(where: { $0.id == itemId }) {
        guard item.state == .rejected else { continue }
        changed[linkId]?.status = .failed
        Outbox.remove(itemId)
      } else {
        changed[linkId]?.status = .done
      }
    }
    let cutoff = Date().addingTimeInterval(-Self.markLifetime)
    changed = changed.filter { $0.value.at > cutoff || $0.value.status == .queued }
    if changed != presses {
      presses = changed
      SharedStore.save(presses, key: Self.pressesKey)
    }
  }

  private func record(_ linkId: String, _ press: Press) {
    presses[linkId] = press
    SharedStore.save(presses, key: Self.pressesKey)
  }
}

/// The watch's own battery, sent the same way the phone's is, under the name "watch".
@MainActor
enum WatchBattery {
  private static let lastKey = "watch_battery_last"

  static func report() {
    guard WatchStore.sendsBattery, Session.isSignedIn else { return }
    let device = WKInterfaceDevice.current()
    device.isBatteryMonitoringEnabled = true
    guard device.batteryLevel >= 0 else { return }
    let level = Int((device.batteryLevel * 100).rounded())
    let state: String
    switch device.batteryState {
    case .charging: state = "charging"
    case .full: state = "full"
    case .unplugged: state = "unplugged"
    default: state = "unknown"
    }
    // Only a whole-percent change or a plug event is worth a send.
    let reading = "\(level) \(state)"
    guard SharedStore.defaults.string(forKey: lastKey) != reading else { return }
    SharedStore.defaults.set(reading, forKey: lastKey)
    Outbox.enqueue(OutboxItem(kind: .trigger, key: "ios_battery", data: .object([
      "device": .string("watch"),
      "name": .string(device.name),
      "level": .number(Double(level)),
      "charging": .bool(state == "charging" || state == "full"),
      "state": .string(state),
      "low_power": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
    ]), source: "battery"))
  }
}
