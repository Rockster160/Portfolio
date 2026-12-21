import SwiftUI
import WebKit

/// The whole app is the site: one web view, which is the login page until the phone is signed in.
struct RootView: View {
  @EnvironmentObject private var model: AppModel
  @Environment(\.colorScheme) private var scheme
  @Environment(\.openWindow) private var openWindow
  @ObservedObject private var pageTheme = PageTheme.shared

  /// The page's own colors, so what's around it (under the clock, under the home bar) matches it.
  private var palette: SitePalette { SitePalette.current(scheme, page: pageTheme.dark) }

  var body: some View {
    WebContainer(webView: model.shell.webView)
      .background(palette.page.ignoresSafeArea())
      .ignoresSafeArea(edges: .bottom)
      .preferredColorScheme(pageTheme.scheme)
      .overlay(alignment: .top) { LoadingBar(progress: model.progress, color: palette.button) }
      .overlay(alignment: .top) { BusyNote(responsiveness: model.responsiveness, palette: palette) }
      .overlay { SiteDialogLayer(dialog: .shared) }
      .onAppear {
        #if os(macOS)
        model.showWindow = { [openWindow] in openWindow(id: "main") }
        #endif
      }
  }
}

#if os(macOS)
private struct WebContainer: NSViewRepresentable {
  var webView: WKWebView

  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ webView: WKWebView, context: Context) {}
}
#else
private struct WebContainer: UIViewRepresentable {
  var webView: WKWebView

  func makeUIView(context: Context) -> WKWebView { webView }
  func updateUIView(_ webView: WKWebView, context: Context) {}
}
#endif

/// How far the page being opened has got, so a tap shows straight away that it took, even while
/// the page itself is still on its way.
@MainActor
final class PageProgress: ObservableObject {
  @Published private(set) var value: Double = 0
  @Published private(set) var loading = false
  private var observations: [NSKeyValueObservation] = []

  init(webView: WKWebView) {
    observations = [
      webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
        Task { @MainActor in self?.value = view.estimatedProgress }
      },
      webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
        Task { @MainActor in self?.loading = view.isLoading }
      },
    ]
  }
}

private struct LoadingBar: View {
  @ObservedObject var progress: PageProgress
  var color: Color

  var body: some View {
    GeometryReader { geometry in
      Rectangle()
        .fill(color)
        // Never shown empty: the first tenth appears the moment the page starts to open.
        .frame(width: geometry.size.width * max(progress.value, 0.1), height: 3)
        .opacity(progress.loading ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: progress.value)
        .animation(.easeOut(duration: 0.3), value: progress.loading)
    }
    .frame(height: 3)
    .allowsHitTesting(false)
  }
}
