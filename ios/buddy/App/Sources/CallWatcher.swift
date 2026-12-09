import AVFoundation
import CoreAudio
import UIKit
import UserNotifications

/// A call on the Mac: another app using the mic. Buddy asks with a notification, one button per way
/// of listening, and the one pressed starts a hands-free session on the Buddy page in that style
/// (`voice/session.js`), with the call's own sound recorded beside the mic (CallCapture). When the
/// app lets go of the mic the call is over, and so is the session.
///
/// Core Audio says whenever any app starts or stops using an input, so nothing here checks on a
/// timer. It runs while the Calls feature is on, and only on a Mac.
@MainActor
final class CallWatcher {
  static let shared = CallWatcher()

  /// How a call is listened to: what's said goes to Buddy as messages (chat), or is kept as notes,
  /// a meeting or an interview, each summed up its own way. Every one records both sides.
  enum Style: String, CaseIterable {
    case chat
    case notes
    case meeting
    case interview

    var title: String { rawValue.capitalized }
    var action: String { "call.\(rawValue)" }
  }

  static let category = "buddy.call"
  private static let askId = "buddy.call.ask"

  /// The ask's buttons. Pressing one leaves the call in front: the Mac app listens from behind it.
  static var categories: Set<UNNotificationCategory> {
    let actions = Style.allCases.map { UNNotificationAction(identifier: $0.action, title: $0.title, options: []) }
    return [UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: [])]
  }

  /// How long another app has to keep the mic before it's asked about: dictation or a quick voice
  /// memo is over by then.
  private static let settle: Duration = .seconds(4)
  /// How long the mic can go unused before the call counts as over: some apps let go of it for a
  /// moment when muted or switching to another mic.
  private static let hangUp: Duration = .seconds(15)

  /// Apps whose use of the mic is never a call: the Mac's own dictation and Siri, which listens
  /// for its name all the time. Matched in lowercase, since the ids' capitals vary.
  private static let ignored = [
    "com.apple.corespeech",
    "com.apple.assistant",
    "com.apple.siri",
    "com.apple.speechrecognitioncore",
    "com.apple.dictation",
  ]

  /// The app the call is in, from when it was asked about until it lets go of the mic.
  private(set) var call: String?
  /// How the call is being listened to, once a button was pressed.
  private(set) var style: Style?
  /// A press the Buddy page hasn't taken yet: it's loading, or wasn't showing.
  private var waiting: Style?
  private var settling: Task<Void, Never>?
  private var ending: Task<Void, Never>?
  private var running = false

  #if targetEnvironment(macCatalyst)
  private var watched: Set<AudioObjectID> = []
  private let listener: AudioObjectPropertyListenerBlock = { _, _ in
    Task { @MainActor in CallWatcher.shared.refresh() }
  }
  #endif

  /// The app's own bundle id at the front of every helper it runs: what a call's sound is looked
  /// for under, and what counts as the same app letting go of the mic.
  nonisolated static func family(of bundle: String) -> String {
    let parts = bundle.split(separator: ".")
    guard let helper = parts.firstIndex(where: { $0.lowercased().hasPrefix("helper") }), helper > 0 else { return bundle }
    return parts[..<helper].joined(separator: ".")
  }

  func start() {
    #if targetEnvironment(macCatalyst)
    guard !running else { return }
    running = true
    var address = Self.address(kAudioHardwarePropertyProcessObjectList)
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    refresh()
    #endif
  }

  func stop() {
    #if targetEnvironment(macCatalyst)
    guard running else { return }
    running = false
    var address = Self.address(kAudioHardwarePropertyProcessObjectList)
    AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    for process in watched {
      var input = Self.address(kAudioProcessPropertyIsRunningInput)
      AudioObjectRemovePropertyListenerBlock(process, &input, .main, listener)
    }
    watched = []
    end()
    #endif
  }

  /// A button on the ask. A press on the notification itself opens Buddy without listening.
  func answer(_ action: String) {
    guard call != nil else { return }
    guard let pressed = Style.allCases.first(where: { $0.action == action }) else {
      if action == UNNotificationDefaultActionIdentifier { AppModel.shared.route = .buddy(conversationId: nil) }
      return
    }
    style = pressed
    waiting = pressed
    if let call { Task { await listen(to: call) } }
    if AppModel.shared.isShowingBuddy {
      AppModel.shared.shell.emit("buddy:call", detail: ["type": "start"])
    } else {
      AppModel.shared.route = .buddy(conversationId: nil)
    }
  }

  /// The Buddy page taking a press it hasn't started on yet.
  func take() -> String? {
    defer { waiting = nil }
    return waiting?.rawValue
  }

  // MARK: Permission

  /// Notifications, which is how Buddy asks; the mic; and screen and audio recording, which is
  /// what lets one app hear another's sound.
  static func accessState() async -> PermissionState {
    #if targetEnvironment(macCatalyst)
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .denied: return .denied
    case .authorized, .provisional: break
    default: return .undetermined
    }
    switch AVAudioApplication.shared.recordPermission {
    case .denied: return .denied
    case .granted: return CGPreflightScreenCaptureAccess() ? .granted : .undetermined
    default: return .undetermined
    }
    #else
    return .denied
    #endif
  }

  /// Asks for all three, the two macOS asks about first. Screen and audio recording is only taken
  /// in macOS's own settings, and the app has to open again before it counts, so the first answer
  /// is usually not yet.
  static func requestAccess() async -> Bool {
    #if targetEnvironment(macCatalyst)
    let center = UNUserNotificationCenter.current()
    guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
    guard await AVAudioApplication.requestRecordPermission() else { return false }
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
    return CGPreflightScreenCaptureAccess()
    #else
    return false
    #endif
  }

  /// Whether a call is being listened to, so the mic is one side of it. Its sound may still be a
  /// moment from starting: the recording of their side takes it from whenever it does.
  var recordingCall: Bool { style != nil }

  // MARK: Following the mic

  #if targetEnvironment(macCatalyst)
  /// Every app using an input right now, less Buddy and the Mac's own listening.
  private func refresh() {
    guard running else { return }
    let processes = Self.processes()
    for process in processes where !watched.contains(process) {
      var input = Self.address(kAudioProcessPropertyIsRunningInput)
      AudioObjectAddPropertyListenerBlock(process, &input, .main, listener)
    }
    watched = Set(processes)
    let own = getpid()
    let using = processes.compactMap { process -> String? in
      guard Self.read(process, kAudioProcessPropertyIsRunningInput, as: UInt32.self) == 1,
            Self.read(process, kAudioProcessPropertyPID, as: pid_t.self) != own,
            let bundle = Self.bundle(of: process), !bundle.isEmpty,
            !Self.ignored.contains(where: { bundle.lowercased().hasPrefix($0) }) else { return nil }
      return bundle
    }
    changed(using)
  }
  #endif

  private func changed(_ using: [String]) {
    if let call {
      let family = Self.family(of: call)
      if using.contains(where: { $0.hasPrefix(family) }) {
        ending?.cancel()
        ending = nil
      } else if ending == nil {
        ending = Task {
          try? await Task.sleep(for: Self.hangUp)
          guard !Task.isCancelled else { return }
          end()
        }
      }
      return
    }
    guard let first = using.first else {
      settling?.cancel()
      settling = nil
      return
    }
    guard settling == nil else { return }
    settling = Task {
      try? await Task.sleep(for: Self.settle)
      settling = nil
      guard !Task.isCancelled, call == nil else { return }
      await ask(about: first)
    }
  }

  private func ask(about bundle: String) async {
    guard Session.isSignedIn, FeatureManager.shared.isOn(.calls) else { return }
    call = bundle
    let content = UNMutableNotificationContent()
    content.title = "Buddy"
    content.body = "Sounds like a call in \(Self.name(of: bundle)). Want me to listen?"
    content.categoryIdentifier = Self.category
    content.sound = nil
    let request = UNNotificationRequest(identifier: Self.askId, content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  /// The call's sound starts the moment a button is pressed, so nothing said while the page gets
  /// going is lost from their side.
  private func listen(to bundle: String) async {
    do {
      try await CallCapture.shared.start(bundle: bundle)
    } catch {
      ActivityLog.add("Couldn't hear the call: \(error.localizedDescription)")
    }
  }

  /// The call is over: the session on the page ends, and the recording with it whether or not the
  /// page is there to say so.
  private func end() {
    settling?.cancel()
    settling = nil
    ending?.cancel()
    ending = nil
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.askId])
    let wasListening = style != nil
    call = nil
    style = nil
    waiting = nil
    guard wasListening else { return }
    AppModel.shared.shell.emit("buddy:call", detail: ["type": "end"])
    VoiceListener.shared.stopRecording()
    CallCapture.shared.stop()
  }

  // MARK: Names

  private static let names = [
    "us.zoom.xos": "Zoom",
    "com.google.Chrome": "Chrome",
    "com.apple.Safari": "Safari",
    "org.mozilla.firefox": "Firefox",
    "company.thebrowser.Browser": "Arc",
    "com.microsoft.teams2": "Teams",
    "com.microsoft.teams": "Teams",
    "com.apple.FaceTime": "FaceTime",
    "com.tinyspeck.slackmacgap": "Slack",
    "com.hnc.Discord": "Discord",
    "com.cisco.webexmeetingsapp": "Webex",
  ]

  /// What the ask calls the app: its usual name, or the last part of its id.
  static func name(of bundle: String) -> String {
    let family = family(of: bundle)
    if let known = names[family] { return known }
    return family.split(separator: ".").last.map { String($0).capitalized } ?? "another app"
  }

  // MARK: Core Audio

  #if targetEnvironment(macCatalyst)
  private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  }

  private static func processes() -> [AudioObjectID] {
    var address = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
  }

  private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, as type: T.Type) -> T? {
    var address = address(selector)
    var size = UInt32(MemoryLayout<T>.size)
    let value = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { value.deallocate() }
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr else { return nil }
    return value.pointee
  }

  private static func bundle(of process: AudioObjectID) -> String? {
    var address = address(kAudioProcessPropertyBundleID)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var value: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value?.takeRetainedValue() as String?
  }
  #endif
}
