import SwiftUI
import UserNotifications
import WatchKit
import WidgetKit

/// The watch's hot links, the folders among them, and what became of each one's last press. Quick logs go into the watch's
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
  private static let libraryKey = "watch_library"
  private static let pressesKey = "watch_presses"
  private static let batteryKey = "watch_sends_battery"

  @Published private(set) var links: [HotLink]
  /// What a folder opens its links from.
  @Published private(set) var library: [HotLink]
  @Published private(set) var signedIn = Session.isSignedIn
  @Published private(set) var presses: [String: Press]
  /// Quick logs waiting for signal.
  @Published private(set) var queued = 0
  @Published private(set) var flushing = false
  @Published private(set) var refreshing = false
  /// Presses on their way into the queue: the file write is off the main thread, so the button
  /// shows the press before it's done, and a settle in the meantime leaves them be.
  @Published private(set) var enqueuing: Set<UUID> = []
  private var flushAgain = false

  /// Whether a queued press is going out now, or about to.
  var sending: Bool { flushing || !enqueuing.isEmpty }
  @Published var failure: Failure?

  static var sendsBattery: Bool { SharedStore.defaults.bool(forKey: batteryKey) }

  private init() {
    links = SharedStore.load([HotLink].self, key: Self.linksKey) ?? []
    library = SharedStore.load([HotLink].self, key: Self.libraryKey) ?? []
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
    library = signedIn ? context.library ?? context.links : []
    SharedStore.save(links, key: Self.linksKey)
    SharedStore.save(library, key: Self.libraryKey)
    SharedStore.defaults.set(context.sendsBattery, forKey: Self.batteryKey)
    shareFolders()
  }

  func folder(_ id: String) -> HotLink? {
    library.first { $0.id == id && $0.action.kind == .folder }
  }

  /// A folder's links in its order, leaving out any the watch can't run.
  func contents(of folder: HotLink) -> [HotLink] {
    (folder.action.links ?? []).compactMap { id in
      library.first { $0.id == id && $0.action.kind.runsOnWatch }
    }
  }

  /// The watch face offers a button for each folder, so it hears when they change.
  private func shareFolders() {
    let folders = library.filter { $0.action.kind == .folder }.map { link in
      WatchFolder(id: link.id, title: link.title, icon: link.icon)
    }
    guard folders != WatchFolder.all else { return }
    WatchFolder.all = folders
    WidgetCenter.shared.invalidateConfigurationRecommendations()
    WidgetCenter.shared.reloadAllTimelines()
  }

  func becameActive() {
    redrawFaceAfterUpdate()
    WatchSync.shared.start()
    settle()
    WatchBattery.report()
    flush()
    scheduleRefresh()
  }

  /// A watch face keeps the complication it last drew until it's told to draw again, so a new
  /// build would go on showing the old look. The bundle version never changes between builds,
  /// so the app's own binary's date tells one build from the next.
  private func redrawFaceAfterUpdate() {
    let key = "watch_face_drawn_for_build"
    guard let binary = Bundle.main.executableURL,
          let built = (try? binary.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    else { return }
    let stamp = built.timeIntervalSince1970
    guard UserDefaults.standard.double(forKey: key) != stamp else { return }
    UserDefaults.standard.set(stamp, forKey: key)
    WidgetCenter.shared.reloadAllTimelines()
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
    // The button shows the press and the wrist feels it first. The file writes and the send come
    // after, off the main thread, so neither holds up the frame that says something is happening.
    if action.inline == true {
      record(link.id, Press(at: item.pressedAt, status: .sending))
      WKInterfaceDevice.current().play(.notification)
      Task { await sendNow(item, link: link) }
    } else {
      enqueuing.insert(item.id)
      record(link.id, Press(at: item.pressedAt, status: .queued, itemId: item.id))
      WKInterfaceDevice.current().play(.notification)
      Task {
        await Task.detached(priority: .userInitiated) { _ = Outbox.enqueue(item) }.value
        enqueuing.remove(item.id)
        flush()
      }
    }
  }

  private func sendNow(_ item: OutboxItem, link: HotLink) async {
    do {
      let reply = try await Outbox.sendInline(item)
      guard reply.status == "failed" else {
        record(link.id, Press(at: item.pressedAt, status: .done))
        WKInterfaceDevice.current().play(.click)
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

  /// What the server holds for this account's hot links, as the phone gets it.
  private struct Settings: Decodable {
    var features: [String]
    var hotLinks: [HotLink]
    var hotLinkFolders: [HotLink]?
    var hotLinkPlaces: HotLink.Places?
  }

  /// The refresh button: the links fetched again and everything queued sent, straight from the
  /// watch, so it works with the phone off or out of range.
  func refresh() {
    guard signedIn, !refreshing else { return }
    refreshing = true
    WKInterfaceDevice.current().play(.click)
    flush()
    Task {
      do {
        let settings = try await APIClient.shared.get("api/ios/device", as: Settings.self)
        apply(WatchContext(
          token: Session.token,
          session: Session.current,
          hotLinks: settings.hotLinks,
          folders: settings.hotLinkFolders ?? [],
          places: settings.hotLinkPlaces ?? HotLink.Places(links: settings.hotLinks),
          shown: settings.features.contains("hot_links"),
          sendsBattery: settings.features.contains("battery"),
        ))
        WKInterfaceDevice.current().play(.success)
      } catch {
        WKInterfaceDevice.current().play(.failure)
      }
      refreshing = false
    }
  }

  /// A press queued while a send is out goes in another one straight after, rather than waiting
  /// for the next reason to send.
  func flush() {
    guard signedIn else { return }
    guard !flushing else {
      flushAgain = true
      return
    }
    flushing = true
    Task {
      repeat {
        flushAgain = false
        await Outbox.flush()
      } while flushAgain
      flushing = false
      settle()
    }
  }

  /// Brings each queued press up to date with the queue: gone from it is sent, refused is failed.
  /// A refused one leaves the queue once its button shows it, since the watch has nowhere else to
  /// list it. The press is felt hard; the send landing is a light click, or the failure buzz.
  func settle() {
    let items = Outbox.items
    queued = items.filter { $0.state == .pending && $0.source != "battery" }.count
    var changed = presses
    var sent = false
    var refused = false
    for (linkId, press) in presses where press.status == .queued {
      guard let itemId = press.itemId, !enqueuing.contains(itemId) else { continue }
      if let item = items.first(where: { $0.id == itemId }) {
        guard item.state == .rejected else { continue }
        changed[linkId]?.status = .failed
        Outbox.remove(itemId)
        refused = true
      } else {
        changed[linkId]?.status = .done
        sent = true
      }
    }
    // A send that finished while the app was closed is caught up quietly.
    if WKApplication.shared().applicationState == .active {
      if refused {
        WKInterfaceDevice.current().play(.failure)
      } else if sent {
        WKInterfaceDevice.current().play(.click)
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
