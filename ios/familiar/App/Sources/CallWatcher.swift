import AVFoundation
import CoreAudio
import UIKit
import UserNotifications

/// A call on the Mac: another app using the mic. Familiar asks in the thread, as a message with a button
/// per way of listening (Familiar::CallAsk), so the question waits there however busy the start of the
/// call is. The one pressed, on any device, comes back here and starts a hands-free session on the
/// Familiar page in that style (`voice/session.js`), with the call's own sound recorded beside the mic
/// (CallCapture). When the app lets go of the mic the call is over, and so is the session.
///
/// Core Audio says whenever any app starts or stops using an input, so nothing here checks on a
/// timer. It runs while the Calls feature is on, and only on a Mac.
@MainActor
final class CallWatcher {
  static let shared = CallWatcher()

  /// How a call is listened to: what's said goes to Familiar as messages (chat), or is kept as notes,
  /// a meeting or an interview, each summed up its own way. Every one records both sides.
  enum Style: String, CaseIterable {
    case chat
    case notes
    case meeting
    case interview

    var title: String { rawValue.capitalized }
    var action: String { "call.\(rawValue)" }
  }

  /// How long another app has to keep the mic before it's asked about: long enough to pass over a
  /// flicker (an app checking the mic as it opens, Discord letting go and taking it back while
  /// switching channels), short enough not to be noticed at the start of a call.
  private static let settle: Duration = .seconds(1)
  /// How long the mic can go unused before the call counts as over: some apps let go of it for a
  /// moment when muted, switching channels or switching to another mic, and Discord's signals while
  /// joining came about a second apart.
  private static let hangUp: Duration = .seconds(5)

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
  /// This call's id, which the answer to the question about it carries back.
  private var callId: String?
  /// How the call is being listened to, once a button was pressed.
  private(set) var style: Style?
  /// A press the Familiar page hasn't taken yet: it's loading, or wasn't showing.
  private var waiting: Style?
  private var settling: Task<Void, Never>?
  private var ending: Task<Void, Never>?
  private var running = false
  /// Not now, for this call: it isn't asked about again until it's over.
  private var declined = false
  /// What was last said about the mic in the activity log, so it's said again only when it changes.
  private var lastSaid: [String]?

