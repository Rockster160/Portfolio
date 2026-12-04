import Foundation
import WatchKit

/// The watch's own battery, sent the same way the phone's is, under the name "watch". The app
/// reads it on its own wakes; the watch face complication reads it on the face's, which watchOS
/// budgets apart from the app's, so going on or off the charger is caught by whichever wakes
/// first. Both share the last reading through the App Group.
@MainActor
enum WatchBattery {
  static let sendsKey = "watch_sends_battery"
  private static let lastKey = "watch_battery_last"

  static var sends: Bool { SharedStore.defaults.bool(forKey: sendsKey) }

  static var charging: Bool { read()?.charging ?? false }

  /// Queues a reading when it's moved five percent or the plug changed, or `always`, after a send.
  /// Says whether one was queued.
  @discardableResult
  static func report(always: Bool = false) -> Bool {
    guard sends, Session.isSignedIn, let reading = read() else { return false }
    guard always || SharedStore.defaults.string(forKey: lastKey) != reading.stamp else { return false }
    queue(reading)
    return true
  }

  /// Queues a reading only when the watch has gone on or off the charger since the last one, so a
  /// face refresh with nothing new uses no radio. Returns what it queued.
  static func reportPlugChange() -> OutboxItem? {
    guard sends, Session.isSignedIn, let reading = read() else { return nil }
    let last = SharedStore.defaults.string(forKey: lastKey)
    guard last.map(Reading.charging(stamp:)) != reading.charging else { return nil }
    return queue(reading)
  }

  @discardableResult
  private static func queue(_ reading: Reading) -> OutboxItem {
    SharedStore.defaults.set(reading.stamp, forKey: lastKey)
    return Outbox.replace(with: OutboxItem(kind: .trigger, key: "ios_battery", data: .object([
      "device": .string("watch"),
      "name": .string(WKInterfaceDevice.current().name),
      "level": .number(Double(reading.level)),
      "charging": .bool(reading.charging),
      "state": .string(reading.state),
      "low_power": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
    ]), source: "battery")) { $0.source == "battery" }
  }

  private static func read() -> Reading? {
    let device = WKInterfaceDevice.current()
    device.isBatteryMonitoringEnabled = true
    guard device.batteryLevel >= 0 else { return nil }
    let state: String
    switch device.batteryState {
    case .charging: state = "charging"
    case .full: state = "full"
    case .unplugged: state = "unplugged"
    default: return nil
    }
    return Reading(level: Int((device.batteryLevel * 100).rounded()), state: state)
  }

  private struct Reading {
    var level: Int
    var state: String

    var charging: Bool { Self.charging(state: state) }
    /// The level to five percent and the state, so a reading only differs when either moved.
    var stamp: String { "\(level / 5 * 5) \(state)" }

    static func charging(state: String) -> Bool { state == "charging" || state == "full" }
    static func charging(stamp: String) -> Bool { charging(state: String(stamp.split(separator: " ").last ?? "")) }
  }
}
