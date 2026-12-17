import AppIntents
import Foundation

// The Shortcuts actions that need nothing but the outbox. They are compiled into the watch app as
// well as the phone, under the same names, so a shortcut run on the watch carries them out there
// instead of handing them to the phone, which drops the shortcut's input on the way.

/// "Tell Familiar …" — goes into the primary conversation and waits for the reply, which Siri reads
/// back or Shortcuts shows.
struct TellFamiliarIntent: AppIntent {
  static let title: LocalizedStringResource = "Tell Familiar"
  static let description = IntentDescription("Send a message to Familiar in your main conversation and get the reply.")

  @Parameter(title: "Message", requestValueDialog: "What should I tell Familiar?") var message: String
  @Parameter(title: "Wait for the reply", default: true) var wait: Bool

  static var parameterSummary: some ParameterSummary {
    Summary("Tell Familiar \(\.$message)") { \.$wait }
  }

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    guard Session.isSignedIn else { throw IntentFailure.signedOut }
    if !wait {
      let item = Outbox.enqueue(OutboxItem(kind: .familiar, text: message, source: "intent"))
      let said = Confirmation.said(await Outbox.deliver(item.id), for: item)
      return .result(value: "", dialog: IntentDialog(stringLiteral: said))
    }
    let reply = try await Outbox.sendInline(kind: .familiar, text: message, source: "intent")
    let text = reply.response ?? "Familiar's still thinking — the reply will land in the conversation."
    return .result(value: text, dialog: IntentDialog(stringLiteral: text))
  }
}

/// Runs a command on the server and shows what it said.
struct RunCommandIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Familiar Command"
  static let description = IntentDescription("Run a command on your server right now and show the response.")

  @Parameter(title: "Command", requestValueDialog: "What's the command?") var command: String

  static var parameterSummary: some ParameterSummary { Summary("Run \(\.$command)") }

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    guard Session.isSignedIn else { throw IntentFailure.signedOut }
    let reply = try await Outbox.sendInline(kind: .command, text: command, source: "intent")
    let item = OutboxItem(kind: .command, text: command, source: "intent")
    let text = Confirmation.delivered(item, reply: reply.response)
    return .result(value: text, dialog: IntentDialog(stringLiteral: text))
  }
}

/// The offline-proof version: saved on the device instantly with the time it was pressed, sent
/// whenever there's a connection. Never fails for lack of signal.
struct QueueCommandIntent: AppIntent {
  static let title: LocalizedStringResource = "Queue Familiar Command"
  static let description = IntentDescription("Save a command now and send it, with the time it was pressed, as soon as there's a connection. Works with no signal.")

  @Parameter(title: "Command") var command: String
  @Parameter(title: "Send to Familiar instead", default: false) var toFamiliar: Bool

  static var parameterSummary: some ParameterSummary {
    Summary("Queue \(\.$command)") { \.$toFamiliar }
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let item = Outbox.enqueue(OutboxItem(kind: toFamiliar ? .familiar : .command, text: command, source: "intent_queue"))
    // Tries for a few seconds; a slow or absent network leaves it queued rather than failing. What
    // it says is about this press alone, not whatever else is waiting.
    let said = Confirmation.said(await Outbox.deliver(item.id), for: item)
    return .result(dialog: IntentDialog(stringLiteral: said))
  }
}

/// Sends everything in the queue now, the ones the server turned down before included.
struct SendQueueIntent: AppIntent {
  static let title: LocalizedStringResource = "Send Familiar Queue"
  static let description = IntentDescription("Try everything in Familiar's queue again now, including any the server turned down.")

  func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
    guard Session.isSignedIn else { throw IntentFailure.signedOut }
    for item in Outbox.items where item.state == .rejected {
      Outbox.retry(item.id)
    }
    // Only what was pressed is counted; the device's own reports go along without a mention.
    let pressed = Set(Outbox.items.filter { !$0.isBackground && $0.state == .pending }.map(\.id))
    await Outbox.flush()
    let left = Outbox.items.filter { !$0.isBackground }
    let sent = pressed.subtracting(left.map(\.id)).count
    let waiting = left.filter { $0.state == .pending }.count
    let refused = left.filter { $0.state == .rejected }.count
    let text = Confirmation.queueReport(sent: sent, waiting: waiting, refused: refused)
    return .result(value: sent, dialog: IntentDialog(stringLiteral: text))
  }
}

/// Invokes a scope, so every spell attuned to it is cast with the data.
struct InvokeIntent: AppIntent {
  static let title: LocalizedStringResource = "Invoke"
  static let description = IntentDescription("Invoke a scope with optional data, casting every spell attuned to it. Queued, so it works offline.")
  @Parameter(title: "Scope") var scope: String
  @Parameter(title: "Data (JSON or text)") var input: String?

  func perform() async throws -> some IntentResult {
    Outbox.enqueue(OutboxItem(kind: .invoke, key: scope, data: input.map(IntentInput.parse), source: "intent"))
    await Outbox.flush()
    return .result()
  }
}

enum IntentInput {
  /// JSON when it's an object; anything else, a bare number or true included, arrives as text, since
  /// a spell's or an invocation's input is always an object.
  static func parse(_ raw: String) -> JSONValue {
    if let data = raw.data(using: .utf8), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
       case .object = json {
      return json
    }
    return .object(["text": .string(raw)])
  }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
  case signedOut

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .signedOut: return "Open Arcana Familiar and sign in first."
    }
  }
}
