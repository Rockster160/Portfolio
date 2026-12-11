import AppIntents
import Foundation
import UIKit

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

/// The offline-proof version: saved to the phone instantly with the time it was pressed, sent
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

/// For a Shortcuts automation on the charger: iOS never wakes an app when the phone is plugged in
/// or unplugged, but it runs this when the automation does.
struct SendBatteryIntent: AppIntent {
  static let title: LocalizedStringResource = "Send Battery"
  static let description = IntentDescription("Send this device's battery level and whether it's charging, and its accessories' levels.")

  @MainActor
  func perform() async throws -> some IntentResult {
    guard Session.isSignedIn else { throw IntentFailure.signedOut }
    BatteryMonitor.shared.sendNow()
    await Outbox.flush()
    return .result()
  }
}

struct CastSpellIntent: AppIntent {
  static let title: LocalizedStringResource = "Cast Spell"
  static let description = IntentDescription("Cast one of your spells, with optional input. Queued, so it works offline.")
  @Parameter(title: "Spell") var spell: SpellEntity
  @Parameter(title: "Input (JSON or text)") var input: String?

  func perform() async throws -> some IntentResult & ProvidesDialog {
    Outbox.enqueue(OutboxItem(kind: .spell, text: spell.name, key: spell.id, data: input.map(Self.parse), source: "intent"))
    await Outbox.flush()
    return .result(dialog: "On it, casting \(spell.name)!")
  }

  /// JSON when it's an object; anything else, a bare number or true included, arrives as text, since
  /// a spell's input is always an object.
  static func parse(_ raw: String) -> JSONValue {
    if let data = raw.data(using: .utf8), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
       case .object = json {
      return json
    }
    return .object(["text": .string(raw)])
  }
}

struct RunRitualIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Ritual"
  @Parameter(title: "Ritual") var ritual: RitualEntity

  func perform() async throws -> some IntentResult & ProvidesDialog {
    Outbox.enqueue(OutboxItem(kind: .ritual, text: ritual.name, key: ritual.id, source: "intent"))
    await Outbox.flush()
    return .result(dialog: "On it, starting \(ritual.name)!")
  }
}

/// Invokes a scope, so every spell attuned to it is cast with the data.
struct InvokeIntent: AppIntent {
  static let title: LocalizedStringResource = "Invoke"
  static let description = IntentDescription("Invoke a scope with optional data, casting every spell attuned to it. Queued, so it works offline.")
  @Parameter(title: "Scope") var scope: String
  @Parameter(title: "Data (JSON or text)") var input: String?

  func perform() async throws -> some IntentResult {
    Outbox.enqueue(OutboxItem(kind: .invoke, key: scope, data: input.map(CastSpellIntent.parse), source: "intent"))
    await Outbox.flush()
    return .result()
  }
}

struct OpenCheckInIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Check-In"
  static let openAppWhenRun = true

  @MainActor
  func perform() async throws -> some IntentResult {
    await AppModel.shared.openCheckIn(id: nil)
    return .result()
  }
}

struct OpenFamiliarScreenIntent: AppIntent {
  static let title: LocalizedStringResource = "Open in Arcana Familiar"
  static let openAppWhenRun = true
  @Parameter(title: "Path", default: "/agenda") var path: String

  @MainActor
  func perform() async throws -> some IntentResult {
    AppModel.shared.route = .web(path: path)
    return .result()
  }
}

/// A hot link from Shortcuts or Siri. One that asks a question asks it right there, so it never
/// has to open the app.
struct RunHotLinkIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Hot Link"
  @Parameter(title: "Hot link") var link: HotLinkEntity
  @Parameter(
    title: "Answer",
    description: "For a hot link that asks a question: what to send. Empty, the question is asked when it runs.",
  ) var answer: String?

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & OpensIntent {
    let (reply, page) = try await run()
    let dialog = IntentDialog(stringLiteral: reply)
    if #available(iOS 18.0, *) {
      if let page { return .result(value: reply, opensIntent: OpenURLIntent(page), dialog: dialog) }
      return .result(value: reply, dialog: dialog)
    }
    // Before 18 an intent can't hand back a page to open, so the app opens it itself.
    if let page { await UIApplication.shared.open(page) }
    return .result(value: reply, dialog: dialog)
  }

  /// What running it said, and the page it opens instead, if it's one that opens.
  private func run() async throws -> (reply: String, page: URL?) {
    guard let hotLink = link.link else { return ("", nil) }
    var action = hotLink.action
    if action.kind == .prompt {
      guard let answer, !answer.isEmpty else {
        throw $answer.needsValueError(IntentDialog(stringLiteral: action.placeholder ?? hotLink.title))
      }
      action = ButtonAction(kind: action.sendAs ?? .familiar, prefix: action.prefix, data: action.data, inline: action.inline)
      return (try await AskAndSendIntent.send(action, answer: answer), nil)
    }
    switch await ActionRunner.run(action, source: "intent") {
    case .open(let url): return ("", url)
    case .replied(let reply): return (reply, nil)
    case .failed(let notSent): throw notSent
    case .queued: return ("", nil)
    }
  }
}

