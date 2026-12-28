import Foundation
import UserNotifications

/// Something pressed or said that the server has to hear about. It is written to disk the moment
/// it happens — no network, no running app needed — and leaves the disk only once the server has
/// answered that it received it.
struct OutboxItem: Codable, Identifiable, Equatable {
  enum Kind: String, Codable, CaseIterable {
    /// Words for the server's command processor, without a Familiar round.
    case command
    /// A message into the primary Familiar conversation.
    case familiar
    /// Invoke a scope (in `key`) with a JSON payload.
    case invoke = "invocation"
    /// Cast a spell by id (in `key`).
    case spell
    /// Run a ritual by id (in `key`).
    case ritual
    /// Check or uncheck a list item (list id in `key`, item in `data`).
    case listToggle = "list_toggle"
    /// Log an event (its name in `key`, notes in `text`) at the press time.
    case log
    /// Take back the newest log of a name (in `key`) from the few minutes before the press.
    case unlog
    /// An answer to a summons or a notification button (in `data`).
    case answer
    /// A Live Activity's button (timer id in `key`, the button in `text`), pressed with no signal.
    case timer
    /// One change from the lists page's queue (list id in `key`, the change itself in `data`),
    /// under the change's own uuid so the page's copy and this one land once between them.
    case listChange = "list_change"
  }

  enum State: String, Codable {
    case pending
    /// A copy of something still waiting in a page's own queue (Familiar's messages, a list's
    /// changes). The page sends it while it's open; this copy is released to send once the app is
    /// backgrounded.
    case held
    /// The server answered but refused it. Kept so nothing is ever silently dropped.
    case rejected
  }

  var id: UUID = UUID()
  var kind: Kind
  var text: String?
  var key: String?
  var data: JSONValue?
  var pressedAt: Date = Date()
  var source: String
  var state: State = .pending
  var attempts: Int = 0
  var lastError: String?
  var lastAttemptAt: Date?
  /// Queued by a Send later after it failed to go at the time, so it says when it finally does.
  var announce: Bool?
  /// Given to the system's background session, which may already have delivered it.
  var handedOff: Bool?

  var summary: String {
    switch kind {
    case .command, .familiar: return text ?? ""
    case .invoke: return key ?? "invoke"
    case .spell: return "Cast \(text ?? key ?? "")"
    case .ritual: return "Run ritual \(text ?? key ?? "")"
    case .listToggle: return "Toggle \(text ?? "item")"
    case .log: return "Log \(key ?? "")"
    case .unlog: return "Take back \(key ?? "")"
    case .answer: return "Answer \(text ?? "")"
    case .timer: return "\((text ?? "").capitalized) timer"
    case .listChange: return "\((data?["kind"]?.string ?? "Change").capitalized) \(text ?? data?["name"]?.string ?? "item")"
    }
  }

  /// Sent by the device on its own (location, battery, workouts) rather than by anyone pressing
  /// anything. These go through the same queue, but are never counted in what Familiar tells you.
  var isBackground: Bool {
    ["battery", "location", "health"].contains(source)
  }

  var hasLocalFiles: Bool {
    guard case .object(let data)? = data, let files = data["local_files"]?.array else { return false }
    return !files.isEmpty
  }

  var wire: SubmissionBody {
    SubmissionBody(
      id: id.uuidString.lowercased(),
      kind: kind.rawValue,
      text: text,
      key: key,
      data: data,
      pressedAt: ISO8601.string(pressedAt),
      source: source,
      timezone: TimeZone.current.identifier,
      wait: nil,
    )
  }
}

struct SubmissionBody: Encodable {
  var id: String
  var kind: String
  var text: String?
  var key: String?
  var data: JSONValue?
  var pressedAt: String
  var source: String
  var timezone: String
  var wait: Bool?
}

struct UploadReply: Decodable {
  struct Attachment: Decodable {
    var signedId: String
    var url: String?
  }
  var attachments: [Attachment]
}

struct SubmissionReply: Decodable {
  var id: String
  var status: String
  var duplicate: Bool?
  var response: String?
  var error: String?
  var messageId: Int?
  var conversationId: Int?
  var data: JSONValue?
}

