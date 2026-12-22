#if !os(macOS)
import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI

/// Server timers on the phone: a Live Activity for each running one, and optionally an AlarmKit
/// alarm so it rings like the Clock app. The server is the source of truth; this reconciles to it
/// on every push and every foreground.
enum TimerSync {
  /// Starts listening for the push-to-start token so the server can start a Live Activity while
  /// the app is closed, and for each activity's own update token.
  static func observeTokens() {
    Task {
      // Before 17.2 a Live Activity can only start from the app, never from a push.
      guard #available(iOS 17.2, *) else { return }
      for await token in Activity<TimerActivityAttributes>.pushToStartTokenUpdates {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        var tokens = SharedStore.load([String: String].self, key: "push_to_start_tokens") ?? [:]
        tokens["timer"] = hex
        SharedStore.save(tokens, key: "push_to_start_tokens")
        await DeviceSync.push()
      }
    }
    Task {
      for await activity in Activity<TimerActivityAttributes>.activityUpdates {
        // The server's push-to-start and the app's own start can both land for one timer; the
        // newest stays and the other goes, so a timer never shows twice.
        let older = Activity<TimerActivityAttributes>.activities.filter {
          $0.id != activity.id && $0.attributes.timerId == activity.attributes.timerId
        }
        for duplicate in older { await duplicate.end(nil, dismissalPolicy: .immediate) }
        observe(activity)
      }
    }
    for activity in Activity<TimerActivityAttributes>.activities { observe(activity) }
  }

