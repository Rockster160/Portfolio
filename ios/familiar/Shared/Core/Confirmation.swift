import Foundation

/// What Familiar says back when something's pressed: short and friendly, in Familiar's voice. The
/// server's terse replies to a log ("Logged Drink (Cherry Pepsi Zero)", "Took back 3") are said
/// again in these words, so a Shortcut, a widget and a notification all sound the same. Any other
/// reply is the server's own answer, so it's shown as it came.
enum Confirmation {
  /// It reached the server; `reply` is what the server said, if anything.
  static func delivered(_ item: OutboxItem, reply: String?) -> String {
    if let reply, let said = reworded(reply) { return said }
    if item.kind == .familiar { return reply ?? pick(["Familiar's got it!", "Passed it to Familiar!"]) }
    if let reply, !reply.isEmpty { return reply }
    if let thing = logged(item) { return logged(thing) }
    return pick(["Done!", "All set!", "Got it, done!"])
  }

  /// Saved on the device, waiting for signal.
  static func waiting(_ item: OutboxItem) -> String {
    if item.kind == .familiar { return "Saved! Familiar will get it as soon as there's signal." }
    if logged(item) != nil { return "Got it! I'll log that as soon as there's signal." }
    return "Saved! I'll send it as soon as there's signal."
  }

  /// How a press handed to `Outbox.deliver` went.
  static func said(_ delivery: Outbox.Delivery, for item: OutboxItem) -> String {
    switch delivery {
    case .sent(let reply): return delivered(item, reply: reply?.response)
    case .waiting: return waiting(item)
    case .refused(let reason): return refused(reason)
    }
  }

  /// A press that was queued and flushed once: gone means it went.
  static func afterFlush(_ item: OutboxItem) -> String {
    guard let left = Outbox.items.first(where: { $0.id == item.id }) else { return delivered(item, reply: nil) }
    if left.state == .rejected { return refused(left.lastError ?? "The server couldn't carry that out.") }
    return waiting(item)
  }

  /// The server heard it and couldn't carry it out.
  static func refused(_ reason: String) -> String {
    "Hmm, that didn't go through. \(reason)"
  }

  static let sentLaterTitle = "Back online"

  /// The notification for something that went once the signal came back.
  static func sentLater(_ item: OutboxItem, reply: String?) -> String {
    let time = item.pressedAt.formatted(date: .omitted, time: .shortened)
    if let thing = reply.flatMap(loggedThing) ?? logged(item) {
      return "Your \(thing) from \(time) is logged now."
    }
    return "\(item.summary) from \(time) went through."
  }

  /// "Send Familiar Queue": how many went, wait and were turned down.
  static func queueReport(sent: Int, waiting: Int, refused: Int) -> String {
    var parts: [String] = []
    if sent > 0 { parts.append("Sent \(count(sent, "thing"))!") }
    if waiting > 0 { parts.append("\(count(waiting, "thing")) still waiting for signal.") }
    if refused > 0 { parts.append("\(count(refused, "thing")) didn't go through; they're on the Queue page.") }
    if parts.isEmpty { return "Nothing waiting. All caught up!" }
    if waiting == 0, refused == 0 { parts.insert("All caught up!", at: 0) }
    return parts.joined(separator: " ")
  }

  /// A server reply this knows how to say better, or nil to show it as it came.
  private static func reworded(_ reply: String) -> String? {
    if let thing = loggedThing(reply) { return logged(thing) }
    if let match = reply.firstMatch(of: /^Took back (.+)$/) {
      return pick(["Okay, \(match.1) is taken back.", "Undone! \(match.1) is off the log."])
    }
    return nil
  }

  private static func logged(_ thing: String) -> String {
    pick(["Got it, \(thing) is logged!", "Copy! \(thing) is logged.", "Noted: \(thing)."])
  }

  /// What a server reply says was logged: the notes when there are some ("Cherry Pepsi Zero"),
  /// otherwise the event's name.
  private static func loggedThing(_ reply: String) -> String? {
    guard let match = reply.firstMatch(of: /^Logged (.+?)(?: \((.+)\))?$/) else { return nil }
    return match.2.map(String.init) ?? String(match.1)
  }

  /// What a press itself was logging, before the server has said anything.
  private static func logged(_ item: OutboxItem) -> String? {
    switch item.kind {
    case .log:
      return (item.text?.isEmpty == false ? item.text : item.key)
    case .command:
      guard let text = item.text, let match = text.firstMatch(of: /^(?i)log\s+(.+)$/) else { return nil }
      return String(match.1)
    default:
      return nil
    }
  }

  private static func count(_ number: Int, _ noun: String) -> String {
    "\(number) \(noun)\(number == 1 ? "" : "s")"
  }

  private static func pick(_ options: [String]) -> String {
    options.randomElement() ?? options[0]
  }
}