/// The persisted queue. One JSON file in the App Group so the app, widgets, intents and the share
/// sheet all add to the same list.
enum Outbox {
  private static let fileName = "outbox.json"
  private static let flushLock = NSLock()
  private static var flushing = false
  /// Something was added while a flush was running, so it goes round once more.
  private static var flushAgain = false
  /// The item a flush has on its way to the server right now.
  private static var sendingId: UUID?
  /// Items being taken back out, which a flush leaves alone meanwhile.
  private static var withdrawing: Set<UUID> = []

  static var items: [OutboxItem] {
    SharedStore.readFile([OutboxItem].self, name: fileName) ?? []
  }

  static var pendingCount: Int { items.filter { $0.state == .pending }.count }

  @discardableResult
  static func enqueue(_ item: OutboxItem) -> OutboxItem {
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { $0.append(item) }
    ActivityLog.add("Queued \(item.kind.rawValue): \(item.summary)")
    notifyChanged()
    return item
  }

  static func enqueue(kind: OutboxItem.Kind, text: String? = nil, key: String? = nil, data: JSONValue? = nil, source: String) -> OutboxItem {
    enqueue(OutboxItem(kind: kind, text: text, key: key, data: data, source: source))
  }

  /// A reading that replaces the last one of its kind, whether it's waiting or was refused: only
  /// the newest is worth sending, and nobody needs to hear that an old one failed.
  @discardableResult
  static func replace(with item: OutboxItem, matching: @escaping (OutboxItem) -> Bool) -> OutboxItem {
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { items in
      items.removeAll(where: matching)
      items.append(item)
    }
    notifyChanged()
    return item
  }

  static func remove(_ id: UUID) {
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { $0.removeAll { $0.id == id } }
    notifyChanged()
  }

  /// Takes an item back out of the queue before the server has seen it, as if it was never pressed.
  /// One on its way now may already have landed, so it stays, and false says so; so does one the
  /// system's background session has started sending.
  static func withdraw(_ id: UUID) async -> Bool {
    let handedOff: Bool? = flushLock.withLock {
      guard sendingId != id, let item = items.first(where: { $0.id == id }), item.state == .pending else { return nil }
      withdrawing.insert(id)
      return item.handedOff == true
    }
    guard let handedOff else { return false }
    let stopped = handedOff ? await BackgroundUploader.shared.cancelUnsent(id) : true
    flushLock.withLock {
      withdrawing.remove(id)
      if stopped { remove(id) }
    }
    return stopped
  }

  static func update(_ id: UUID, _ change: @escaping (inout OutboxItem) -> Void) {
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { items in
      guard let index = items.firstIndex(where: { $0.id == id }) else { return }
      change(&items[index])
    }
    notifyChanged()
  }

  /// One entry of the Familiar page's own send queue (familiar/queue.js).
  struct FamiliarQueueEntry: Decodable {
    var localId: String
    var conversationId: Int
    var body: String?
    var clientTs: Double?
    var attachmentSignedIds: [String]?
    var metadata: JSONValue?

    /// The message this one answers, if it was sent as a reply.
    var replyTo: JSONValue? {
      guard case .object(let metadata)? = metadata, let replyTo = metadata["reply_to"] else { return nil }
      if case .object(let quoted) = replyTo { return quoted["id"] }
      return replyTo
    }
  }

  /// The source the server reads as a message typed on the Familiar page.
  static let familiarSource = "familiar"

  /// Keeps a held copy of exactly what's in the Familiar page's queue: new entries are added under
  /// their own local_id, and copies of entries the page has sent or cancelled are dropped.
  static func mirror(familiarQueue entries: [FamiliarQueueEntry]) {
    let wanted = entries.compactMap { entry in UUID(uuidString: entry.localId).map { ($0, entry) } }
    let ids = Set(wanted.map(\.0))
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { items in
      items.removeAll { $0.source == familiarSource && $0.state != .rejected && !ids.contains($0.id) }
      let present = Set(items.map(\.id))
      for (id, entry) in wanted where !present.contains(id) {
        var data: [String: JSONValue] = ["conversation_id": .number(Double(entry.conversationId))]
        if let signed = entry.attachmentSignedIds, !signed.isEmpty {
          data["attachment_signed_ids"] = .array(signed.map(JSONValue.string))
        }
        if let replyTo = entry.replyTo { data["reply_to"] = replyTo }
        var item = OutboxItem(kind: .familiar, text: entry.body ?? "", data: .object(data), source: familiarSource)
        item.id = id
        item.state = .held
        if let clientTs = entry.clientTs { item.pressedAt = Date(timeIntervalSince1970: clientTs / 1000) }
        items.append(item)
      }
    }
    notifyChanged()
  }

