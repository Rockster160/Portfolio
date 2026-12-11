import AVFoundation
import SwiftUI
import WatchKit

/// Records what's said for a voice hot link. The watch has no speech recognizer, so the server
/// turns the audio into words; the recording is cut into pieces at the pauses between phrases and
/// each piece goes as soon as it's cut, so the words show up while the rest is still being said.
/// Each piece carries what was heard before it, so a sentence split across two reads as one.
@MainActor
final class VoiceRecorder: ObservableObject {
  enum State: Equatable {
    case starting
    case listening
    /// Stopped, and waiting on the last pieces' words.
    case finishing
    case failed(String)
  }

  @Published private(set) var state: State = .starting
  /// How loud it is right now, 0 to 1, for the mic to pulse with.
  @Published private(set) var level: CGFloat = 0
  /// Every piece's words so far, in order.
  @Published private(set) var heard = ""
  /// Something else has the mic (a call, Siri, an alarm), and it's taken back once it's free.
  @Published private(set) var micTaken = false

  /// How long a phrase has to run before a pause can end its piece: a shorter one gives the server
  /// too little to go on.
  private static let shortestPiece: TimeInterval = 1.5
  /// How long it has to stay quiet to count as a pause between phrases.
  private static let pause: TimeInterval = 0.7
  /// A piece is cut here even without a pause, so someone talking without stopping still sees words.
  private static let longestPiece: TimeInterval = 15
  /// Above the room's own noise by this much is someone talking, and within this much of it is quiet.
  private static let speechAboveFloor: Float = 12
  private static let quietAboveFloor: Float = 6
  /// How fast the room's noise floor is let rise, in decibels a tick, so a noisier room is learned.
  private static let floorRise: Float = 0.05
  private static let tick: Duration = .milliseconds(100)

  private struct Piece {
    var id = UUID()
    var url: URL
    var text: String?
    var failed = false
  }

  private var recorder: AVAudioRecorder?
  private var pieces: [Piece] = []
  private var sending: [UUID: Task<Void, Never>] = [:]
  private var metering: Task<Void, Never>?
  private var floor: Float = 0
  private var spoke = false
  private var quietSince: Date?

