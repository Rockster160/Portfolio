#if !os(macOS)
import AlarmKit
#endif
import Foundation

/// Server timer id → the AlarmKit alarm scheduled for it. Kept in the App Group, so the
/// notification extension can cancel an alarm while the app isn't running.
enum AlarmIds {
  private static let key = "alarm_ids"
  private static let endsKey = "alarm_ends"

  static var all: [String: String] {
    get { SharedStore.load([String: String].self, key: key) ?? [:] }
    set { SharedStore.save(newValue, key: key) }
  }

  /// When each timer's alarm was set to ring, so a sync that changes nothing leaves it alone.
  static var ends: [String: Double] {
    get { SharedStore.load([String: Double].self, key: endsKey) ?? [:] }
    set { SharedStore.save(newValue, key: endsKey) }
  }

  /// The alarm ringing for a locate ping, which belongs to no timer.
  static var ping: String? {
    get { SharedStore.defaults.string(forKey: "ping_alarm_id") }
    set { SharedStore.defaults.set(newValue, forKey: "ping_alarm_id") }
  }

  /// Cancels the timer's alarm, if this phone has one.
  static func cancel(timerId: Int) {
    let key = String(timerId)
    guard let raw = all[key] else { return }
    #if !os(macOS)
    if #available(iOS 26, *), let id = UUID(uuidString: raw) { try? AlarmManager.shared.cancel(id: id) }
    #endif
    all[key] = nil
    ends[key] = nil
  }
}