  static let listsSource = "lists"

  /// Keeps a held copy of exactly what's in the lists page's queue, the same way as Familiar's:
  /// each change under its own uuid, and copies of changes the page has sent or dropped go.
  /// `changes` are the page's own objects (`uuid`, `list_id`, `kind`, `name`, `pressed_at`, …),
  /// carried as they are for the server to apply.
  static func mirror(listQueue changes: [JSONValue]) {
    let wanted = changes.compactMap { change in
      change["uuid"]?.string.flatMap(UUID.init(uuidString:)).map { ($0, change) }
    }
    let ids = Set(wanted.map(\.0))
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { items in
      items.removeAll { $0.source == listsSource && $0.state != .rejected && !ids.contains($0.id) }
      let present = Set(items.map(\.id))
      for (id, change) in wanted where !present.contains(id) {
        var item = OutboxItem(
          kind: .listChange,
          text: change["name"]?.string,
          key: change["list_id"]?.string,
          data: change,
          source: listsSource,
        )
        item.id = id
        item.state = .held
        if let pressedAt = change["pressed_at"].flatMap(pressDate) { item.pressedAt = pressedAt }
        items.append(item)
      }
    }
    notifyChanged()
  }

  /// A page's press time: an ISO 8601 string, or milliseconds since 1970.
  private static func pressDate(_ value: JSONValue) -> Date? {
    if case .number(let milliseconds) = value { return Date(timeIntervalSince1970: milliseconds / 1000) }
    return value.string.flatMap(ISO8601.parse)
  }

  /// The sources whose items are held copies of a page's own queue while the app is open.
  private static let pageSources: Set<String> = [familiarSource, listsSource]

  /// The app went to the background: the page can't send any more, so its held copies go out,
  /// through the system's background session so they keep trying after the app is suspended.
  static func releaseHeld() {
    setHeld(false)
    items.filter { pageSources.contains($0.source) && $0.state == .pending }.forEach(BackgroundUploader.shared.schedule)
  }

  /// The app is back: the page sends what's left of its queue itself.
  static func holdPageCopies() {
    setHeld(true)
  }

  private static func setHeld(_ held: Bool) {
    SharedStore.mutateFile([OutboxItem].self, name: fileName, empty: []) { items in
      for index in items.indices where pageSources.contains(items[index].source) {
        if held, items[index].state == .pending { items[index].state = .held }
        if !held, items[index].state == .held { items[index].state = .pending }
      }
    }
    notifyChanged()
  }

  /// The server answered but couldn't carry it out: kept, with its reason, so nothing goes quietly.
  static func reject(_ id: UUID, _ reason: String) {
    update(id) {
      $0.attempts += 1
      $0.lastAttemptAt = Date()
      $0.lastError = reason
      $0.state = .rejected
    }
  }

  static func retry(_ id: UUID) {
    update(id) {
      $0.state = .pending
      $0.lastError = nil
    }
  }

  /// Sends every pending item, oldest press first, one request each. An item is removed only after
  /// a 2xx for that item. A connection failure stops the pass — the rest would fail the same way —
  /// and a refusal marks just that item so the others still go.
  ///
  /// One asked for while another is running waits for it: the running flush goes round again for
  /// whatever was added meanwhile, and when it stopped short on a connection failure this one goes
  /// itself. Whoever awaits a flush is often about to be suspended (a notification's button, an
  /// intent), so returning before their item has had its try leaves it until the app next wakes.
  @discardableResult
  static func flush() async -> Int {
    await flush(waitIfBusy: true)
  }

