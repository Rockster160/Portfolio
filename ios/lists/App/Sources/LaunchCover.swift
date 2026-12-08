import UIKit
import WebKit

/// A picture of a lists page as it last stood, shown over the web view from the app's first frame
/// so the list is on screen before WebKit has started and drawn it. It's taken each time the app
/// leaves the screen, one per page, and only while the page is scrolled to its top, which is how
/// the page opens.
@MainActor
enum LaunchCover {
  /// The longest a cover stays up when the page never says it's showing, so it can't hide a page
  /// that's there.
  static let limit: Duration = .seconds(3)

  private static var directory: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("launch-covers", isDirectory: true)
  }

  private static func file(_ path: String) -> URL {
    let name = path.split(separator: "/").joined(separator: "-")
    return directory.appendingPathComponent("\(name.isEmpty ? "root" : name).png")
  }

  static func image(for path: String) -> UIImage? {
    UIImage(contentsOfFile: file(path).path)
  }

  /// Keeps the page showing now as the cover for its path. A page scrolled down is left with the
  /// cover it had, since it opens at the top.
  static func keep(_ webView: WKWebView) async {
    guard let url = webView.url, WebShell.isSite(url), ListsPaths.isShell(url.path) else { return }
    let scroll = webView.scrollView
    guard scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1 else { return }
    guard let image = try? await webView.takeSnapshot(configuration: nil) else { return }
    let target = file(url.path)
    let folder = directory
    await Task.detached(priority: .utility) {
      guard let data = image.pngData() else { return }
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try? data.write(to: target, options: .atomic)
    }.value
  }

  static func forget() {
    try? FileManager.default.removeItem(at: directory)
  }
}

/// The lists pages the app draws in place: the index and one list.
enum ListsPaths {
  static func isShell(_ path: String) -> Bool {
    path == AppModel.indexPath || path.range(of: #"^/lists/\d+$"#, options: .regularExpression) != nil
  }
}