  func start() async {
    state = .starting
    guard await AVAudioApplication.requestRecordPermission() else {
      state = .failed("Arcana Familiar can't use the mic. Turn it on in Settings › Privacy › Microphone.")
      return
    }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .default)
      floor = 0
      try beginPiece()
    } catch {
      state = .failed("The mic didn't start: \(error.localizedDescription)")
      return
    }
    state = .listening
    WKInterfaceDevice.current().play(.start)
    metering = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: Self.tick)
        self?.measure()
      }
    }
  }

  /// Stops, and waits for every piece's words. Nil when it didn't work, with `state` saying why.
  func finish() async -> String? {
    guard state == .listening || isRetryable else { return nil }
    if state == .listening {
      WKInterfaceDevice.current().play(.stop)
      // With the mic taken away, the last piece was already sent or dropped when it was lost.
      let open = recorder != nil
      stopListening()
      // The last piece always goes when it's the only one, in case the room was too loud to tell
      // talking from noise. Otherwise a last stretch of silence stays behind.
      if open, let last = pieces.indices.last, spoke || pieces.count == 1 { send(last) }
    }
    state = .finishing
    for index in pieces.indices where pieces[index].failed { send(index) }
    for task in sending.values { await task.value }

    if pieces.contains(where: \.failed) {
      state = .failed("The words didn't come back. Check the connection and try again.")
      return nil
    }
    let words = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty else {
      state = .failed("Didn't hear anything.")
      return nil
    }
    cleanUp()
    return words
  }

  /// Whether a failure can be fixed by sending the pieces again, rather than by speaking again.
  var isRetryable: Bool {
    if case .failed = state { return pieces.contains(where: \.failed) }
    return false
  }

  /// Starts over from nothing, after hearing nothing.
  func restart() async {
    cleanUp()
    heard = ""
    await start()
  }

  func cancel() {
    stopListening()
    for task in sending.values { task.cancel() }
    cleanUp()
  }

  private func beginPiece() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
    // Small and clear enough for speech: mono at 16 kHz, which is what transcription hears at.
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 16_000,
      AVNumberOfChannelsKey: 1,
      AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
    ]
    // Made active again for every piece, since an interruption leaves the session switched off.
    try AVAudioSession.sharedInstance().setActive(true)
    let recorder = try AVAudioRecorder(url: url, settings: settings)
    recorder.isMeteringEnabled = true
    guard recorder.record() else { throw RecordingError.didNotStart }
    self.recorder = recorder
    pieces.append(Piece(url: url))
    spoke = false
    quietSince = nil
    micTaken = false
  }

  private enum RecordingError: LocalizedError {
    case didNotStart
    var errorDescription: String? { "the recorder wouldn't start" }
  }

  /// Each tick: the level for the mic, and whether a pause has ended the piece. Only a tap ends the
  /// listening: a recorder something else stopped is replaced here, every tick until one starts.
  private func measure() {
    guard state == .listening else { return }
    guard let recorder, recorder.isRecording else {
      micTaken = true
      level = 0
      return cut(sending: spoke)
    }
    recorder.updateMeters()
    let power = recorder.averagePower(forChannel: 0)
    level = CGFloat(max(0, min(1, (power + 50) / 50)))

    floor = floor == 0 ? power : min(power, floor + Self.floorRise)
    let now = Date()
    if power > floor + Self.speechAboveFloor {
      spoke = true
      quietSince = nil
    } else if power < floor + Self.quietAboveFloor {
      quietSince = quietSince ?? now
    }

    let length = recorder.currentTime
    let paused = quietSince.map { now.timeIntervalSince($0) >= Self.pause } ?? false
    if spoke && length >= Self.shortestPiece && paused {
      cut(sending: true)
    } else if length >= Self.longestPiece {
      // A piece with nobody talking in it is dropped: sent, it can come back as words never said.
      cut(sending: spoke)
    }
  }

  /// Ends the piece being recorded and starts the next. A next one that won't start is left for the
  /// following tick to try again, so the mic stays open until a tap closes it.
  private func cut(sending: Bool) {
    if let recorder, let index = pieces.indices.last {
      recorder.stop()
      self.recorder = nil
      if sending {
        send(index)
      } else {
        try? FileManager.default.removeItem(at: pieces[index].url)
      }
    }
    try? beginPiece()
  }

  private struct Reply: Decodable {
    var text: String
  }

  /// A piece's words land by its id: one that comes back after a cancel finds nothing to land on.
  private func send(_ index: Int) {
    pieces[index].failed = false
    let id = pieces[index].id
    let url = pieces[index].url
    let before = pieces[..<index].compactMap(\.text).joined(separator: " ")
    sending[id] = Task { [weak self] in
      do {
        let audio = try Data(contentsOf: url)
        let reply = try await APIClient.shared.upload(
          "api/ios/transcriptions",
          fields: before.isEmpty ? [:] : ["prompt": before],
          file: (name: "file", filename: "voice.m4a", mimeType: "audio/mp4", data: audio),
          as: Reply.self,
        )
        self?.took(reply.text, for: id)
      } catch {
        self?.missed(id)
      }
      self?.sending[id] = nil
    }
  }

  private func took(_ text: String, for id: UUID) {
    guard let index = pieces.firstIndex(where: { $0.id == id }) else { return }
    pieces[index].text = text
    heard = pieces.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: " ")
  }

  private func missed(_ id: UUID) {
    guard let index = pieces.firstIndex(where: { $0.id == id }) else { return }
    pieces[index].failed = true
  }

  private func stopListening() {
    metering?.cancel()
    metering = nil
    recorder?.stop()
    recorder = nil
    level = 0
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func cleanUp() {
    for piece in pieces { try? FileManager.default.removeItem(at: piece.url) }
    pieces = []
    sending = [:]
  }
}
