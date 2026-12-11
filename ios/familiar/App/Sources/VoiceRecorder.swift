import Accelerate
import AVFoundation
import CoreAudio
@preconcurrency import Speech
import UIKit

/// The sound of notes taken out loud (`voice/session.js`), recorded beside the live transcript so
/// what was said is never only as good as what the recognizer made of it. It hears the same tap as
/// the recognizer, through `AudioFeed`.
///
/// Recorded in pieces of about a minute, each a finished file the moment it closes, so a crash costs
/// the piece being recorded and nothing before it. A closed piece waits on disk beside a note of what
/// it is (`Piece`) until the server has it (`VoicePieceUploads`).
///
/// It keeps recording while the app is in the background, when the recognizer can't run. A piece
/// says whether it was transcribed live (`heard`); one that wasn't is read on the phone afterwards,
/// and what it said goes to the notes with it. A piece starts afresh whenever that changes, so no
/// piece is half one and half the other.
///
/// Pieces stay on the device while the recording goes on and go up once it stops, so a long one
/// costs no bandwidth while it's being made. A piece with nothing louder than a quiet room in it is
/// dropped as it closes, except the last, which is what tells the server the recording is whole.
///
/// A call on the Mac (CallWatcher) is recorded as two sides on one clock: this one hears the mic as
/// the `me` side, and `theirs` records what the call plays (CallCapture) as the `them` side. Their
/// side is never read on the Mac: the Mini reads both once the call is over.
final class VoiceRecorder: @unchecked Sendable {
  struct Piece: Codable {
    let session: String
    let piece: String
    let startedAt: Date
    var duration: Double
    let conversationId: String?
    let style: String
    let heard: Bool
    /// What the phone read off a piece nobody heard live, once it has.
    var text: String?
    var readAttempts: Int?
    /// The piece the recording ended on, which tells the server the whole of it can be read.
    var last: Bool?
    /// Which side of a call it is: `me` or `them`. Nil for everything else.
    var side: String?
  }

  private struct Session {
    let id: String
    let conversationId: String?
    let style: String
    let side: String?
  }

  /// About how long a piece runs. A crash loses at most the one being recorded.
  private static let pieceSeconds = 60.0

  /// The loudest a piece can get and still be dropped as silence: about -36 dB, above a quiet
  /// room's hum and well below anyone speaking.
  private static let silence: Float = 0.015

  /// The sessions being recorded right now, by either recorder: their pieces wait to go up.
  private static let activeLock = NSLock()
  nonisolated(unsafe) private static var active: [ObjectIdentifier: String] = [:]

  static func isRecording(session: String) -> Bool {
    activeLock.withLock { active.values.contains(session) }
  }

  static let shared = VoiceRecorder()
  /// The other side of a call on the Mac.
  static let theirs = VoiceRecorder()

  static let folder: URL = {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    var url = base.appendingPathComponent("VoicePieces", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
    return url
  }()

  // Everything below is only touched on `queue`.
  private let queue = DispatchQueue(label: "com.ardesian.arcana-familiar.recorder")
  private var session: Session?
  private var live = false
  private var file: AVAudioFile?
  /// What the file was opened for. Compared rather than the file's own format, which the Mac's mic
  /// never matches exactly, so every buffer would start a piece of its own.
  private var fileFormat: AVAudioFormat?
  private var current: Piece?
  private var frames: AVAudioFramePosition = 0
  private var loudest: Float = 0

  // Read from the tap's thread too.
  private let lock = NSLock()
  private var isRecording = false
  var recording: Bool { lock.withLock { isRecording } }

  func start(session id: String, conversationId: String?, style: String, side: String? = nil) {
    lock.withLock { isRecording = true }
    Self.activeLock.withLock { Self.active[ObjectIdentifier(self)] = id }
    queue.async {
      if self.session?.id == id && self.session?.side == side { return }
      self.close()
      self.session = Session(id: id, conversationId: conversationId, style: style, side: side)
    }
  }

  /// Whether the recognizer is transcribing live from here on.
  func heard(_ live: Bool) {
    queue.async {
      guard self.live != live else { return }
      self.close()
      self.live = live
    }
  }

  /// From the tap's thread. The buffer is copied: the tap reuses its own once this returns.
  func append(_ buffer: AVAudioPCMBuffer) {
    guard recording, let copy = Self.copy(buffer) else { return }
    queue.async { self.write(copy) }
  }

  func stop() {
    lock.withLock { isRecording = false }
    queue.async {
      _ = Self.activeLock.withLock { Self.active.removeValue(forKey: ObjectIdentifier(self)) }
      self.close(last: true)
      self.session = nil
    }
  }

  // MARK: On the queue

  private func write(_ buffer: AVAudioPCMBuffer) {
    guard let session else { return }
    if file != nil, !Self.same(fileFormat, buffer.format) { close() }
    if file == nil { open(session, format: buffer.format) }
    guard let file else { return }

    do {
      try file.write(from: buffer)
      frames += AVAudioFramePosition(buffer.frameLength)
      loudest = max(loudest, Self.peak(buffer))
    } catch {
      close()
      return
    }
    if Double(frames) / buffer.format.sampleRate >= Self.pieceSeconds { close() }
  }

  private func open(_ session: Session, format: AVAudioFormat) {
    let piece = Piece(
      session: session.id,
      piece: UUID().uuidString.lowercased(),
      startedAt: Date(),
      duration: 0,
      conversationId: session.conversationId,
      style: session.style,
      heard: live || session.side == "them",
      side: session.side,
    )
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channelCount,
      AVEncoderBitRateKey: 48_000 * Int(format.channelCount),
    ]
    file = try? AVAudioFile(
      forWriting: Self.audioURL(piece.piece),
      settings: settings,
      commonFormat: format.commonFormat,
      interleaved: format.isInterleaved,
    )
    current = file == nil ? nil : piece
    fileFormat = file == nil ? nil : format
    frames = 0
    loudest = 0
  }

