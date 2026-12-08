import SwiftUI
import WebKit

/// The whole app is the site: one web view, which is the login page until the phone is signed in.
struct RootView: View {
  @EnvironmentObject private var model: AppModel
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      WebContainer(webView: model.shell.webView)
      if let cover = model.cover { LaunchCoverView(image: cover) }
    }
    .background(SitePalette.current(scheme).page.ignoresSafeArea())
    .ignoresSafeArea(edges: .bottom)
    .overlay(alignment: .top) {
      if model.cover == nil {
        LoadingBar(progress: model.progress, color: SitePalette.current(scheme).button)
      }
    }
  }
}

/// The picture of the page, laid exactly over the web view. One taken in the other orientation
/// would stretch, so it's left off.
private struct LaunchCoverView: View {
  var image: UIImage

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let fits = size.height > 0 && image.size.height > 0
        && abs(size.width / size.height - image.size.width / image.size.height) < 0.01
      if fits {
        Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
      }
    }
    .allowsHitTesting(false)
  }
}

private struct WebContainer: UIViewRepresentable {
  var webView: WKWebView

  func makeUIView(context: Context) -> WKWebView { webView }
  func updateUIView(_ webView: WKWebView, context: Context) {}
}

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