  private static func flush(waitIfBusy: Bool) async -> Int {
    let started = flushLock.withLock {
      if flushing {
        flushAgain = true
        return false
      }
      flushing = true
      flushAgain = false
      return true
    }
    guard started else { return waitIfBusy ? await afterRunningFlush() : 0 }
    defer { flushLock.withLock { flushing = false } }

    guard Session.isSignedIn else { return 0 }
    var sent = 0
    var again = true
    while again {
      let pass = await flushPass()
      sent += pass.sent
      again = pass.connected && flushLock.withLock {
        defer { flushAgain = false }
        return flushAgain
      }
    }
    if sent > 0 { ActivityLog.add("Sent \(sent) queued item\(sent == 1 ? "" : "s")") }
    return sent
  }

  /// The longest a flush waits on one already running: past a request's own timeout, which is the
  /// longest one send can take.
  private static let busyWait: TimeInterval = 25

  private static func afterRunningFlush() async -> Int {
    let deadline = Date().addingTimeInterval(busyWait)
    while flushLock.withLock({ flushing }), Date() < deadline {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    guard items.contains(where: { $0.state == .pending && $0.handedOff != true }) else { return 0 }
    return await flush(waitIfBusy: false)
  }

  /// A failure this quick is a connection that went away rather than a network that isn't there:
  /// iOS drops the app's open connections while it's suspended, and the first send after it wakes
  /// fails on one. A second try opens a fresh connection. A timeout isn't tried again.
  private static let droppedConnection: TimeInterval = 5

  private static func sendRetryingDropped(_ item: OutboxItem) async throws -> SubmissionReply {
    let started = Date()
    do {
      return try await send(item)
    } catch let error as APIError where error.isConnectionFailure && Date().timeIntervalSince(started) < droppedConnection {
      return try await send(item)
    }
  }

  /// One pass over what's pending now. `connected` is false once the network failed, which hands
  /// the rest to the system's background session.
  private static func flushPass() async -> (sent: Int, connected: Bool) {
    var sent = 0
    let queue = items.filter { $0.state == .pending }.sorted { $0.pressedAt < $1.pressedAt }
    for (index, item) in queue.enumerated() {
      // One withdrawn since the queue was read never goes.
      let claimed = flushLock.withLock {
        guard !withdrawing.contains(item.id),
              items.contains(where: { $0.id == item.id && $0.state == .pending })
        else { return false }
        sendingId = item.id
        return true
      }
      guard claimed else { continue }
      defer { flushLock.withLock { sendingId = nil } }
      do {
        let reply = try await sendRetryingDropped(item)
        if reply.status == "failed" {
          reject(item.id, reply.error ?? "The server couldn't carry that out.")
        } else {
          keepReply(item.id, reply)
          remove(item.id)
          await announceSent(item, reply: reply)
          sent += 1
        }
      } catch let error as APIError where error.isRetryable {
        update(item.id) {
          $0.attempts += 1
          $0.lastAttemptAt = Date()
          $0.lastError = error.localizedDescription
        }
        // Everything left goes to the system's background session, which keeps retrying until
        // the network is back, whether or not this process is still alive. Each is read back from
        // disk, since a photo upload may have rewritten it; one still holding a photo waits for
        // the next pass here, as the background session can only send the item itself.
        let waiting = Set(queue[index...].map(\.id))
        let handing = items.filter { waiting.contains($0.id) && $0.state == .pending && !$0.hasLocalFiles }
        handing.forEach { item in update(item.id) { $0.handedOff = true } }
        handing.forEach(BackgroundUploader.shared.schedule)
        return (sent, false)
      } catch {
        update(item.id) {
          $0.attempts += 1
          $0.lastAttemptAt = Date()
          $0.lastError = error.localizedDescription
          $0.state = .rejected
        }
      }
    }
    return (sent, true)
  }

  enum Delivery {
    case sent(SubmissionReply?)
    case waiting
    case refused(String)
  }

  /// Sends one press now if it can, for whoever pressed it to hear how it went: sent, refused, or
  /// still waiting after `within` seconds. One still waiting is handed to the system's background
  /// session, which keeps trying after this process is suspended.
  static func deliver(_ id: UUID, within seconds: Double = 4) async -> Delivery {
    Task.detached { await flush() }
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      guard let item = items.first(where: { $0.id == id }) else { return .sent(takeReply(id)) }
      if item.state == .rejected { return .refused(item.lastError ?? "The server couldn't carry that out.") }
      try? await Task.sleep(nanoseconds: 200_000_000)
    }
    guard let item = items.first(where: { $0.id == id }) else { return .sent(takeReply(id)) }
    if item.state == .pending, item.handedOff != true, !item.hasLocalFiles {
      update(id) { $0.handedOff = true }
      BackgroundUploader.shared.schedule(item)
    }
    return .waiting
  }