  /// Letting go of the file is what finishes it; the note beside it goes after, so a piece with a
  /// note is always one that can be played.
  private func close(last: Bool = false) {
    guard let file, var piece = current else { return }
    piece.duration = Double(frames) / file.processingFormat.sampleRate
    if last { piece.last = true }
    let quiet = loudest < Self.silence
    self.file = nil
    fileFormat = nil
    current = nil
    frames = 0
    loudest = 0
    guard piece.duration > 0, last || !quiet else {
      try? FileManager.default.removeItem(at: Self.audioURL(piece.piece))
      return
    }
    Self.save(piece)
    Task { await VoicePieceUploads.shared.flush() }
  }

  /// The same audio, whatever else the two descriptions carry (the Mac's mic adds a channel layout
  /// that makes otherwise identical formats unequal).
  private static func same(_ format: AVAudioFormat?, _ other: AVAudioFormat) -> Bool {
    guard let format else { return false }
    return format.sampleRate == other.sampleRate &&
      format.channelCount == other.channelCount &&
      format.commonFormat == other.commonFormat &&
      format.isInterleaved == other.isInterleaved
  }

  /// The loudest sample in a buffer, 0 to 1.
  private static func peak(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channels = buffer.floatChannelData else { return 1 }
    let count = vDSP_Length(buffer.frameLength)
    var loudest: Float = 0
    for channel in 0..<Int(buffer.format.channelCount) {
      var value: Float = 0
      vDSP_maxmgv(channels[channel], buffer.stride, &value, count)
      loudest = max(loudest, value)
    }
    return loudest
  }

  // MARK: Files

  static func audioURL(_ piece: String) -> URL {
    folder.appendingPathComponent("\(piece).m4a")
  }

  static func noteURL(_ piece: String) -> URL {
    folder.appendingPathComponent("\(piece).json")
  }

  static func save(_ piece: Piece) {
    guard let data = try? SharedStore.encoder.encode(piece) else { return }
    try? data.write(to: noteURL(piece.piece), options: .atomic)
  }

  /// A piece being recorded when the app was killed never got its note, and can't be played.
  private static let orphanAge: TimeInterval = 3600

  static func clearOrphans() {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasSuffix(".m4a") {
      let piece = String(name.dropLast(4))
      let audio = audioURL(piece)
      guard !FileManager.default.fileExists(atPath: noteURL(piece).path) else { continue }
      let modified = (try? audio.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      if let modified, Date().timeIntervalSince(modified) > orphanAge { try? FileManager.default.removeItem(at: audio) }
    }
  }

  /// Every closed piece still on the phone, oldest first.
  static func waiting() -> [Piece] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.compactMap { name in
      guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
      return try? SharedStore.decoder.decode(Piece.self, from: data)
    }.sorted { $0.startedAt < $1.startedAt }
  }

  static func remove(_ piece: Piece) {
    try? FileManager.default.removeItem(at: audioURL(piece.piece))
    try? FileManager.default.removeItem(at: noteURL(piece.piece))
  }

  static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
    copy.frameLength = buffer.frameLength
    let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    for (source, target) in zip(from, to) {
      guard let sourceData = source.mData, let targetData = target.mData else { continue }
      memcpy(targetData, sourceData, Int(min(source.mDataByteSize, target.mDataByteSize)))
    }
    return copy
  }
}

