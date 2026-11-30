import SwiftUI

/// The watch's hot links, two across and two down per screen, scrolling for the rest.
struct WatchLinksView: View {
  @EnvironmentObject private var store: WatchStore

  private let spacing: CGFloat = 6

  var body: some View {
    NavigationStack {
      content
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            QueueBadge(count: store.queued, sending: store.flushing)
          }
        }
    }
    .alert(
      store.failure?.title ?? "",
      isPresented: Binding(get: { store.failure != nil }, set: { if !$0 { store.failure = nil } }),
      presenting: store.failure,
    ) { failure in
      Button("OK", role: .cancel) {}
      if failure.item != nil {
        Button("Send later") { store.sendLater(failure) }
      }
    } message: { failure in
      Text(failure.message)
    }
  }

  @ViewBuilder
  private var content: some View {
    if !store.signedIn {
      Text("Sign in to Buddy on your iPhone")
        .multilineTextAlignment(.center)
    } else if store.links.isEmpty {
      Text("Pick hot links for the watch on the Hot links page")
        .multilineTextAlignment(.center)
    } else {
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: 2), spacing: spacing) {
          ForEach(store.links) { link in
            HotLinkButton(link: link, press: store.presses[link.id], flushing: store.flushing)
              .containerRelativeFrame(.vertical, count: 2, spacing: spacing)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.viewAligned)
    }
  }
}

/// The count of quick logs waiting for signal, hidden when there are none.
struct QueueBadge: View {
  var count: Int
  var sending: Bool

  var body: some View {
    if count > 0 {
      HStack(spacing: 2) {
        Image(systemName: "clock")
          .symbolEffect(.rotate, isActive: sending)
        Text("\(count)")
      }
      .font(.footnote)
    }
  }
}

struct HotLinkButton: View {
  @EnvironmentObject private var store: WatchStore
  var link: HotLink
  var press: WatchStore.Press?
  var flushing: Bool

  var body: some View {
    if link.action.kind == .prompt {
      TextFieldLink(prompt: Text(link.pressed.placeholder ?? link.title)) {
        face
      } onSubmit: { typed in
        store.press(link, typed: typed)
      }
      .buttonStyle(.plain)
    } else {
      Button { store.press(link) } label: { face }
        .buttonStyle(.plain)
    }
  }

  private var face: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let recent = press.flatMap { press in
        press.status == .queued || context.date.timeIntervalSince(press.at) < WatchStore.markLifetime ? press : nil
      }
      let color = Color(hex: link.color) ?? .accentColor
      ZStack {
        RoundedRectangle(cornerRadius: 14).fill(color.opacity(0.22))
        RoundedRectangle(cornerRadius: 14).strokeBorder(color, lineWidth: 2)
        VStack(spacing: 2) {
          Image(systemName: link.icon)
            .font(.title3)
          Text(link.title)
            .font(.caption2)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
      }
      .overlay(alignment: .topLeading) {
        if recent?.status == .sending || (flushing && recent?.status == .queued) {
          ProgressView()
            .controlSize(.mini)
            .frame(width: 12, height: 12)
            .padding(5)
        }
      }
      .overlay(alignment: .bottomLeading) {
        if let recent { StatusMark(status: recent.status).padding(5) }
      }
      .overlay(alignment: .bottomTrailing) {
        if let recent {
          Text(Self.age(of: recent.at, now: context.date))
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(5)
        }
      }
    }
  }

  static func age(of date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    return minutes < 1 ? "now" : "\(minutes)m"
  }
}

/// The last press's result, as a glyph small enough for a corner.
struct StatusMark: View {
  var status: WatchStore.Press.Status

  var body: some View {
    switch status {
    case .queued: glyph("circle", .secondary)
    case .sending: EmptyView()
    case .done: glyph("checkmark", .green)
    case .failed: glyph("xmark", .red)
    case .noAnswer: glyph("questionmark", .orange)
    }
  }

  private func glyph(_ name: String, _ color: Color) -> some View {
    Image(systemName: name)
      .font(.system(size: 9, weight: .bold))
      .foregroundStyle(color)
  }
}

extension Color {
  /// A link's color as the site saves it, `#RRGGBB`.
  init?(hex: String?) {
    guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
    self.init(
      red: Double((value >> 16) & 0xFF) / 255,
      green: Double((value >> 8) & 0xFF) / 255,
      blue: Double(value & 0xFF) / 255,
    )
  }
}
