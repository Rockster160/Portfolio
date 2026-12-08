import SwiftUI
import UserNotifications
import WidgetKit

@main
struct ListsApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var model = AppModel.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      RootView()
        .environmentObject(model)
        .onOpenURL { model.handle(url: $0) }
    }
    .onChange(of: scenePhase) { old, phase in
      switch phase {
      case .active: model.didBecomeActive()
      case .inactive where old == .active: model.willLeave()
      case .background: model.didEnterBackground()
      default: break
      }
    }
  }
}

/// What the app opens to on a cold launch: the list a quick action or a link named, handed over
/// by the scene's connection options before the first page loads.
@MainActor
enum LaunchTarget {
  static var url: URL?
}

/// App-wide state: who's signed in, and the one web view every screen is shown in.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()
  nonisolated static let indexPath = "/lists"

  let shell: WebShell
  let progress: PageProgress
  @Published private(set) var signedIn = Session.isSignedIn
  /// The page as it last stood, over the web view until the page says it's showing.
  @Published private(set) var cover: UIImage?
  /// The link the app was launched with, which SwiftUI hands to `onOpenURL` again once the
  /// window is up; it's already loading by then.
  private var launchedWith: URL?
  /// When the app last went to the background, to tell a return to it from opening it again.
  private var backgroundedAt: Date?
  /// The trip to the page the app opens to, held back a moment on a return so a widget or
  /// long-press link arriving just after can take its place.
  private var openingTask: Task<Void, Never>?

  init() {
    shell = WebShell { name, args in try await AppBridge.handle(name, args) }
    progress = PageProgress(webView: shell.webView)
    shell.handleAppURL = { AppModel.shared.handle(url: $0) }
    shell.openExternally = { UIApplication.shared.open($0) }
    shell.sessionExpired = { AppModel.shared.reloadPage() }
    shell.loadFailed = { AppModel.shared.pageFailed($0) }
    NotificationCenter.default.addObserver(forName: .appUnauthorized, object: nil, queue: .main) { _ in
      Task { @MainActor in AppModel.shared.handleUnauthorized() }
    }
    launchedWith = LaunchTarget.url
    LaunchTarget.url = nil
    if signedIn {
      let path = launchedWith.flatMap(Self.path(for:)) ?? OpensTo.startPath
      cover = LaunchCover.image(for: path)
      shell.load(path)
      if cover != nil {
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: LaunchCover.limit)
          self?.uncover()
        }
      }
    } else {
      showLogin()
    }
  }

  func didBecomeActive() {
    // Before the launch target, which cancels it: a link outranks the page the app opens to.
    if signedIn { openAfterAway() }
    // A launch target handed over after the first page started loading still gets opened.
    if let url = LaunchTarget.url {
      LaunchTarget.url = nil
      handle(url: url)
    }
    guard signedIn else { return }
    // The page sends its own queue while it's open; the copies released when the app went to the
    // background are held again.
    Outbox.holdPageCopies()
    shell.webView.evaluateJavaScript("window.ListsShell && window.ListsShell.resume && window.ListsShell.resume()")
    Task {
      await DeviceSync.push()
      await QuickActions.refresh()
      WidgetCenter.shared.reloadAllTimelines()
      await Outbox.flush()
    }
  }

  /// The page is about to leave the screen: kept as the cover the next launch opens on.
  func willLeave() {
    guard signedIn, cover == nil else { return }
    let task = UIApplication.shared.beginBackgroundTask(withName: "launch-cover")
    Task { @MainActor in
      await LaunchCover.keep(shell.webView)
      UIApplication.shared.endBackgroundTask(task)
    }
  }

  /// The page is drawn, so the picture of it goes.
  func uncover() {
    cover = nil
  }

  /// The page can't send once the app is in the background, so whatever it still holds goes out
  /// through the system's background session, which keeps trying after the app is suspended.
  func didEnterBackground() {
    guard signedIn else { return }
    backgroundedAt = Date()
    Outbox.releaseHeld()
    BackgroundWork.schedule()
  }

  /// Back after long enough away, the app goes to the page it opens to, unless that's wherever
  /// it was left. Back after a shorter while, it stays on the list with the cursor in its field.
  private func openAfterAway() {
    defer { backgroundedAt = nil }
    guard let left = backgroundedAt else { return }
    let away = Date().timeIntervalSince(left)
    guard away >= OpensTo.focusLimit else { return }
    let path = away >= OpensTo.awayLimit ? OpensTo.fixedPath : nil
    openingTask?.cancel()
    openingTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled, let self else { return }
      if let path {
        self.visit(path, focus: true)
      } else {
        let script = "window.ListsShell && window.ListsShell.focus && window.ListsShell.focus()"
        _ = try? await self.shell.webView.evaluateJavaScript(script)
      }
    }
  }

  /// The login page, carrying what this phone is so the device it signs in as is named for it.
  func showLogin() {
    shell.refreshNativeInfo()
    shell.loadPublic("app/login", query: [
      "device[name]": DeviceKind.deviceName,
      "device[platform]": DeviceKind.current.platform,
      "device[model]": DeviceKind.model,
      "device[os_version]": UIDevice.current.systemVersion,
      "device[app_version]": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1",
      "device[timezone]": TimeZone.current.identifier,
    ])
  }

  func signedInNow() {
    signedIn = true
    shell.refreshNativeInfo()
    PushService.shared.register()
    shell.load(Self.indexPath)
    didBecomeActive()
  }

  func signOut() async {
    _ = try? await APIClient.shared.delete("api/ios/session")
    forgetSignIn()
  }

  private func handleUnauthorized() {
    guard signedIn else { return }
    forgetSignIn()
  }

  private func forgetSignIn() {
    Session.signOut()
    signedIn = false
    shell.forgetSession()
    ListCatalog.forget()
    ListRecents.forget()
    OpensTo.forget()
    LaunchCover.forget()
    uncover()
    UIApplication.shared.shortcutItems = []
    WidgetCenter.shared.reloadAllTimelines()
    showLogin()
  }

  func reloadPage() {
    shell.load(shell.lastPath ?? Self.indexPath)
  }

  /// A page that couldn't load, with no copy kept, would leave the screen empty with nothing to
  /// tap. The index opens from the copy the page's service worker keeps, so it goes there instead.
  func pageFailed(_ url: URL) {
    uncover()
    guard signedIn, url.path != Self.indexPath else { return }
    shell.load(Self.indexPath)
  }

  /// A `lists://` link, a quick action or a link to the site. A list opens inside the page that's
  /// already showing when it can, so there's no reload; before the page is up, it loads.
  func handle(url: URL) {
    openingTask?.cancel()
    if url == launchedWith {
      launchedWith = nil
      return
    }
    guard let path = Self.path(for: url) else {
      UIApplication.shared.open(url)
      return
    }
    guard signedIn else { return }
    visit(path)
  }

  /// `focus` puts the cursor in a list's new-item field once it's showing.
  func visit(_ path: String, focus: Bool = false) {
    guard path == Self.indexPath || path.hasPrefix("\(Self.indexPath)/") else {
      shell.load(path)
      return
    }
    let argument = (try? JSONSerialization.data(withJSONObject: [path, ["focus": focus]]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"/lists\", {}]"
    let script = """
      (function(path, options) {
        if (!window.ListsShell || typeof window.ListsShell.visit !== "function") return false;
        window.ListsShell.visit(path, options);
        return true;
      })(...\(argument))
      """
    shell.webView.evaluateJavaScript(script) { [weak self] result, _ in
      guard (result as? Bool) != true else { return }
      Task { @MainActor in self?.shell.load(path) }
    }
  }

  /// The page a link opens in the app: a `lists://` link's list or index, or an app page on the
  /// site. Nil for anything that opens somewhere else.
  static func path(for url: URL) -> String? {
    if let path = ListLink.path(for: url) { return path }
    guard ["http", "https"].contains(url.scheme ?? ""), WebShell.opensInApp(url) else { return nil }
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.scheme = nil
    components?.host = nil
    components?.port = nil
    return components?.string
  }
}
