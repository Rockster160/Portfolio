import AVFoundation
import Speech
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Hands-free listening for a Familiar thread (`voice/session.js` on the page). The mic stays open and
/// the page hears the utterance in progress as `familiar:voice` events, whole each time. The page decides
/// when an utterance has ended and what it means; this only starts a fresh one when told (`cut`).
///
/// Recognition stays on the phone where it can, so it keeps working with no signal and nothing said
/// leaves the phone except the messages that are sent.
///
/// For a meeting or interview the page also asks for speakers (`speakers()`). A `SpeakerTracker` then
/// hears the same audio, and each partial carries `runs`: the utterance split by who said it. Words
/// are placed by time, all on one clock, the seconds of audio the tap has seen: the recognizer times
/// each word from the start of its request, and the request's start is read off that clock.
@MainActor
final class VoiceListener {
  static let shared = VoiceListener()

  enum VoiceError: LocalizedError {
    case notAllowed
    case unavailable

    var errorDescription: String? {
      switch self {
      case .notAllowed: return "Arcana Familiar needs the microphone and speech recognition, in Settings."
      case .unavailable: return "Speech recognition isn't available right now."
      }
    }
  }

  /// A request that keeps failing before hearing anything is a recognizer that can't run, not a quiet
  /// room, so after this many in a row it stops and says so.
  private static let failureLimit = 3

  /// Replaced, not reused, after iOS resets its audio services: the old one is dead from then on.
  private var engine = AVAudioEngine()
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

  /// One word as heard, at its time on the feed's clock.
  private struct Word {
    let text: String
    let time: Double
  }

  /// Telling speakers apart, once the page asked.
  private var tracker: SpeakerTracker?
  private var spans: [SpeakerTracker.Span] = []
  /// Where the current request started on the feed's clock, and the clock when each of its words
  /// was first seen, for a recognizer that leaves a partial's words untimed.
  private var requestStart = 0.0
  private var firstSeen: [Double] = []
  private var words: [Word] = []
  private var carriedWords: [Word] = []
  private var latestText = ""

  /// How long after a word is said it first shows up in a partial, roughly. Only used to place
  /// words the recognizer didn't time.
  private static let recognitionLag = 0.8

  /// A word this close to someone's stretch of talk, but outside it, is still theirs: the two
  /// clocks don't line up to the frame.
  private static let speakerSlack = 0.6

  func start(hints: [String] = []) async throws {
    if listening { return }
    self.hints = Array(hints.prefix(100))
    guard await Self.speechAuthorization() == .authorized,
          await AVAudioApplication.requestRecordPermission() else { throw VoiceError.notAllowed }
    guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { throw VoiceError.unavailable }

    self.recognizer = recognizer
    // A recording kept the mic going while this was stopped; it carries on as it is.
    if !engine.isRunning {
      try configureSession()
      try startAudio()
      observe()
    }
    listening = true
    failures = 0
    carried = ""
    carriedWords = []
    begin()
    // Hands-free means nobody is touching the screen to keep it awake.
    AppPlatform.keepAwake(true)
    VoiceRecorder.shared.heard(true)
  }

  /// The utterance the page had is over; whatever is heard next is a new one. Answers once the new
  /// request is listening.
  func cut() {
    guard listening else { return }
    carried = ""
    carriedWords = []
    begin()
  }

  /// Starts telling who's speaking. Answers once it's ready to, which the first time means fetching
  /// the model; until then, partials carry no runs.
  func speakers() async throws {
    guard listening else { throw VoiceError.unavailable }
    if tracker != nil { return }

    let next = SpeakerTracker { [weak self] spans in
      Task { @MainActor in self?.placed(spans) }
    }
    try await next.prepare()
    guard listening, tracker == nil else {
      next.close()
      return
    }
    tracker = next
    feed.track(next)
  }

  /// Stops transcribing. A recording keeps the mic going without it (the app in the background, a
  /// recognizer that gave out), and what isn't heard live is read off the recording afterwards.
  func stop(reason: String? = nil, quietly: Bool = true) {
    guard listening else { return }
    listening = false
    generation += 1
    task?.cancel()
    task = nil
    request?.endAudio()
    request = nil
    feed.set(nil)
    feed.track(nil)
    tracker?.close()
    tracker = nil
    spans = []
    words = []
    carriedWords = []
    VoiceRecorder.shared.heard(false)
    if !VoiceRecorder.shared.recording { stopAudio() }
    if !quietly { send(["type": "stopped", "error": reason ?? NSNull()]) }
  }