  #if targetEnvironment(macCatalyst)
  /// Each app with sound, and the listener on it, kept so each can be taken off again.
  private var watched: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
  /// The list of apps with sound changing.
  private let listListener: AudioObjectPropertyListenerBlock = { _, _ in
    Task { @MainActor in CallWatcher.shared.refresh(heard: "the apps with sound") }
  }
  /// What's listened for on each app. Its mic is the one that matters, and starting to use sound at
  /// all is listened for too: macOS has been seen sending that one where the mic's never came.
  private static let appSignals = [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunning]
  /// Each mic, and the listener on it. An app's own signals can stay silent for one whose sound
  /// was already open before Familiar started (a browser running for days), but the mic itself still
  /// says when anything starts or stops using it, and `refresh` then reads every app again.
  private var mics: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
  /// The Mac's list of sound devices changing: a mic plugged in or taken away.
  private let deviceListener: AudioObjectPropertyListenerBlock = { _, _ in
    Task { @MainActor in
      CallWatcher.shared.watchMics()
      CallWatcher.shared.refresh(heard: "the sound devices")
    }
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
    // Answers to Familiar's question come back as silent pushes, which need the Mac registered for them.
    UIApplication.shared.registerForRemoteNotifications()
    var address = Self.address(kAudioHardwarePropertyProcessObjectList)
    let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listListener)
    var devices = Self.address(kAudioHardwarePropertyDevices)
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, .main, deviceListener)
    watchMics()
    let seen = Self.processes()
    ActivityLog.add("Calls: watching the mic, \(seen.count) apps with sound in view" + (status == noErr ? "" : ", can't follow changes (\(status))"))
    refresh()
    #endif
  }

  func stop() {
    #if targetEnvironment(macCatalyst)
    guard running else { return }
    running = false
    var address = Self.address(kAudioHardwarePropertyProcessObjectList)
    AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listListener)
    var devices = Self.address(kAudioHardwarePropertyDevices)
    AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, .main, deviceListener)
    for (mic, block) in mics {
      var inUse = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
      AudioObjectRemovePropertyListenerBlock(mic, &inUse, .main, block)
    }
    mics = [:]
    for (process, block) in watched {
      for signal in Self.appSignals {
        var app = Self.address(signal)
        AudioObjectRemovePropertyListenerBlock(process, &app, .main, block)
      }
    }
    watched = [:]
    end()
    #endif
  }

  /// Listening started with `/listen`: to the call that was noticed, or, with none, to
  /// everything the Mac plays. A question about the call still waiting in the thread says what
  /// was chosen.
  func listenByHand(_ answer: String) {
    guard let pressed = Style(rawValue: answer), style == nil else { return }
    style = pressed
    waiting = pressed
    declined = false
    ActivityLog.add("Calls: listening by hand as \(pressed.title)")
    let bundle = call
    Task { await listen(to: bundle) }
    if let id = callId {
      Task { _ = try? await APIClient.shared.post("api/ios/calls/\(id)/answered", body: Answered(style: pressed.rawValue)) }
    }
    begin()
  }

  private struct Answered: Encodable {
    let style: String
  }

  /// The session on the page stopped, by its ✕ or the call ending: the call's sound stops with it.
  /// A call still going isn't asked about again; listening again is `/listen`.
  func sessionEnded() {
    guard style != nil else { return }
    style = nil
    waiting = nil
    if call != nil { declined = true }
    CallCapture.shared.stop()
    // The question it was started from says when it ran.
    if let id = callId {
      Task { _ = try? await APIClient.shared.post("api/ios/calls/\(id)/stopped") }
    }
    ActivityLog.add("Calls: stopped listening")
  }

  /// The Familiar page starting the session, now or once it's loaded.
  private func begin() {
    if AppModel.shared.isShowingFamiliar {
      AppModel.shared.shell.emit("familiar:call", detail: ["type": "start"])
    } else {
      AppModel.shared.route = .familiar(conversationId: nil)
    }
  }

  /// An answer pressed on Familiar's message, sent here by silent push or over the Familiar page's
  /// socket, whichever comes first. One for another device, or for a call already over, is ignored.
  ///
  /// `/listen` sends a `manual` one: listened to whatever has been noticed, so a call Familiar missed,
  /// or a change of mind after Not now.
  func answer(style answer: String, device: String?, call: String?) {
    if let device, device != Session.current.map({ String($0.deviceId) }) { return }
    if call?.hasPrefix("manual") == true {
      if Style(rawValue: answer) != nil { listenByHand(answer) }
      return
    }
    // Not now only stops Familiar asking again by itself: an answer to the question asked again from
    // the Familiar page's strip still counts.
    guard self.call != nil, call == callId, style == nil else { return }
    guard let pressed = Style(rawValue: answer) else {
      declined = true
      ActivityLog.add("Calls: not listening to this one")
      return
    }
    style = pressed
    waiting = pressed
    ActivityLog.add("Calls: listening as \(pressed.title)")
    if let bundle = self.call { Task { await listen(to: bundle) } }
    begin()
  }

  /// The Familiar page taking a press it hasn't started on yet.
  func take() -> String? {
    defer { waiting = nil }
    return waiting?.rawValue
  }

  // MARK: Permission

  /// Notifications, which is how Familiar asks; the mic; and screen and audio recording, which is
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
  /// Every app using an input right now, less Familiar and the Mac's own listening.
  private func refresh(heard: String = "starting") {
    guard running else { return }
    let processes = Self.processes()
    // A listener of its own on each app, kept so it can be taken off again.
    for process in processes where watched[process] == nil {
      let block: AudioObjectPropertyListenerBlock = { _, _ in
        Task { @MainActor in CallWatcher.shared.refresh(heard: "an app's sound") }
      }
      for signal in Self.appSignals {
        var app = Self.address(signal)
        AudioObjectAddPropertyListenerBlock(process, &app, .main, block)
      }
      watched[process] = block
    }
    watched = watched.filter { processes.contains($0.key) }
    let own = getpid()
    let using = processes.compactMap { process -> String? in
      guard Self.read(process, kAudioProcessPropertyIsRunningInput, as: UInt32.self) == 1,
            Self.read(process, kAudioProcessPropertyPID, as: pid_t.self) != own,
            let bundle = Self.bundle(of: process), !bundle.isEmpty,
            !Self.ignored.contains(where: { bundle.lowercased().hasPrefix($0) }) else { return nil }
      return bundle
    }
    let names = Array(Set(using.map(Self.name(of:)))).sorted()
    if names != lastSaid {
      lastSaid = names
      let said = names.isEmpty ? "nothing else is using the mic" : "\(names.joined(separator: ", ")) is using the mic"
      ActivityLog.add("Calls: \(said) (heard from \(heard))")
    }
    changed(using)
  }

  /// A listener on every device that has a mic, added for new ones and taken off ones that are gone.
  private func watchMics() {
    guard running else { return }
    let current = Self.micDevices()
    for mic in current where mics[mic] == nil {
      let block: AudioObjectPropertyListenerBlock = { _, _ in
        Task { @MainActor in CallWatcher.shared.refresh(heard: "a mic starting or stopping") }
      }
      var inUse = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
      AudioObjectAddPropertyListenerBlock(mic, &inUse, .main, block)
      mics[mic] = block
    }
    for (mic, block) in mics where !current.contains(mic) {
      var inUse = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
      AudioObjectRemovePropertyListenerBlock(mic, &inUse, .main, block)
      mics[mic] = nil
    }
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
    // Already listening by hand: this is the call, so it ends when the app lets go, unasked.
    if style != nil {
      call = first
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
    guard Session.isSignedIn, FeatureManager.shared.isOn(.calls) else {
      ActivityLog.add("Calls: not asking about \(Self.name(of: bundle)), Calls is off or signed out")
      return
    }
    call = bundle
    declined = false
    let id = UUID().uuidString.lowercased()
    callId = id
    do {
      _ = try await APIClient.shared.post("api/ios/calls", body: CallBody(app: Self.name(of: bundle), call: id))
      ActivityLog.add("Calls: asked in Familiar about \(Self.name(of: bundle))")
    } catch {
      ActivityLog.add("Calls: couldn't ask about \(Self.name(of: bundle)): \(error.localizedDescription)")
    }
  }

  private struct CallBody: Encodable {
    let app: String
    let call: String
  }

  /// The call's sound starts the moment a button is pressed, so nothing said while the page gets
  /// going is lost from their side.
  private func listen(to bundle: String?) async {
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
    let wasListening = style != nil
    if let call { ActivityLog.add("Calls: \(Self.name(of: call)) let go of the mic") }
    // The server clears the mic row in the Familiar page's strip, and a question nobody answered
    // says the call ended rather than waiting on a call that's over.
    if let id = callId {
      Task { _ = try? await APIClient.shared.post("api/ios/calls/\(id)/ended") }
    }
    callId = nil
    call = nil
    style = nil
    waiting = nil
    declined = false
    AppModel.shared.shell.emit("familiar:call", detail: ["type": "end"])
    guard wasListening else { return }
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

  /// Every sound device with an input stream.
  private static func micDevices() -> [AudioObjectID] {
    var address = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.filter { device in
      var streams = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain,
      )
      var streamSize: UInt32 = 0
      return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr && streamSize > 0
    }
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
