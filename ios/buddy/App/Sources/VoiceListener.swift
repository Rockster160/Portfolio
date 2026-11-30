import AVFoundation
import Speech
import UIKit

/// Hands-free listening for a Buddy thread (`voice/session.js` on the page). The mic stays open and
/// the page hears the utterance in progress as `buddy:voice` events, whole each time. The page decides
/// when an utterance has ended and what it means; this only starts a fresh one when told (`cut`).
///
/// Recognition stays on the phone where it can, so it keeps working with no signal and nothing said
/// leaves the phone except the messages that are sent.
@MainActor
final class VoiceListener {
  static let shared = VoiceListener()

  enum VoiceError: LocalizedError {
    case notAllowed
    case unavailable

    var errorDescription: String? {
      switch self {
      case .notAllowed: return "Buddy needs the microphone and speech recognition, in Settings."
      case .unavailable: return "Speech recognition isn't available right now."
      }
    }
  }

  /// A request that keeps failing before hearing anything is a recognizer that can't run, not a quiet
  /// room, so after this many in a row it stops and says so.
  private static let failureLimit = 3

  private let engine = AVAudioEngine()
  private let feed = AudioFeed()
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var generation = 0
  private var failures = 0
  private var observers: [NSObjectProtocol] = []
  /// What an utterance said before its request ended on its own (a long silence, or the recognizer's
  /// own limit). The page is still waiting for the pause to end it, so the next request's words are
  /// added on rather than replacing it. A `cut` is the only thing that clears it.
  private var carried = ""
  /// Words the recognizer should lean towards: the pet's name, which it has never heard of, and the
  /// phrases the page listens for. Sent by the page each time it starts.
  private var hints: [String] = []
  private(set) var listening = false

  func start(hints: [String] = []) async throws {
    if listening { return }
    self.hints = Array(hints.prefix(100))
    guard await Self.speechAuthorization() == .authorized,
          await AVAudioApplication.requestRecordPermission() else { throw VoiceError.notAllowed }
    guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { throw VoiceError.unavailable }

    self.recognizer = recognizer
    let session = AVAudioSession.sharedInstance()
    // Mixed, so music or directions in the car keep playing while it listens.
    try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
    try session.setActive(true)
    try startAudio()
    listening = true
    failures = 0
    carried = ""
    begin()
    // Hands-free means nobody is touching the screen to keep it awake.
    UIApplication.shared.isIdleTimerDisabled = true
    observe()
  }

  /// The utterance the page had is over; whatever is heard next is a new one. Answers once the new
  /// request is listening.
  func cut() {
    guard listening else { return }
    carried = ""
    begin()
  }

  func stop(reason: String? = nil, quietly: Bool = true) {
    guard listening else { return }
    listening = false
    generation += 1
    task?.cancel()
    task = nil
    request?.endAudio()
    request = nil
    feed.set(nil)
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    UIApplication.shared.isIdleTimerDisabled = false
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers = []
    if !quietly { send(["type": "stopped", "error": reason ?? NSNull()]) }
  }

  // MARK: Audio

  private func startAudio() throws {
    let input = engine.inputNode
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: Self.tap(into: feed))
    engine.prepare()
    try engine.start()
  }

  /// A new input (the car's mic, AirPods) arrives with its own format, so the tap is put back on it.
  private func restartAudio() {
    guard listening else { return }
    engine.stop()
    do {
      try startAudio()
      begin()
    } catch {
      stop(reason: error.localizedDescription, quietly: false)
    }
  }

  private func observe() {
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      Task { @MainActor in
        guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        self?.restartAudio()
      }
    })
    observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      Task { @MainActor in
        guard let raw, let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
              reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
        self?.restartAudio()
      }
    })
    // The page can't hear anything while the app is in the background, so listening stops with it,
    // without a word: the page saw itself hidden and starts it again when it's back on screen, and a
    // late event could land after that restart.
    observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.stop() }
    })
  }

  // MARK: Recognition

  /// A fresh request, taking the audio from here on.
  private func begin() {
    guard let recognizer else { return }
    generation += 1
    let id = generation
    let next = SFSpeechAudioBufferRecognitionRequest()
    next.shouldReportPartialResults = true
    next.taskHint = .dictation
    next.addsPunctuation = true
    next.contextualStrings = hints
    if recognizer.supportsOnDeviceRecognition { next.requiresOnDeviceRecognition = true }
    feed.set(next)
    task?.cancel()
    request?.endAudio()
    request = next
    task = recognizer.recognitionTask(with: next, resultHandler: Self.results(id: id, to: self))
  }

  private func heard(id: Int, text: String?, isFinal: Bool, failed: Bool) {
    guard listening, id == generation else { return }
    if let text, !text.isEmpty {
      failures = 0
      send(["type": "partial", "text": [carried, text].filter { !$0.isEmpty }.joined(separator: " ")])
    }
    guard isFinal || failed else { return }

    if let text, !text.isEmpty { carried = [carried, text].filter { !$0.isEmpty }.joined(separator: " ") }
    if failed && (text ?? "").isEmpty { failures += 1 }
    if failures >= Self.failureLimit {
      stop(reason: VoiceError.unavailable.localizedDescription, quietly: false)
      return
    }
    begin()
  }

  private func send(_ detail: [String: Any]) {
    AppModel.shared.shell.emit("buddy:voice", detail: detail)
  }

  // MARK: Off the main actor

  /// Built outside the main actor: the tap runs on the audio thread.
  nonisolated private static func tap(into feed: AudioFeed) -> AVAudioNodeTapBlock {
    { buffer, _ in feed.append(buffer) }
  }

  /// Built outside the main actor: results arrive on the recognizer's own queue.
  nonisolated private static func results(id: Int, to listener: VoiceListener) -> (SFSpeechRecognitionResult?, Error?) -> Void {
    { result, error in
      let text = result?.bestTranscription.formattedString
      let isFinal = result?.isFinal ?? false
      let failed = error != nil
      Task { @MainActor in listener.heard(id: id, text: text, isFinal: isFinal, failed: failed) }
    }
  }

  nonisolated private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
  }
}

/// The request the audio thread is feeding, swapped from the main actor on each `cut`.
private final class AudioFeed: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?

  func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
    lock.lock()
    request = next
    lock.unlock()
  }

  func append(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    let current = request
    lock.unlock()
    current?.append(buffer)
  }
}