  /// Records what's heard for notes in `session` until `stopRecording`, whatever happens to the
  /// transcribing in between. Only while listening: this never turns the mic on by itself.
  ///
  /// During a call on the Mac the mic is recorded as the `me` side and the call's sound as `them`.
  /// Unless the call is taken as chat, the call's sound is also mixed into what the recognizer
  /// hears, so the words on the page are both sides'; in chat, only what's said here is a message.
  func record(session: String, conversationId: String?, style: String) {
    guard listening else { return }
    let call = CallWatcher.shared.recordingCall
    VoiceRecorder.shared.start(session: session, conversationId: conversationId, style: style, side: call ? "me" : nil)
    VoiceRecorder.shared.heard(true)
    feed.record(VoiceRecorder.shared)
    if call {
      VoiceRecorder.theirs.start(session: session, conversationId: conversationId, style: style, side: "them")
      feed.mix(style == CallWatcher.Style.chat.rawValue ? nil : CallCapture.shared.mix)
    }
    Task { await VoicePieceUploads.shared.flush() }
  }

  func stopRecording() {
    CallWatcher.shared.sessionEnded()
    feed.record(nil)
    feed.mix(nil)
    VoiceRecorder.shared.stop()
    if VoiceRecorder.theirs.recording { VoiceRecorder.theirs.stop() }
    if !listening { stopAudio() }
  }

  private func stopAudio() {
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
    AppPlatform.keepAwake(false)
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers = []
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
    guard listening || VoiceRecorder.shared.recording else { return }
    engine.stop()
    do {
      try startAudio()
      guard listening else { return }
      carryOver()
      begin()
    } catch {
      stop(reason: error.localizedDescription, quietly: false)
    }
  }

  /// After a reset of iOS's audio services every engine and session setting is gone, so both are
  /// made again from nothing.
  private func rebuildAudio() {
    guard listening || VoiceRecorder.shared.recording else { return }
    engine.inputNode.removeTap(onBus: 0)
    engine = AVAudioEngine()
    do {
      try configureSession()
    } catch {
      stop(reason: error.localizedDescription, quietly: false)
      return
    }
    restartAudio()
  }

  /// The phone's audio session. A Mac has none: the engine takes the input macOS has chosen.
  private func configureSession() throws {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    // Mixed, so music or directions in the car keep playing while it listens.
    try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
    try session.setActive(true)
    #endif
  }

