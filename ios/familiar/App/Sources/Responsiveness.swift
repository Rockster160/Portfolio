import SwiftUI
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif
import WebKit

/// Whether taps are being answered. When one isn't, a small "Catching up…" shows over the page,
/// so a tap that seems to do nothing reads as waiting rather than broken. A long wait goes in the
/// activity log, saying whether it was the app or the page that was busy.
///
/// Checked as each tap comes down rather than on a timer: a tap is the moment it matters.
@MainActor
final class Responsiveness: ObservableObject {
  @Published private(set) var busy = false

  /// A wait shorter than this isn't noticed, so nothing shows.
  private static let noticed: TimeInterval = 0.4
  /// A wait longer than this goes in the activity log.
  private static let logged: TimeInterval = 1
  /// How long the note stays once the app has caught up on taps it was too busy to take.
  private static let caughtUp: TimeInterval = 1.5

  private weak var webView: WKWebView?
  private var pageWaiting = false
  private var hiding: Task<Void, Never>?
  #if os(macOS)
  private var clicks: Any?
  #endif

  init(webView: WKWebView) {
    self.webView = webView
    #if os(macOS)
    // Each click as the app takes it from the queue, whichever view it lands in: one on the page is
    // the only kind that counts. An event's timestamp is when it happened, on the system's uptime.
    clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      if let self, let webView = self.webView, event.window === webView.window,
         webView.bounds.contains(webView.convert(event.locationInWindow, from: nil)) {
        self.tapped(late: ProcessInfo.processInfo.systemUptime - event.timestamp)
      }
      return event
    }
    #else
    webView.addGestureRecognizer(TapWatch { [weak self] late in self?.tapped(late: late) })
    #endif
  }

  /// `late` is how long the tap waited before the app could take it at all: the app was busy.
  private func tapped(late: TimeInterval) {
    if late > Self.noticed {
      if late > Self.logged { ActivityLog.add("A tap waited \(Self.seconds(late)) for the app") }
      show()
      hide(after: Self.caughtUp)
    }
    askPage()
  }

  /// The page runs a script only once it's free, so how long one takes to answer is how busy the
  /// page is. One question at a time: taps while it's waiting are waiting with it.
  private func askPage() {
    guard !pageWaiting, let webView else { return }
    pageWaiting = true
    let started = Date()
    let noticing = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.noticed))
      guard !Task.isCancelled else { return }
      self?.show()
    }
    webView.evaluateJavaScript("0") { [weak self] _, _ in
      noticing.cancel()
      guard let self else { return }
      self.pageWaiting = false
      let waited = Date().timeIntervalSince(started)
      if waited > Self.logged { ActivityLog.add("A tap waited \(Self.seconds(waited)) for the page") }
      if self.busy { self.hide(after: 0.3) }
    }
  }

  private func show() {
    hiding?.cancel()
    busy = true
  }

  private func hide(after delay: TimeInterval) {
    hiding?.cancel()
    hiding = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self, !self.pageWaiting else { return }
      self.busy = false
    }
  }

  private static func seconds(_ interval: TimeInterval) -> String {
    String(format: "%.1fs", interval)
  }
}

#if os(iOS)
/// Sees each touch come down on the page and steps straight aside, so the page gets every touch
/// exactly as before.
private final class TapWatch: UIGestureRecognizer {
  private let began: (TimeInterval) -> Void

  init(began: @escaping (TimeInterval) -> Void) {
    self.began = began
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    // A touch's timestamp is when the screen felt it, on the same clock as the system's uptime.
    if let touch = touches.first { began(ProcessInfo.processInfo.systemUptime - touch.timestamp) }
    state = .failed
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif

/// The note itself: small, at the top, in the site's colours.
struct BusyNote: View {
  @ObservedObject var responsiveness: Responsiveness
  var palette: SitePalette

  var body: some View {
    Group {
      if responsiveness.busy {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small).tint(palette.label)
          Text("Catching up…")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.label)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(palette.card))
        .shadow(color: palette.cardShadow.opacity(0.4), radius: 4, y: 2)
        .padding(.top, 8)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: responsiveness.busy)
    .allowsHitTesting(false)
  }
}
