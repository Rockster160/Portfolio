import Foundation

/// The household's timers as the watch face needs them: the phone keeps the latest set and sends
/// it to the watch, and the watch's Hot Links complication counts the soonest one down.
enum WatchTimers {
  /// The key the set travels under to the watch, and is kept under on each device.
  static let key = "watch_timers"

  /// The Hot Links complication's kind, which is the one that shows them.
  static let complicationKind = "FamiliarHotLinks"

  static var all: [TimerData] {
    get { SharedStore.load([TimerData].self, key: key) ?? [] }
    set { SharedStore.save(newValue, key: key) }
  }

  /// One timer's news folded into the set: replaced by id, added if new, and dropped once it's
  /// done, so the set holds only timers that can still be counting.
  static func merging(_ timer: TimerData, into timers: [TimerData]) -> [TimerData] {
    var merged = timers.filter { $0.id != timer.id }
    merged.append(timer)
    return kept(merged)
  }

  static func kept(_ timers: [TimerData]) -> [TimerData] {
    timers.filter { $0.state != "done" }.sorted { $0.id < $1.id }
  }

  /// The timers counting down at a moment, soonest end first. Alarms and waits are left out:
  /// an alarm is a time of day, and a wait is Familiar holding a step, not something watched.
  static func running(_ timers: [TimerData], at date: Date) -> [TimerData] {
    timers.filter { timer in
      guard timer.state == "running", let end = timer.endsAt else { return false }
      return (timer.kind ?? "timer") == "timer" && end > date
    }.sorted { ($0.endsAt ?? .distantFuture) < ($1.endsAt ?? .distantFuture) }
  }

  /// Time left in the short duration format: whole minutes, rounded up, down to "1m" ("1h20m",
  /// "5m"), then seconds once less than a minute is left ("45s").
  static func short(_ remaining: TimeInterval) -> String {
    // A hair off so a moment landing exactly on a boundary doesn't round up past it.
    let seconds = Int((remaining - 0.01).rounded(.up))
    if seconds < 60 { return "\(max(seconds, 0))s" }
    let minutes = Int((Double(seconds) / 60).rounded(.up))
    guard minutes >= 60 else { return "\(minutes)m" }
    let hours = minutes / 60
    return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h\(minutes % 60)m"
  }

  /// Every moment `short` reads differently for a timer, from `start` to its end: each whole
  /// minute before the end, then each second under the last one, then the end itself.
  static func changes(of timer: TimerData, from start: Date) -> [Date] {
    guard let end = timer.endsAt, end > start else { return [] }
    let remaining = end.timeIntervalSince(start)
    let minuteMarks = stride(from: 60 * (remaining / 60).rounded(.down), to: 0, by: -60)
    let secondMarks = stride(from: min(59, remaining.rounded(.down)), through: 1, by: -1)
    return (minuteMarks.map { $0 } + secondMarks.map { $0 } + [0]).map { end.addingTimeInterval(-$0) }
  }
}