/// Sends closed pieces to the server, oldest first, and lets go of each once it's there. Run when a
/// piece closes and when the app comes back to the front, and every run sends everything waiting,
/// so one that missed is caught up by the next.
actor VoicePieceUploads {
  static let shared = VoicePieceUploads()

  /// A piece the phone can't read after this many tries goes up as sound alone.
  private static let readTries = 3

  private var running = false
  private var again = false

  func flush() async {
    if running {
      again = true
      return
    }
    running = true
    defer { running = false }
    VoiceRecorder.clearOrphans()
    repeat {
      again = false
      // A recording still going keeps its pieces until it stops.
      for piece in VoiceRecorder.waiting() where !VoiceRecorder.isRecording(session: piece.session) {
        guard await send(piece) else { return }
      }
    } while again
  }

  /// False when the server couldn't be reached, which holds up the rest until the next run.
  private func send(_ piece: VoiceRecorder.Piece) async -> Bool {
    var piece = piece
    if !piece.heard && piece.text == nil {
      // The recognizer only runs with the app in front; a piece waits for it rather than going up
      // without its words.
      guard await Self.active() else { return true }
      piece.text = await Self.read(piece)
      if piece.text == nil {
        piece.readAttempts = (piece.readAttempts ?? 0) + 1
        if piece.readAttempts ?? 0 >= Self.readTries { piece.text = "" }
      }
      VoiceRecorder.save(piece)
      if piece.text == nil { return true }
    }
    guard let data = try? Data(contentsOf: VoiceRecorder.audioURL(piece.piece)) else {
      VoiceRecorder.remove(piece)
      return true
    }

    var fields: [String: String] = [
      "session": piece.session,
      "piece": piece.piece,
      "started_at": ISO8601DateFormatter().string(from: piece.startedAt),
      "duration": String(piece.duration),
      "style": piece.style,
    ]
    if let conversation = piece.conversationId { fields["conversation_id"] = conversation }
    if let text = piece.text, !text.isEmpty { fields["text"] = text }
    if piece.last == true { fields["last"] = "1" }
    if let side = piece.side { fields["side"] = side }

    do {
      _ = try await APIClient.shared.upload(
        "api/ios/voice_audio",
        fields: fields,
        file: (name: "file", filename: "\(piece.piece).m4a", mimeType: "audio/mp4", data: data),
        as: JSONValue.self,
      )
      VoiceRecorder.remove(piece)
      return true
    } catch let error as APIError where error.isRetryable {
      return false
    } catch let APIError.http(status, _) where status == 422 {
      // The server refused the piece itself, and would refuse it again: it goes, rather than being
      // tried on every run from now on.
      ActivityLog.add("Voice recording piece refused by the server, so dropped")
      VoiceRecorder.remove(piece)
      return true
    } catch {
      ActivityLog.add("Voice recording piece not saved: \(error.localizedDescription)")
      return true
    }
  }

  @MainActor private static func active() -> Bool {
    UIApplication.shared.applicationState == .active
  }

  /// What the phone's recognizer makes of a piece, on the phone. Nil when it couldn't run, and an
  /// empty string when it ran and heard nobody.
  ///
  /// A recognizer that never answers would hold up every piece behind this one, so past
  /// `readLimit` it counts as one that couldn't run.
  private static func read(_ piece: VoiceRecorder.Piece) async -> String? {
    guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return nil }
    let request = SFSpeechURLRecognitionRequest(url: VoiceRecorder.audioURL(piece.piece))
    request.shouldReportPartialResults = false
    request.addsPunctuation = true
    request.taskHint = .dictation
    if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

    return await withCheckedContinuation { continuation in
      let answer = Answer(continuation)
      let task = recognizer.recognitionTask(with: request) { result, error in
        if let result, result.isFinal {
          answer.give(result.bestTranscription.formattedString)
        } else if let error {
          // "No speech detected": it ran, and the piece is quiet.
          answer.give((error as NSError).code == 1110 ? "" : nil)
        }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + readLimit(piece)) {
        task.cancel()
        answer.give(nil)
      }
    }
  }

  /// Reading runs many times faster than the audio, so a few times the piece's length is a
  /// recognizer that's stuck rather than one that's slow.
  private static func readLimit(_ piece: VoiceRecorder.Piece) -> TimeInterval {
    max(30, piece.duration * 3)
  }

  /// Resumes the read once, whichever of the answer and the time limit comes first.
  private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
      self.continuation = continuation
    }

    func give(_ text: String?) {
      let waiting = lock.withLock { () -> CheckedContinuation<String?, Never>? in
        defer { continuation = nil }
        return continuation
      }
      waiting?.resume(returning: text)
    }
  }
}