  private func observe() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    #if os(iOS)
    observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      Task { @MainActor in
        guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        self?.restartAudio()
      }
    })
    #endif
    // The system stops the engine by itself when the hardware's setup changes under it (a sample
    // rate, a channel count, another app taking the session, a new mic on the Mac), and says so
    // only here.
    observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
      let changed = note.object as AnyObject?
      Task { @MainActor in
        guard let self, changed === self.engine else { return }
        self.restartAudio()
      }
    })
    // An interruption that never said it ended (Siri, another app's recording) leaves the engine
    // off; coming back to the app is the next chance to notice.
    #if os(iOS)
    let becameActive = UIApplication.didBecomeActiveNotification
    #else
    let becameActive = NSApplication.didBecomeActiveNotification
    #endif
    observers.append(center.addObserver(forName: becameActive, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self, !self.engine.isRunning else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        self.restartAudio()
      }
    })
    #if os(iOS)
    observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.rebuildAudio() }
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
    // late event could land after that restart. A recording carries on in the background. The Mac
    // app's page keeps running behind other apps, so it keeps listening.
    observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.stop() }
    })
    #endif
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
    requestStart = feed.now
    firstSeen = []
    words = []
    latestText = ""
    feed.set(next)
    task?.cancel()
    request?.endAudio()
    request = next
    task = recognizer.recognitionTask(with: next, resultHandler: Self.results(id: id, to: self))
  }

  private func heard(id: Int, text: String?, pieces: [Piece], isFinal: Bool, failed: Bool) {
    guard listening, id == generation else { return }
    if let text, !text.isEmpty {
      failures = 0
      latestText = text
      words = timed(pieces)
      sendPartial()
    }
    guard isFinal || failed else { return }

    // A request that heard nothing at all is one that couldn't run; one that ends with an error
    // after hearing words just stopped, and its words are as good as a final result's.
    if failed && latestText.isEmpty { failures += 1 }
    carryOver()
    if failures >= Self.failureLimit {
      stop(reason: VoiceError.unavailable.localizedDescription, quietly: false)
      return
    }
    begin()
  }

  /// The request ending without a `cut` is the recognizer's doing, not the end of the utterance,
  /// so what it heard stays at the front of the next one. An error ends a request with no result,
  /// so this goes by the last words it reported rather than the result it ended with.
  private func carryOver() {
    guard !latestText.isEmpty else { return }
    carried = [carried, latestText].filter { !$0.isEmpty }.joined(separator: " ")
    carriedWords += words
    latestText = ""
    words = []
  }

  // MARK: Speakers

  /// The words of a partial on the feed's clock: where the recognizer timed them, and otherwise
  /// about when they first showed up.
  private func timed(_ pieces: [Piece]) -> [Word] {
    let now = feed.now
    while firstSeen.count < pieces.count { firstSeen.append(now - Self.recognitionLag) }
    let untimed = pieces.allSatisfy { $0.timestamp == 0 && $0.duration == 0 }
    return pieces.enumerated().map { index, piece in
      let time = untimed ? firstSeen[index] : requestStart + piece.timestamp + piece.duration / 2
      return Word(text: piece.text, time: time)
    }
  }

  private func sendPartial() {
    let text = [carried, latestText].filter { !$0.isEmpty }.joined(separator: " ")
    guard !text.isEmpty else { return }

    var detail: [String: Any] = ["type": "partial", "text": text]
    if tracker != nil { detail["runs"] = runs() }
    send(detail)
  }

  /// Newer stretches from the tracker. The words being said are labeled again with them, since the
  /// tracker runs about a second behind the recognizer.
  private func placed(_ spans: [SpeakerTracker.Span]) {
    guard listening, tracker != nil else { return }
    self.spans = spans
    if !latestText.isEmpty || !carried.isEmpty { sendPartial() }
  }

  /// The utterance split by who said it. A word nobody is placed at yet goes with the word before
  /// it, or the one after when it's first.
  private func runs() -> [[String: Any]] {
    let all = carriedWords + words
    var speakers = all.map { speaker(at: $0.time) }
    for index in speakers.indices.dropFirst() where speakers[index] == nil {
      speakers[index] = speakers[index - 1]
    }
    for index in speakers.indices.reversed().dropFirst() where speakers[index] == nil {
      speakers[index] = speakers[index + 1]
    }

    var runs: [(speaker: Int?, words: [String])] = []
    for (word, speaker) in zip(all, speakers) {
      if let last = runs.last, last.speaker == speaker {
        runs[runs.count - 1].words.append(word.text)
      } else {
        runs.append((speaker, [word.text]))
      }
    }
    return runs.map { run in
      ["speaker": run.speaker.map { $0 as Any } ?? NSNull(), "text": run.words.joined(separator: " ")]
    }
  }

  private func speaker(at time: Double) -> Int? {
    var nearest: (speaker: Int, gap: Double)?
    for span in spans {
      if time >= span.start && time <= span.end { return span.speaker }
      let gap = time < span.start ? span.start - time : time - span.end
      if gap <= Self.speakerSlack && gap < (nearest?.gap ?? .infinity) { nearest = (span.speaker, gap) }
    }
    return nearest?.speaker
  }

  private func send(_ detail: [String: Any]) {
    AppModel.shared.shell.emit("familiar:voice", detail: detail)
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
      let pieces = result.map { Self.pieces(of: $0.bestTranscription) } ?? []
      let isFinal = result?.isFinal ?? false
      let failed = error != nil
      Task { @MainActor in listener.heard(id: id, text: text, pieces: pieces, isFinal: isFinal, failed: failed) }
    }
  }

  /// Each word with its time from the start of the request. A word's text runs up to the next word,
  /// so the punctuation after it stays with it.
  nonisolated private static func pieces(of transcription: SFTranscription) -> [Piece] {
    let whole = transcription.formattedString as NSString
    let segments = transcription.segments
    return segments.enumerated().map { index, segment in
      let start = segment.substringRange.location
      let end = index + 1 < segments.count ? segments[index + 1].substringRange.location : whole.length
      let range = NSRange(location: start, length: max(0, min(end, whole.length) - start))
      let text = whole.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
      return Piece(text: text, timestamp: segment.timestamp, duration: segment.duration)
    }
  }

  nonisolated private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
  }
}

/// One recognized word, with its time from the start of the request it was heard in.
private struct Piece: Sendable {
  let text: String
  let timestamp: Double
  let duration: Double
}

/// The request the audio thread is feeding, swapped from the main actor on each `cut`, and the
/// speaker tracker when there is one. It also keeps the clock: seconds of audio heard since
/// listening started, which is what words and speakers are both placed on.
private final class AudioFeed: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var tracker: SpeakerTracker?
  private var recorder: VoiceRecorder?
  /// A call's sound, added into what's heard (but not what's recorded) during a call on the Mac.
  private var callMix: CallMix?
  private var heard = 0.0

  var now: Double { lock.withLock { heard } }

  func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
    lock.withLock { request = next }
  }

  func track(_ next: SpeakerTracker?) {
    lock.withLock { tracker = next }
  }

  func record(_ next: VoiceRecorder?) {
    lock.withLock { recorder = next }
  }

  func mix(_ next: CallMix?) {
    lock.withLock { callMix = next }
  }

  func append(_ buffer: AVAudioPCMBuffer) {
    let (current, tracker, recorder, mix, at) = lock.withLock {
      () -> (SFSpeechAudioBufferRecognitionRequest?, SpeakerTracker?, VoiceRecorder?, CallMix?, Double) in
      let at = heard
      heard += Double(buffer.frameLength) / buffer.format.sampleRate
      return (request, tracker, recorder, callMix, at)
    }
    // The mic alone is recorded: the call's side has a recording of its own.
    recorder?.append(buffer)
    let heard = mix?.mixed(buffer) ?? buffer
    current?.append(heard)
    tracker?.append(heard, at: at)
  }
}