  private static func observe(_ activity: Activity<TimerActivityAttributes>) {
    // The settings page's test has no timer on the server to update it.
    guard activity.attributes.timerId > 0 else { return }
    Task {
      for await token in activity.pushTokenUpdates {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        _ = try? await APIClient.shared.post("api/ios/live_activities", body: [
          "activity_id": activity.id,
          "kind": "timer",
          "ref_id": String(activity.attributes.timerId),
          "push_token": hex,
        ])
      }
    }
    Task {
      for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
        _ = try? await APIClient.shared.delete("api/ios/live_activities/\(activity.id)")
      }
    }
  }

  static func reconcile() async {
    guard Session.isSignedIn else { return }
    guard let timers = try? await APIClient.shared.get("api/ios/timers", as: [TimerData].self) else { return }
    WatchLink.shared.sendTimers(all: timers)
    for timer in timers { await apply(timer) }
    let live = Set(timers.filter { $0.state != "done" }.map(\.id))
    for activity in Activity<TimerActivityAttributes>.activities where !live.contains(activity.attributes.timerId) {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
    await AlarmBridge.cancelMissing(keeping: live)
  }

  static func apply(_ timer: TimerData) async {
    let preferences = Preferences.current
    let isAlarm = timer.kind == "alarm"
    if Feature.liveActivities.isEnabled, isAlarm ? preferences.liveActivitiesForAlarms : preferences.liveActivitiesForTimers {
      await updateActivity(timer)
    }
    if Feature.alarms.isEnabled, timer.kind != "wait", isAlarm ? preferences.alarmsRingAlarms : preferences.alarmsRingTimers {
      await AlarmBridge.sync(timer)
    }
  }

  /// A minute counting down on the Lock Screen, for the settings page's test. It's made here rather
  /// than on the server, so it rings nowhere and no other screen shows it.
  static func startTest() async {
    let now = Date()
    let timer = TimerData(id: -1, name: "Test", kind: "timer", endsAt: now.addingTimeInterval(60), startedAt: now, state: "running")
    await updateActivity(timer)
    try? await Task.sleep(nanoseconds: 60_000_000_000)
    for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerId == timer.id {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }

  private static func updateActivity(_ timer: TimerData) async {
    let state = TimerActivityAttributes.ContentState(timer: timer)
    let existing = Activity<TimerActivityAttributes>.activities.first { $0.attributes.timerId == timer.id }
    if timer.state == "done" {
      await existing?.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
      return
    }
    let stale = timer.endsAt.map { $0.addingTimeInterval(timer.state == "fired" ? 3600 : 60) }
    if let existing {
      let alert = timer.state == "fired" && existing.content.state.state != "fired"
        ? AlertConfiguration(title: "\(timer.name)", body: "Time's up", sound: timer.alertSound)
        : nil
      await existing.update(ActivityContent(state: state, staleDate: stale, relevanceScore: state.relevance), alertConfiguration: alert)
      return
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled, timer.state != "fired" else { return }
    let attributes = TimerActivityAttributes(timerId: timer.id, name: timer.name, icon: timer.icon, color: timer.color, kind: timer.kind)
    let content = ActivityContent(state: state, staleDate: stale, relevanceScore: state.relevance)
    _ = try? Activity.request(attributes: attributes, content: content, pushType: .token)
  }
}

/// AlarmKit, so a timer can ring through silent mode and Focus with a full-screen alert. AlarmKit
/// came with iOS 26; before that a timer only reaches the device as a notification.
enum AlarmBridge {
  @available(iOS 26, *)
  struct Metadata: AlarmMetadata {
    var timerId: Int
  }

  static func requestAuthorization() async -> Bool {
    guard #available(iOS 26, *) else { return false }
    let state = (try? await AlarmManager.shared.requestAuthorization()) ?? .denied
    return state == .authorized
  }

  static var authorizationState: PermissionState {
    guard #available(iOS 26, *) else { return .denied }
    switch AlarmManager.shared.authorizationState {
    case .authorized: return .granted
    case .denied: return .denied
    default: return .undetermined
    }
  }

  /// One alarm change at a time. A push and a foreground reconcile can sync the same timer at
  /// once; interleaved, each cancels the other's alarm before it exists and schedules its own, and
  /// the one whose id is overwritten is left ringing with nothing to cancel it.
  private static let queue = AlarmQueue()

  static func sync(_ timer: TimerData) async {
    guard #available(iOS 26, *) else { return }
    await queue.run { await apply(timer) }
  }

  @available(iOS 26, *)
  private static func apply(_ timer: TimerData) async {
    let key = String(timer.id)
    let existing = AlarmIds.all[key].flatMap(UUID.init(uuidString:))
    switch timer.state {
    case "running":
      guard let end = timer.endsAt, end > Date() else { return }
      // Each push and foreground syncs again; an alarm already set for this end stays as it is.
      let scheduled = (try? AlarmManager.shared.alarms.map(\.id)) ?? []
      if let existing, scheduled.contains(existing), AlarmIds.ends[key] == end.timeIntervalSince1970 {
        return
      }
      if let existing { try? AlarmManager.shared.cancel(id: existing) }
      let id = UUID()
      let tint = Color(css: timer.color) ?? .orange
      let alert = AlarmPresentation.Alert(
        title: LocalizedStringResource(stringLiteral: timer.name),
        stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"),
        secondaryButton: AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz"),
        secondaryButtonBehavior: .countdown,
      )
      let countdown = AlarmPresentation.Countdown(
        title: LocalizedStringResource(stringLiteral: timer.name),
        pauseButton: AlarmButton(text: "Pause", textColor: .white, systemImageName: "pause.fill"),
      )
      let paused = AlarmPresentation.Paused(
        title: "Paused",
        resumeButton: AlarmButton(text: "Resume", textColor: .white, systemImageName: "play.fill"),
      )
      let attributes = AlarmAttributes<Metadata>(
        presentation: AlarmPresentation(alert: alert, countdown: countdown, paused: paused),
        metadata: Metadata(timerId: timer.id),
        tintColor: tint,
      )
      let configuration = AlarmManager.AlarmConfiguration<Metadata>(
        countdownDuration: Alarm.CountdownDuration(preAlert: end.timeIntervalSinceNow, postAlert: 9 * 60),
        attributes: attributes,
        stopIntent: AlarmStopIntent(timerId: timer.id),
        sound: timer.alertSound,
      )
      do {
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
        AlarmIds.all[key] = id.uuidString
        AlarmIds.ends[key] = end.timeIntervalSince1970
      } catch {
        ActivityLog.add("Couldn't schedule alarm for \(timer.name): \(error.localizedDescription)")
      }
    case "paused":
      if let existing { try? AlarmManager.shared.pause(id: existing) }
      AlarmIds.ends[key] = nil
    default:
      AlarmIds.cancel(timerId: timer.id)
    }
  }

  /// Rings this phone out loud so it can be found, until Stop is tapped. A second ping takes the
  /// place of the first. The push that asked for it has already shown a notification, which goes
  /// once the alarm is set; with no alarm it stays, and its own sound is the ping.
  static func ping(title: String) async {
    guard #available(iOS 26, *), authorizationState == .granted else { return }
    await queue.run {
      if let last = AlarmIds.ping.flatMap(UUID.init(uuidString:)) { try? AlarmManager.shared.cancel(id: last) }
      let id = UUID()
      // Kept before it's scheduled: a launch started by the same push cancels untracked alarms.
      AlarmIds.ping = id.uuidString
      let name = LocalizedStringResource(stringLiteral: title)
      let alert = AlarmPresentation.Alert(
        title: name,
        stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"),
      )
      let attributes = AlarmAttributes<Metadata>(
        presentation: AlarmPresentation(alert: alert, countdown: AlarmPresentation.Countdown(title: name)),
        metadata: Metadata(timerId: 0),
        tintColor: .green,
      )
      let configuration = AlarmManager.AlarmConfiguration<Metadata>(
        countdownDuration: Alarm.CountdownDuration(preAlert: 1, postAlert: nil),
        attributes: attributes,
        sound: .named("locate_ping.caf"),
      )
      do {
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
        await NotificationLedger.remove(tags: ["locate-ping"])
      } catch {
        AlarmIds.ping = nil
        ActivityLog.add("Couldn't ring a ping: \(error.localizedDescription)")
      }
    }
  }

  /// Cancels the alarms of timers that are over, and any alarm this phone isn't tracking: every
  /// alarm the app sets is for a timer or a ping, so an untracked one can only ring with nothing
  /// to stop it.
  static func cancelMissing(keeping live: Set<Int>) async {
    guard #available(iOS 26, *) else { return }
    await queue.run {
      for key in AlarmIds.all.keys where !live.contains(Int(key) ?? -1) {
        AlarmIds.cancel(timerId: Int(key) ?? -1)
      }
      let tracked = Set((Array(AlarmIds.all.values) + [AlarmIds.ping].compactMap { $0 }).compactMap(UUID.init(uuidString:)))
      for alarm in (try? AlarmManager.shared.alarms) ?? [] where !tracked.contains(alarm.id) {
        try? AlarmManager.shared.cancel(id: alarm.id)
      }
    }
  }
}

/// Runs each piece of work after the one before it has finished, awaits included.
actor AlarmQueue {
  private var tail: Task<Void, Never>?

  func run(_ work: @escaping @Sendable () async -> Void) async {
    let previous = tail
    let task = Task {
      await previous?.value
      await work()
    }
    tail = task
    await task.value
  }
}

/// Stopping a ringing alarm also confirms the timer on the server, so every other screen stops too.
struct AlarmStopIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Stop Timer"
  static let isDiscoverable = false

  @Parameter(title: "Timer") var timerId: Int

  init() {}
  init(timerId: Int) { self.timerId = timerId }

  func perform() async throws -> some IntentResult {
    _ = try? await APIClient.shared.post("api/ios/timers/\(timerId)/confirm", body: [String: String]())
    return .result()
  }
}

#else
import Foundation

/// The Mac has no Live Activities or AlarmKit: a timer reaches it as a notification, from the
/// server's push, and these keep the shared code's calls meaning nothing here.
enum TimerSync {
  static func observeTokens() {}
  static func reconcile() async {}
  static func apply(_ timer: TimerData) async {}
  static func startTest() async {}
}

enum AlarmBridge {
  static func requestAuthorization() async -> Bool { false }
  static var authorizationState: PermissionState { .denied }
  static func ping(title: String) async {}
  static func cancelMissing(keeping live: Set<Int>) async {}
}
#endif
