import SwiftUI

/// The watch's hot links, two across and two down per screen, scrolling for the rest. A folder
/// opens its own the same way, with the back button to go up a level.
///
/// The queue's count sits in the clock's bar, drawn over the screen rather than as a toolbar item:
/// a toolbar item comes and goes with the count and moves everything under it when it does.
struct WatchLinksView: View {
  @EnvironmentObject private var store: WatchStore
  /// The folders opened, outermost first.
  @State private var path: [String] = []

  var body: some View {
    GeometryReader { screen in
      // Every button is half the screen below the clock, here and in every folder, whatever the
      // bars above it are showing.
      let buttonHeight = (screen.size.height - LinkGrid.spacing) / 2
      ZStack(alignment: .topLeading) {
        NavigationStack(path: $path) {
          content(buttonHeight: buttonHeight)
            .navigationDestination(for: String.self) { id in
              FolderView(id: id, buttonHeight: buttonHeight)
            }
        }
        QueueBadge(count: store.queued, sending: store.flushing)
          .frame(height: screen.safeAreaInsets.top)
          // In a folder it starts past the back button.
          .padding(.leading, path.isEmpty ? 14 : 54)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .ignoresSafeArea()
          .allowsHitTesting(false)
      }
    }
    .onOpenURL { url in
      if let opened = WatchFolder.path(url) { path = opened }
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
  private func content(buttonHeight: CGFloat) -> some View {
    if !store.signedIn {
      Text("Sign in to Buddy on your iPhone")
        .multilineTextAlignment(.center)
    } else if store.links.isEmpty {
      VStack(spacing: 12) {
        Text("Pick hot links for the watch on the Hot links page")
          .multilineTextAlignment(.center)
        RefreshButton()
      }
    } else {
      LinkGrid(links: store.links, buttonHeight: buttonHeight, refreshes: true)
    }
  }
}

/// One folder's links. One removed since it was opened says so instead. It has no title: the bar
/// holds the back button and the queue's count.
struct FolderView: View {
  @EnvironmentObject private var store: WatchStore
  var id: String
  var buttonHeight: CGFloat

  var body: some View {
    if let folder = store.folder(id) {
      let links = store.contents(of: folder)
      if links.isEmpty {
        Text("Add links to \(folder.title) on the Hot links page")
          .multilineTextAlignment(.center)
      } else {
        LinkGrid(links: links, buttonHeight: buttonHeight)
      }
    } else {
      Text("That folder was removed")
        .multilineTextAlignment(.center)
    }
  }
}

struct LinkGrid: View {
  @EnvironmentObject private var store: WatchStore
  var links: [HotLink]
  var buttonHeight: CGFloat
  /// Ends with the refresh button, on the top level only.
  var refreshes = false

  static let spacing: CGFloat = 6

  var body: some View {
    ScrollView {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: 2), spacing: Self.spacing) {
        ForEach(links) { link in
          HotLinkButton(link: link, press: store.presses[link.id], flushing: store.sending)
            .frame(height: buttonHeight)
        }
      }
      .scrollTargetLayout()
      if refreshes {
        RefreshButton()
          .padding(.vertical, Self.spacing * 2)
      }
    }
    .scrollTargetBehavior(.viewAligned)
  }
}

/// Last in the list, on a row of its own and round so it doesn't read as a hot link: fetches the
/// links again and sends whatever's queued. It spins until the links are back.
struct RefreshButton: View {
  @EnvironmentObject private var store: WatchStore

  var body: some View {
    Button { store.refresh() } label: {
      Image(systemName: "arrow.clockwise")
        .font(.title3.weight(.semibold))
        .symbolEffect(.rotate, options: .repeating, isActive: store.refreshing)
        .frame(width: 52, height: 52)
        .background(Circle().fill(.white.opacity(0.12)))
        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1.5))
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel("Refresh")
    .frame(maxWidth: .infinity)
  }
}

/// The count of quick logs waiting for signal, hidden when there are none: the clock, the count,
/// then a spinner while they're sending.
struct QueueBadge: View {
  var count: Int
  var sending: Bool

