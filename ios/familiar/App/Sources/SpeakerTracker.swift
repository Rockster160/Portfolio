import AVFoundation
import FluidAudio

/// Who's speaking, told apart by voice, for a meeting or interview taken out loud (`VoiceListener`).
/// It knows nobody's name: the first voice it hears is Speaker 1, the next Speaker 2, up to four.
///
/// FluidAudio's streaming Sortformer runs on the phone's Neural Engine, so nothing said leaves the
/// phone for this either. It hears the same audio the recognizer does and reports stretches of time
/// with who was talking in each, on the listener's clock (seconds of audio since listening started),
/// which is what the recognizer's words are timed against.
final class SpeakerTracker: @unchecked Sendable {
  struct Span: Sendable {
    let speaker: Int
    let start: Double
    let end: Double
  }

  /// The balanced model: about a second behind the audio, and the best of them on a room recorded
  /// from a single mic, which is what a phone on a table is.
  private static let config = SortformerConfig.balancedV2_1

  /// How far back the stretches it reports go. A pause is never this long, and an utterance is
  /// relabeled only while it's still being said.
  private static let kept = 600.0

  private let queue = DispatchQueue(label: "com.ardesian.arcana-familiar.speakers")
  private let lock = NSLock()
  private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
  private let onSpans: @Sendable ([Span]) -> Void
  private var diarizer: SortformerDiarizer?
  /// The listener's clock when the first audio reached the model. Its own times start from there.
  private var origin: Double?
  private var latest: Double = 0
  // Only touched from the tap's thread.
  private var converter: AVAudioConverter?
  private var converterFormat: AVAudioFormat?

  init(onSpans: @escaping @Sendable ([Span]) -> Void) {
    self.onSpans = onSpans
  }

  /// Loads the model, fetching it from Hugging Face the first time.
  func prepare() async throws {
    let models = try await SortformerModels.loadFromHuggingFace(config: Self.config)
    let diarizer = SortformerDiarizer(config: Self.config)
    diarizer.initialize(models: models)
    lock.withLock { self.diarizer = diarizer }
  }

  /// From the tap's thread: one buffer, heard at `at` on the listener's clock.
  func append(_ buffer: AVAudioPCMBuffer, at: Double) {
    let ready = lock.withLock { () -> Bool in
      guard diarizer != nil else { return false }
      if origin == nil { origin = at }
      latest = at + Double(buffer.frameLength) / buffer.format.sampleRate
      return true
    }
    guard ready, let samples = convert(buffer) else { return }
    queue.async { [weak self] in self?.process(samples) }
  }

  func close() {
    let diarizer = lock.withLock { () -> SortformerDiarizer? in
      defer { self.diarizer = nil }
      return self.diarizer
    }
    queue.async { diarizer?.cleanup() }
  }

  // MARK: Off the tap's thread

  private func process(_ samples: [Float]) {
    guard let (diarizer, origin, latest) = lock.withLock({ () -> (SortformerDiarizer, Double, Double)? in
      guard let diarizer, let origin else { return nil }
      return (diarizer, origin, latest)
    }) else { return }

    do {
      diarizer.addAudio(samples)
      guard try diarizer.process() != nil else { return }
    } catch {
      return
    }

    let horizon = Float(latest - origin - Self.kept)
    var spans: [Span] = []
    for speaker in diarizer.timeline.speakers.values {
      for segment in speaker.finalizedSegments + speaker.tentativeSegments where segment.endTime >= horizon {
        spans.append(Span(
          speaker: segment.speakerIndex + 1,
          start: origin + Double(segment.startTime),
          end: origin + Double(segment.endTime),
        ))
      }
    }
    onSpans(spans.sorted { $0.start < $1.start })
  }

  /// To 16 kHz mono, which is what the model takes. One converter for the stream, so resampling
  /// carries across buffers instead of clicking at each edge; a new input (AirPods) gets a new one.
  private func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
    if converter == nil || converterFormat != buffer.format {
      converter = AVAudioConverter(from: buffer.format, to: target)
      converterFormat = buffer.format
    }
    guard let converter else { return nil }

    let ratio = target.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
    guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }

    var given = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
      if given {
        status.pointee = .noDataNow
        return nil
      }
      given = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, let channel = output.floatChannelData, output.frameLength > 0 else { return nil }
    return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
  }
}