  /// The server's answer to each item this process sent, kept until `deliver` reads it.
  private static var replies: [UUID: SubmissionReply] = [:]

  private static func keepReply(_ id: UUID, _ reply: SubmissionReply) {
    flushLock.withLock {
      // Only a deliver that's still watching reads one, and it watches for a few seconds.
      if replies.count > 20 { replies.removeAll() }
      replies[id] = reply
    }
  }

  private static func takeReply(_ id: UUID) -> SubmissionReply? {
    flushLock.withLock { replies.removeValue(forKey: id) }
  }

  static func send(_ item: OutboxItem, wait: Bool = false) async throws -> SubmissionReply {
    let item = try await uploadingLocalFiles(item)
    var body = item.wire
    body.wait = wait ? true : nil
    return try await APIClient.shared.post("api/ios/submissions", body: body, timeout: wait ? 45 : 20, as: SubmissionReply.self)
  }

  /// Sends now and waits for the server's answer, for the times a reply should be shown. It is
  /// never queued: one that can't go fails, and whoever pressed it decides whether it goes later
  /// (`NotSent.item`), since a garage door opening long after it was asked for is worse than not.
  static func sendInline(_ item: OutboxItem) async throws -> SubmissionReply {
    do {
      var reply = try await send(item, wait: true)
      if reply.status == "failed" {
        reply.response = reply.error ?? "The server couldn't carry that out."
        return reply
      }
      if item.kind == .familiar, reply.response == nil {
        reply.response = try? await awaitFamiliarReply(submissionId: reply.id)
      }
      return reply
    } catch let error as APIError {
      throw NotSent(item: item, error: error)
    }
  }

  static func sendInline(kind: OutboxItem.Kind, text: String, data: JSONValue? = nil, source: String) async throws -> SubmissionReply {
    try await sendInline(OutboxItem(kind: kind, text: text, data: data, source: source))
  }

  /// Photos shared while offline are saved beside the queue as `local_files`; they go up first and
  /// the item is rewritten to carry the server's attachment ids, so a retry never uploads twice.
  private static func uploadingLocalFiles(_ item: OutboxItem) async throws -> OutboxItem {
    guard case .object(var data)? = item.data, let files = data["local_files"]?.array, !files.isEmpty else { return item }
    var signedIds = data["attachment_signed_ids"]?.array ?? []
    var remaining = files.compactMap(\.string)
    // Saved after each photo and before its file goes, so a later photo failing never loses the
    // ones already uploaded.
    func save() {
      data["local_files"] = remaining.isEmpty ? nil : .array(remaining.map(JSONValue.string))
      data["attachment_signed_ids"] = .array(signedIds)
      update(item.id) { [data] in $0.data = .object(data) }
    }
    for file in remaining {
      let url = SharedStore.fileURL(file)
      if let bytes = try? Data(contentsOf: url) {
        let reply = try await APIClient.shared.upload(
          "api/ios/uploads",
          fields: [:],
          file: (name: "files[]", filename: file, mimeType: file.hasSuffix(".png") ? "image/png" : "image/jpeg", data: bytes),
          as: UploadReply.self,
        )
        signedIds += reply.attachments.map { .string($0.signedId) }
      }
      remaining.removeAll { $0 == file }
      save()
      try? FileManager.default.removeItem(at: url)
    }
    var updated = item
    updated.data = .object(data)
    return updated
  }

