import SwiftUI
import WatchKit

/// A voice hot link's mic: listening the moment it opens, pulsing with the voice, the words so far
/// underneath. It listens until a tap anywhere on it says done, and what was said goes the way the
/// link sends it. The sheet's own close button throws it away.
struct VoiceCaptureView: View {
  @EnvironmentObject private var store: WatchStore
  @Environment(\.dismiss) private var dismiss
  @StateObject private var recorder = VoiceRecorder()
  var link: HotLink

  var body: some View {
    let color = Color(hex: link.color) ?? .accentColor
    VStack(spacing: 6) {
      Text(link.title)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer(minLength: 0)
      mic(color: color)
      Spacer(minLength: 0)
      words
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .top)
    }
    .padding(.horizontal, 4)
    .contentShape(Rectangle())
    .onTapGesture(perform: tapped)
    .task { await recorder.start() }
    .onDisappear { recorder.cancel() }
  }

  @ViewBuilder
  private func mic(color: Color) -> some View {
    Button(action: tapped) {
      ZStack {
        Circle()
          .fill(color.opacity(0.25))
          .scaleEffect(1 + 0.35 * recorder.level)
          .animation(.easeOut(duration: 0.1), value: recorder.level)
        Circle()
          .fill(color)
          .padding(8)
        switch recorder.state {
        case .starting, .finishing:
          ProgressView()
        case .listening:
          Image(systemName: "mic.fill")
            .font(.system(size: 30, weight: .semibold))
        case .failed:
          Image(systemName: recorder.isRetryable ? "arrow.clockwise" : "mic.fill")
            .font(.system(size: 28, weight: .semibold))
        }
      }
      .frame(width: 84, height: 84)
    }
    .buttonStyle(PressStyle())
    .disabled(recorder.state == .starting || recorder.state == .finishing)
    .accessibilityLabel(recorder.state == .listening ? "Done" : "Try again")
  }

  /// The latest words: the line they're on stays in view as more come, cut off at the front.
  @ViewBuilder
  private var words: some View {
    switch recorder.state {
    case .failed(let message):
      Text(message)
        .font(.footnote)
        .foregroundStyle(.orange)
        .multilineTextAlignment(.center)
    case .finishing:
      Text(recorder.heard.isEmpty ? "Sending…" : recorder.heard)
        .font(.footnote)
        .lineLimit(3)
        .truncationMode(.head)
        .multilineTextAlignment(.center)
    case .listening where recorder.micTaken:
      Text("Waiting for the mic…")
        .font(.footnote)
        .foregroundStyle(.secondary)
    default:
      Text(recorder.heard.isEmpty ? "Listening…" : recorder.heard)
        .font(.footnote)
        .foregroundStyle(recorder.heard.isEmpty ? .secondary : .primary)
        .lineLimit(3)
        .truncationMode(.head)
        .multilineTextAlignment(.center)
    }
  }

  private func tapped() {
    guard recorder.state != .starting, recorder.state != .finishing else { return }
    Task {
      if case .failed = recorder.state, !recorder.isRetryable {
        await recorder.restart()
        return
      }
      guard let said = await recorder.finish() else {
        WKInterfaceDevice.current().play(.failure)
        return
      }
      store.press(link, typed: said)
      dismiss()
    }
  }
}
