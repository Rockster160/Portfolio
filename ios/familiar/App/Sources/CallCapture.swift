import AVFoundation
#if targetEnvironment(macCatalyst)
import ScreenCaptureKit
#endif

/// What a call on the Mac plays, the other side of it, heard straight from the app the call is in
/// (CallWatcher). It goes two ways: recorded as the `them` side (`VoiceRecorder.theirs`), and mixed
/// into what the live recognizer hears (`mix`), so the words on the page are both sides' while a
/// meeting or interview is going.
///
/// Only that app is heard where it can be found, so a notification sound or music elsewhere stays
/// out of it; failing that, everything the Mac plays but Familiar's own sounds.
final class CallCapture: NSObject, @unchecked Sendable {
  static let shared = CallCapture()

  enum CaptureError: LocalizedError {
    case noDisplay
    case unavailable

    var errorDescription: String? {
      switch self {
      case .noDisplay: return "There's no display to hear the call through."
      case .unavailable: return "Hearing a call needs macOS 15.2 or later."
      }
    }
  }

  /// The call's sound, waiting to be mixed into the mic's.
  let mix = CallMix()

  /// Speech needs no more than this, and the mic is usually at it already, which saves the mix a
  /// conversion.
  private static let sampleRate = 48_000

  private let queue = DispatchQueue(label: "com.ardesian.arcana-familiar.call-audio")
  private let lock = NSLock()
  private var current: AnyObject?

  var capturing: Bool { lock.withLock { current != nil } }

  /// Starts hearing the app with this bundle id, and its helpers (a browser plays a call from a
  /// helper process with the browser's id at the front of its own). With none, everything the Mac
  /// plays but Familiar: a call listened to by hand that no app was noticed for.
  func start(bundle: String?) async throws {
    #if targetEnvironment(macCatalyst)
    guard #available(macCatalyst 18.2, *) else { throw CaptureError.unavailable }
    if capturing { return }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first else { throw CaptureError.noDisplay }
    let family = bundle.map(CallWatcher.family(of:))
    let apps = family.map { family in content.applications.filter { $0.bundleIdentifier.hasPrefix(family) } } ?? []
    let filter = apps.isEmpty
      ? SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
      : SCContentFilter(display: display, including: apps, exceptingWindows: [])

    let configuration = SCStreamConfiguration()
    configuration.capturesAudio = true
    configuration.excludesCurrentProcessAudio = true
    configuration.sampleRate = Self.sampleRate
    configuration.channelCount = 1
    // A stream always carries the screen too. The smallest picture, as seldom as it allows, since
    // only the sound is wanted.
    configuration.width = 2
    configuration.height = 2
    configuration.minimumFrameInterval = CMTime(value: 10, timescale: 1)

    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    lock.withLock { current = stream }
    #else
    throw CaptureError.unavailable
    #endif
  }

  func stop() {
    let stream = lock.withLock { () -> AnyObject? in
      defer { current = nil }
      return current
    }
    mix.clear()
    #if targetEnvironment(macCatalyst)
    if #available(macCatalyst 18.2, *), let stream = stream as? SCStream {
      Task { try? await stream.stopCapture() }
    }
    #endif
  }

  /// From the stream's queue: the call's sound, as it plays.
  fileprivate func heard(_ buffer: AVAudioPCMBuffer) {
    mix.push(buffer)
    VoiceRecorder.theirs.append(buffer)
  }
}

#if targetEnvironment(macCatalyst)
@available(macCatalyst 18.2, *)
extension CallCapture: SCStreamOutput, SCStreamDelegate {
  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio, sampleBuffer.isValid,
          var description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
          let format = AVAudioFormat(streamDescription: &description) else { return }
    try? sampleBuffer.withAudioBufferList { list, _ in
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
      heard(buffer)
    }
  }

  /// Stopped from outside (the permission taken away, the display gone): the call's side ends
  /// here, and the mic's carries on.
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    lock.withLock { if current === stream { current = nil } }
    mix.clear()
    ActivityLog.add("Stopped hearing the call: \(error.localizedDescription)")
  }
}
#endif

/// The call's sound, held a moment so it can be added into the mic's as each of the mic's buffers
/// arrives. Both run on their own threads at their own pace, so this keeps only the latest half
/// second: more than that is the two drifting apart, and the oldest goes.
final class CallMix: @unchecked Sendable {
  private static let kept = 0.5

  private let lock = NSLock()
  private var samples: [Float] = []
  private var rate = 0.0

  /// From the call's thread.
  func push(_ buffer: AVAudioPCMBuffer) {
    guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
    let count = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    var mono = [Float](repeating: 0, count: count)
    for channel in 0..<channelCount {
      for index in 0..<count { mono[index] += channels[channel][index] / Float(channelCount) }
    }
    lock.withLock {
      if rate != buffer.format.sampleRate {
        rate = buffer.format.sampleRate
        samples = []
      }
      samples += mono
      let most = Int(Self.kept * rate)
      if samples.count > most { samples.removeFirst(samples.count - most) }
    }
  }

  func clear() {
    lock.withLock { samples = [] }
  }

  /// From the mic's thread: its buffer with the call's sound added in, or the buffer as it was when
  /// there's none or the two can't be added (a different rate, a format that isn't floats).
  func mixed(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
    let count = Int(buffer.frameLength)
    let taken = lock.withLock { () -> [Float] in
      guard rate == buffer.format.sampleRate, !samples.isEmpty else { return [] }
      let take = min(count, samples.count)
      defer { samples.removeFirst(take) }
      return Array(samples.prefix(take))
    }
    guard !taken.isEmpty, let copy = VoiceRecorder.copy(buffer), let channels = copy.floatChannelData else {
      return buffer
    }
    for channel in 0..<Int(copy.format.channelCount) {
      for index in taken.indices {
        channels[channel][index] = max(-1, min(1, channels[channel][index] + taken[index]))
      }
    }
    return copy
  }
}