  /// Saves a photo beside the queue so it can go out with its message whenever there's signal.
  static func stash(imageData: Data, ext: String = "jpg") -> String {
    let name = "share-\(UUID().uuidString).\(ext)"
    try? imageData.write(to: SharedStore.fileURL(name), options: .atomic)
    return name
  }

  /// Familiar answers asynchronously, so poll the submission until the reply lands.
  static func awaitFamiliarReply(submissionId: String, timeout: TimeInterval = 40) async throws -> String? {
    let deadline = Date().addingTimeInterval(timeout)
    // Most replies land within a few seconds; past that, asking less often spares the radio.
    var wait: TimeInterval = 1.5
    while Date() < deadline {
      try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      wait = min(wait * 1.5, 6)
      let reply = try await APIClient.shared.get("api/ios/submissions/\(submissionId)", as: SubmissionReply.self)
      if let response = reply.response, !response.isEmpty { return response }
    }
    return nil
  }

  /// A Send later press going out, said as loudly as its failure was.
  static func announceSent(_ item: OutboxItem, reply: SubmissionReply?) async {
    guard item.announce == true else { return }
    let content = UNMutableNotificationContent()
    content.title = Confirmation.sentLaterTitle
    content.body = Confirmation.sentLater(item, reply: reply?.response)
    content.interruptionLevel = .timeSensitive
    let request = UNNotificationRequest(identifier: "sent-\(item.id.uuidString)", content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  private static func notifyChanged() {
    NotificationCenter.default.post(name: .outboxChanged, object: nil)
  }
}

/// A press that waited for its answer and didn't get one. Nothing was queued; `item` is what to
/// queue if the person asks for it to go later, under the same id, so a copy that did reach the
/// server is never carried out twice.
struct NotSent: LocalizedError {
  var item: OutboxItem
  var error: APIError

  var mayHaveRun: Bool { error.mayHaveRun }

  var canSendLater: Bool {
    if case .signedOut = error { return false }
    return true
  }

  var errorDescription: String? {
    if mayHaveRun { return "No answer from the server, so it may have run." }
    if case .http = error { return error.localizedDescription }
    return "Not sent. \(error.localizedDescription)"
  }
}

extension ButtonAction {
  /// What a press sends to the server, or nil for a kind carried out on the device itself.
  func outboxItem(typed: String? = nil, source: String) -> OutboxItem? {
    switch kind {
    case .command, .familiar:
      let text = [prefix, typed ?? value].compactMap { $0 }.joined()
      return OutboxItem(kind: kind == .command ? .command : .familiar, text: text, data: data, source: source)
    case .spell:
      return OutboxItem(kind: .spell, key: value, data: data, source: source)
    case .ritual:
      return OutboxItem(kind: .ritual, key: value, data: data, source: source)
    case .invoke:
      // Whatever was typed (a notification button that asks for text) rides along as `text`.
      var data = data
      if let typed, !typed.isEmpty {
        var object = data?.object ?? [:]
        object["text"] = .string(typed)
        data = .object(object)
      }
      return OutboxItem(kind: .invoke, key: value ?? "ios_hot_link", data: data, source: source)
    case .listToggle:
      return OutboxItem(kind: .listToggle, text: typed, key: value, data: data, source: source)
    case .log:
      return OutboxItem(kind: .log, text: notes, key: value, source: source)
    case .unlog:
      return OutboxItem(kind: .unlog, text: notes, key: value, source: source)
    case .prompt, .voice, .checkIn, .open, .url, .folder:
      return nil
    }
  }
}

/// Hands items to a background URLSession, which the system keeps retrying until the network comes
/// back — even after the app has been suspended or killed — and relaunches the app to report.
final class BackgroundUploader: NSObject, URLSessionDataDelegate {
  static let shared = BackgroundUploader()

  var completionHandler: (() -> Void)?
  private var responses: [Int: Int] = [:]
  private var bodies: [Int: Data] = [:]

  private lazy var session: URLSession = makeSession(identifier: Self.identifier)

  /// Each process needs its own background session name; extensions share the container so the
  /// app can pick their sessions back up.
  static var identifier: String {
    let process = Bundle.main.bundleIdentifier ?? "app"
    return "\(AppIdentity.backgroundSessionPrefix).\(process)"
  }

  func makeSession(identifier: String) -> URLSession {
    let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
    configuration.sharedContainerIdentifier = AppIdentity.appGroup
    configuration.sessionSendsLaunchEvents = true
    configuration.isDiscretionary = false
    return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }

  /// Reattaches to a session the system is reporting on after relaunching the app.
  func reconnect(identifier: String, completion: @escaping () -> Void) {
    completionHandler = completion
    if identifier == Self.identifier {
      _ = session
    } else {
      _ = makeSession(identifier: identifier)
    }
  }

  func schedule(_ item: OutboxItem) {
    guard var request = try? APIClient.shared.request("POST", "api/ios/submissions") else { return }
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    guard let body = try? SharedStore.encoder.encode(item.wire) else { return }
    let file = SharedStore.fileURL("upload-\(item.id.uuidString).json")
    try? body.write(to: file, options: .atomic)
    request.httpBody = nil
    session.getAllTasks { tasks in
      // One upload per item; a second press of flush shouldn't stack copies.
      guard !tasks.contains(where: { $0.taskDescription == item.id.uuidString }) else { return }
      let task = self.session.uploadTask(with: request, fromFile: file)
      task.taskDescription = item.id.uuidString
      task.resume()
    }
  }

  /// Stops an item's upload that hasn't sent a byte yet, so the server can't have it. One already
  /// sending, or no longer there to stop, is left to finish.
  func cancelUnsent(_ id: UUID) async -> Bool {
    let tasks = await session.allTasks
    guard let task = tasks.first(where: { $0.taskDescription == id.uuidString }),
          task.state == .running || task.state == .suspended,
          task.countOfBytesSent == 0
    else { return false }
    task.cancel()
    try? FileManager.default.removeItem(at: SharedStore.fileURL("upload-\(id.uuidString).json"))
    return true
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    responses[dataTask.taskIdentifier] = (response as? HTTPURLResponse)?.statusCode
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    bodies[dataTask.taskIdentifier, default: Data()].append(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let body = bodies.removeValue(forKey: task.taskIdentifier)
    guard let description = task.taskDescription, let id = UUID(uuidString: description) else { return }
    let status = (task.response as? HTTPURLResponse)?.statusCode ?? responses[task.taskIdentifier]
    try? FileManager.default.removeItem(at: SharedStore.fileURL("upload-\(description).json"))
    let reply = body.flatMap { try? SharedStore.decoder.decode(SubmissionReply.self, from: $0) }
    if error == nil, let status, (200..<300).contains(status), reply?.status == "failed" {
      Outbox.reject(id, reply?.error ?? "The server couldn't carry that out.")
    } else if error == nil, let status, (200..<300).contains(status) {
      if let item = Outbox.items.first(where: { $0.id == id }) {
        Task { await Outbox.announceSent(item, reply: reply) }
      }
      Outbox.remove(id)
      ActivityLog.add("Background send delivered \(description.prefix(8))")
    } else if let status, (400..<500).contains(status), status != 408, status != 429, status != 401 {
      Outbox.update(id) {
        $0.state = .rejected
        $0.lastError = "Server refused it (\(status))"
      }
    }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    DispatchQueue.main.async {
      self.completionHandler?()
      self.completionHandler = nil
    }
  }
}

/// A short rolling log in the App Group, shown in the app so "did it send?" has an answer.
enum ActivityLog {
  struct Entry: Codable, Identifiable {
    var id = UUID()
    var at = Date()
    var process: String
    var text: String
  }

  private static let fileName = "activity_log.json"

  static var entries: [Entry] { SharedStore.readFile([Entry].self, name: fileName) ?? [] }

  static func add(_ text: String) {
    let process = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
    SharedStore.mutateFile([Entry].self, name: fileName, empty: []) { entries in
      entries.insert(Entry(process: process, text: text), at: 0)
      if entries.count > 300 { entries.removeLast(entries.count - 300) }
    }
  }

  static func clear() {
    SharedStore.mutateFile([Entry].self, name: fileName, empty: []) { $0 = [] }
  }
}