/// Asks the question given when it runs, then sends the answer (after the prefix) as a command or
/// a Familiar message.
struct AskAndSendIntent: AppIntent {
  static let title: LocalizedStringResource = "Ask and Send to Familiar"

  @Parameter(title: "Question") var question: String
  @Parameter(title: "Prefix") var prefix: String?
  @Parameter(title: "Send to", default: .familiar) var target: SendTarget
  @Parameter(title: "Wait for the reply", default: true) var wait: Bool
  @Parameter(
    title: "Answer",
    description: "What to send. Empty, the question is asked when it runs.",
  ) var answer: String?

  static var parameterSummary: some ParameterSummary {
    Summary("Ask \(\.$question) and send to \(\.$target)") {
      \.$prefix
      \.$wait
      \.$answer
    }
  }

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    guard let answer, !answer.isEmpty else { throw $answer.needsValueError(IntentDialog(stringLiteral: question)) }
    let action = ButtonAction(kind: target == .command ? .command : .familiar, prefix: prefix, inline: wait)
    let reply = try await Self.send(action, answer: answer)
    return .result(value: reply, dialog: IntentDialog(stringLiteral: reply))
  }

  /// The reply when one was waited for, otherwise whether it went or is queued.
  static func send(_ action: ButtonAction, answer: String) async throws -> String {
    guard Session.isSignedIn else { throw IntentFailure.signedOut }
    switch await ActionRunner.run(action, typed: answer, source: "intent") {
    case .replied(let reply):
      return reply
    case .failed(let notSent):
      throw notSent
    case .queued(let item):
      return Confirmation.afterFlush(item)
    case .open:
      return ""
    }
  }
}

enum SendTarget: String, AppEnum {
  case familiar
  case command

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Send to"
  static let caseDisplayRepresentations: [SendTarget: DisplayRepresentation] = [
    .familiar: "Familiar",
    .command: "Command",
  ]
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
  case signedOut

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .signedOut: return "Open Arcana Familiar and sign in first."
    }
  }
}

struct FamiliarShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: TellFamiliarIntent(),
      phrases: [
        "Tell \(.applicationName) something",
        "Message \(.applicationName)",
        "Ask \(.applicationName)",
      ],
      shortTitle: "Tell Familiar",
      systemImageName: "bubble.left.and.text.bubble.right.fill",
    )
    AppShortcut(
      intent: QueueCommandIntent(),
      phrases: ["Queue a \(.applicationName) command", "Log with \(.applicationName)"],
      shortTitle: "Queue Command",
      systemImageName: "tray.and.arrow.up.fill",
    )
    AppShortcut(
      intent: AskAndSendIntent(),
      phrases: ["Ask and send with \(.applicationName)"],
      shortTitle: "Ask and Send",
      systemImageName: "questionmark.bubble.fill",
    )
    AppShortcut(
      intent: RunCommandIntent(),
      phrases: ["Run a \(.applicationName) command"],
      shortTitle: "Run Command",
      systemImageName: "bolt.fill",
    )
    AppShortcut(
      intent: SendQueueIntent(),
      phrases: ["Send the \(.applicationName) queue", "Retry the \(.applicationName) queue"],
      shortTitle: "Send Queue",
      systemImageName: "arrow.clockwise",
    )
    AppShortcut(
      intent: OpenCheckInIntent(),
      phrases: ["Check in with \(.applicationName)", "Open \(.applicationName) check-in"],
      shortTitle: "Check In",
      systemImageName: "face.smiling",
    )
    AppShortcut(
      intent: RunHotLinkIntent(),
      phrases: ["Run \(\.$link) in \(.applicationName)", "\(.applicationName) \(\.$link)"],
      shortTitle: "Hot Link",
      systemImageName: "square.grid.2x2.fill",
    )
    AppShortcut(
      intent: CastSpellIntent(),
      phrases: ["Cast a spell with \(.applicationName)"],
      shortTitle: "Cast Spell",
      systemImageName: "point.3.connected.trianglepath.dotted",
    )
    AppShortcut(
      intent: RunRitualIntent(),
      phrases: ["Run \(\.$ritual) with \(.applicationName)", "Start a \(.applicationName) ritual"],
      shortTitle: "Run Ritual",
      systemImageName: "list.bullet.rectangle.fill",
    )
  }
}
