import SwiftUI
import WebKit

/// The whole app is the site: one web view, which is the login page until the device is signed in.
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
      .overlay(alignment: .top) {
        LoadingBar(progress: model.progress, color: palette.button)
      }
      .overlay {
        if model.unreachable {
          Unreachable(palette: palette) { model.retry() }
        }
      }
      .onAppear {
        #if os(macOS)
        model.showWindow = { [openWindow] in openWindow(id: "main") }
        #endif
      }
  }
}

/// In place of the empty page a web view leaves when there's no connection.
private struct Unreachable: View {
  var palette: SitePalette
  var retry: () -> Void

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "wifi.slash")
        .font(.system(size: 44))
        .foregroundStyle(palette.label)
      Text("Can't connect")
        .font(.title3.weight(.semibold))
        .foregroundStyle(palette.text)
      Button("Try again", action: retry)
        .buttonStyle(.borderedProminent)
        .tint(palette.button)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(palette.page.ignoresSafeArea())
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

/// How far the page being opened has got, so a tap shows straight away that it took.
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
