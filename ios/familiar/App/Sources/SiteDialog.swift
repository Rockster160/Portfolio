import SwiftUI

/// A page's own confirm(), drawn as the site's modal (`.modal-content.app-card-container`) over
/// the page, since a script waiting on confirm() can't draw anything itself. The root view shows
/// it whenever one is waiting (`SiteDialogLayer`).
@MainActor
final class SiteDialog: ObservableObject {
  static let shared = SiteDialog()

  @Published private(set) var message: String?
  private var waiting: CheckedContinuation<Bool, Never>?

  static func confirm(_ message: String) async -> Bool {
    await shared.ask(message)
  }

  /// One at a time: a second question while the first is up answers the first no.
  private func ask(_ message: String) async -> Bool {
    answer(false)
    self.message = message
    return await withCheckedContinuation { waiting = $0 }
  }

  func answer(_ yes: Bool) {
    message = nil
    waiting?.resume(returning: yes)
    waiting = nil
  }
}

/// The question over the whole window, when there is one.
struct SiteDialogLayer: View {
  @ObservedObject var dialog: SiteDialog

  var body: some View {
    Group {
      if let message = dialog.message {
        ConfirmCard(message: message) { dialog.answer($0) }
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: dialog.message)
  }
}

private struct ConfirmCard: View {
  var message: String
  var answer: (Bool) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let palette = SitePalette.current(scheme)
    ZStack {
      Color.black.opacity(0.4).ignoresSafeArea().onTapGesture { answer(false) }
      VStack(alignment: .leading, spacing: 0) {
        Text("Are you sure?")
          .font(SiteFont.arial(32))
          .foregroundStyle(.white)
          .padding(20)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.cardTitle)
        VStack(spacing: 15) {
          Text(message)
            .font(SiteFont.arial(16))
            .foregroundStyle(palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 8) {
            button("Cancel", palette) { answer(false) }
            button("OK", palette) { answer(true) }
          }
        }
        .padding(15)
      }
      .background(palette.card)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .shadow(color: palette.cardShadow, radius: 5, x: 3, y: 3)
      .frame(maxWidth: 500)
      .padding(10)
    }
  }

  private func button(_ title: String, _ palette: SitePalette, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(SiteFont.arial(15, bold: true))
        .foregroundStyle(palette.buttonText)
        .padding(.vertical, 6)
        .padding(.horizontal, 24)
        .background(palette.button, in: RoundedRectangle(cornerRadius: 6))
        .shadow(color: palette.buttonEdge, radius: 0, x: 0, y: 1)
    }
    .buttonStyle(.plain)
  }
}