  var body: some View {
    if count > 0 {
      HStack(spacing: 3) {
        Image(systemName: "clock")
        Text("\(count)")
          .monospacedDigit()
        if sending {
          ProgressView()
            .controlSize(.mini)
            .frame(width: 12, height: 12)
        }
      }
      .font(.footnote.weight(.semibold))
    }
  }
}

struct HotLinkButton: View {
  @EnvironmentObject private var store: WatchStore
  var link: HotLink
  var press: WatchStore.Press?
  var flushing: Bool
  /// Counts taps, so each one flashes the button whether or not the press look had time to show.
  @State private var taps = 0

  var body: some View {
    if link.action.kind == .folder {
      NavigationLink(value: link.id) { face }
        .buttonStyle(PressStyle())
    } else if link.action.kind == .prompt {
      TextFieldLink(prompt: Text(link.pressed.placeholder ?? link.title)) {
        face
      } onSubmit: { typed in
        taps += 1
        store.press(link, typed: typed)
      }
      .buttonStyle(PressStyle())
    } else {
      Button {
        taps += 1
        store.press(link)
      } label: { face }
        .buttonStyle(PressStyle())
    }
  }

  private var face: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let recent = press.flatMap { press in
        press.status == .queued || context.date.timeIntervalSince(press.at) < WatchStore.markLifetime ? press : nil
      }
      let color = Color(hex: link.color) ?? .accentColor
      let folder = link.action.kind == .folder
      let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
      let busy = recent?.status == .sending || (flushing && recent?.status == .queued)
      ZStack(alignment: .top) {
        // A folder is a stack: another button's edge shows above it. The layer comes out of the
        // button's own height, so a folder is the same size as every other button.
        if folder {
          ZStack {
            shape.fill(color.opacity(0.12))
            shape.strokeBorder(color.opacity(0.55), lineWidth: 1.5)
          }
          .padding(.horizontal, 9)
          .padding(.bottom, Self.layer)
        }
        ZStack {
          // Opaque underneath, so the layer behind doesn't show through the tint.
          shape.fill(.black)
          shape.fill(color.opacity(0.22))
          shape.strokeBorder(color, lineWidth: 2)
          VStack(spacing: 2) {
            Image(systemName: link.icon)
              .font(.title3)
            Text(link.title)
              .font(.caption2)
              .lineLimit(2)
              .multilineTextAlignment(.center)
              .minimumScaleFactor(0.7)
          }
          .padding(.horizontal, folder ? 14 : 6)
        }
        .overlay(alignment: .trailing) {
          if folder {
            Image(systemName: "chevron.right")
              .font(.system(size: 11, weight: .bold))
              .foregroundStyle(color)
              .padding(.trailing, 6)
          }
        }
        .overlay {
          if busy { SendingRing(color: color) }
        }
        // A scroll view holds back the press look until it knows the touch isn't a scroll, so a
        // quick tap can finish before it shows. The flash answers the tap itself.
        .keyframeAnimator(initialValue: 0.0, trigger: taps) { content, flash in
          content
            .overlay { shape.fill(.white.opacity(0.35 * flash)) }
            .scaleEffect(1 - 0.06 * flash)
        } keyframes: { _ in
          KeyframeTrack {
            LinearKeyframe(1, duration: 0.05)
            CubicKeyframe(0, duration: 0.3)
          }
        }
        .padding(.top, folder ? Self.layer : 0)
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

  /// How much of the button behind a folder shows above it.
  private static let layer: CGFloat = 5
  static let cornerRadius: CGFloat = 14

  static func age(of date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    return minutes < 1 ? "now" : "\(minutes)m"
  }
}

/// A button gives under the finger the moment it's touched, before anything else answers.
struct PressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.94 : 1)
      .opacity(configuration.isPressed ? 0.75 : 1)
      .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
  }
}

/// A light running round the button's edge while its press is on its way, big enough to see at a
/// glance where a corner spinner wasn't.
struct SendingRing: View {
  var color: Color

  var body: some View {
    TimelineView(.animation) { context in
      let lap = 1.2
      let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: lap) / lap
      RoundedRectangle(cornerRadius: HotLinkButton.cornerRadius)
        .strokeBorder(
          AngularGradient(colors: [color.opacity(0), color.opacity(0), .white], center: .center, angle: .degrees(turn * 360)),
          lineWidth: 3,
        )
    }
    .allowsHitTesting(false)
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
