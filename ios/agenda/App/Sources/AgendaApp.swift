import SwiftUI
import UserNotifications
import WidgetKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@main
struct AgendaApp: App {
  #if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  #else
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  #endif
  @StateObject private var model = AppModel.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    #if os(macOS)
    // One window, since the whole app is one web view and a view can only be in one. The Mac's
    // coming to the front is the app delegate's.
    Window("Agenda", id: "main") {
      content
        .frame(minWidth: 420, minHeight: 520)
        .toolbar(removing: .title)
    }
    .defaultSize(width: 1100, height: 800)
    .commands { macCommands }
    #else
    WindowGroup {
      content
    }
    .onChange(of: scenePhase) { _, phase in
      switch phase {
      case .active: model.didBecomeActive()
      case .background: model.didEnterBackground()
      default: break
      }
    }
    #endif
  }

  private var content: some View {
    RootView()
      .environmentObject(model)
      .onOpenURL { model.handle(url: $0) }
  }

  #if os(macOS)
  /// File > New Event in place of the phone's quick action, the calendar's views on the keys
  /// Calendar uses for them, and a browser's reload.
  @CommandsBuilder
  private var macCommands: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("New Event") { QuickActions.newEvent() }
        .keyboardShortcut("n")
    }
    CommandGroup(before: .toolbar) {
      Button("Day") { model.show("/agenda") }
        .keyboardShortcut("1")
      Button("Week") { model.show("/agenda/grid") }
        .keyboardShortcut("2")
      Button("Month") { model.show("/agenda/month") }
        .keyboardShortcut("3")
      Divider()
    }
    CommandGroup(after: .toolbar) {
      Button("Reload Page") { model.reloadShowing() }
        .keyboardShortcut("r")
      Button("Reload From Server") { model.reloadShowing(fromServer: true) }
        .keyboardShortcut("r", modifiers: [.command, .shift])
    }
  }
  #endif
}

/// Opens a link outside the app, in the browser or the app it belongs to.
@MainActor
func openOutside(_ url: URL) {
  #if os(macOS)
  NSWorkspace.shared.open(url)
  #else
  UIApplication.shared.open(url)
  #endif
}

/// What the app opens to on a cold launch: the page a quick action or a link named, handed over
/// by the scene's connection options before the first page loads.
@MainActor
enum LaunchTarget {
  static var url: URL?
}

/// App-wide state: who's signed in, and the one web view every screen is shown in.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()
  #if os(macOS)
  /// The week grid, which the calendar's web app on the Mac opens to as well.
  nonisolated static let indexPath = "/agenda/grid"
  #else
  /// The day: the week is the wall calendar's view, and too narrow on a phone to read.
  nonisolated static let indexPath = "/agenda"
  #endif

  let shell: WebShell
  let progress: PageProgress
  @Published private(set) var signedIn = Session.isSignedIn
  /// The page couldn't load and nothing was kept from last time, so there's nothing to show.
  @Published private(set) var unreachable = false
  /// Brings the window back if it was closed. The Mac app keeps running without it, and a page it's
  /// asked to open, from a notification say, should be seen.
  var showWindow: () -> Void = {}
  /// The link the app was launched with, which SwiftUI hands to `onOpenURL` again once the
  /// window is up; it's already loading by then.
  private var launchedWith: URL?

  init() {
    shell = WebShell { name, args in try await AppBridge.handle(name, args) }
    progress = PageProgress(webView: shell.webView)
    shell.handleAppURL = { AppModel.shared.handle(url: $0) }
    shell.openExternally = { openOutside($0) }
    shell.sessionExpired = { AppModel.shared.reloadPage() }
    shell.loadFailed = { AppModel.shared.pageFailed($0) }
    NotificationCenter.default.addObserver(forName: .appUnauthorized, object: nil, queue: .main) { _ in
      Task { @MainActor in AppModel.shared.handleUnauthorized() }
    }
    launchedWith = LaunchTarget.url
    LaunchTarget.url = nil
    if signedIn {
      shell.load(launchedWith.flatMap(Self.path(for:)) ?? Self.indexPath)
    } else {
      showLogin()
    }
  }

  func didBecomeActive() {
    if unreachable { retry() }
    // A launch target handed over after the first page started loading still gets opened.
    if let url = LaunchTarget.url {
      LaunchTarget.url = nil
      handle(url: url)
    }
    guard signedIn else { return }
    QuickActions.apply()
    // The page fetches whatever changed while the app was away, if it listens for this.
    shell.emit("calendar:resume")
    Task {
      await DeviceSync.push()
      WidgetCenter.shared.reloadAllTimelines()
      await Outbox.flush()
    }
  }

  #if os(iOS)
  /// Answers sent from a notification while the app was closed may still be waiting, and go out
  /// the next time the system gives the app a moment with a network.
  func didEnterBackground() {
    guard signedIn else { return }
    BackgroundWork.schedule()
  }
  #endif

  /// The login page, carrying what this device is so the device it signs in as is named for it.
  func showLogin() {
    shell.refreshNativeInfo()
    shell.loadPublic("app/login", query: [
      "device[name]": DeviceKind.deviceName,
      "device[platform]": DeviceKind.current.platform,
      "device[model]": DeviceKind.model,
      "device[os_version]": DeviceKind.osVersion,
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
    Task { await askForNotifications() }
  }

  /// Reminders and invitations are most of what the calendar does for someone away from it, so a
  /// device signing in asks to show them, once. Allowed, it starts getting them; an answer given
  /// before stands, and can be changed from the device's page.
  private func askForNotifications() async {
    guard await PushService.shared.permission() == "undetermined" else { return }
    let granted = await PushService.shared.enable()
    await DeviceSync.push(turnOn: granted ? ["push"] : [])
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
    QuickActions.clear()
    WidgetCenter.shared.reloadAllTimelines()
    showLogin()
  }

  func reloadPage() {
    shell.load(shell.lastPath ?? Self.indexPath)
  }

  /// The page on screen asked for again, as a browser's reload, so the service worker fetches the
  /// newest copy rather than answering with the kept one. The page switches views in place, so
  /// only the web view knows which one is showing. With no page up yet, the last one loads.
  func reloadShowing(fromServer: Bool = false) {
    guard signedIn, !unreachable, shell.webView.url != nil else {
      retry()
      return
    }
    if fromServer {
      shell.webView.reloadFromOrigin()
    } else {
      shell.webView.reload()
    }
  }

  /// One of the calendar's pages, chosen from the Mac's menus.
  func show(_ path: String) {
    guard signedIn else { return }
    showWindow()
    shell.load(path)
  }

  /// A page that couldn't load would leave the screen empty with nothing to tap, so the
  /// calendar opens instead.
  func pageFailed(_ url: URL) {
    // Another page took over before this one finished, which isn't the connection.
    guard !shell.webView.isLoading else { return }
    guard signedIn, url.path != Self.indexPath else {
      unreachable = true
      return
    }
    shell.load(Self.indexPath)
  }

  func retry() {
    unreachable = false
    if signedIn {
      reloadPage()
    } else {
      showLogin()
    }
  }

  /// A widget's or quick action's link, a notification's page, or a link to the site.
  func handle(url: URL) {
    if url == launchedWith {
      launchedWith = nil
      return
    }
    guard let path = Self.path(for: url) else {
      openOutside(url)
      return
    }
    guard signedIn else { return }
    showWindow()
    shell.load(path)
  }

  /// The page a link opens in the app: an app page on the site, or, for a link in the app's own
  /// scheme, its page when that's an app page and the calendar when it isn't, so a link meant for
  /// this app never leaves it. Nil for anything that opens somewhere else.
  static func path(for url: URL) -> String? {
    if let page = DeepLink.page(for: url) {
      return WebShell.opensInApp(page) ? relative(page) : indexPath
    }
    guard ["http", "https"].contains(url.scheme ?? ""), WebShell.opensInApp(url) else { return nil }
    return relative(url)
  }

  private static func relative(_ url: URL) -> String? {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.scheme = nil
    components?.host = nil
    components?.port = nil
    return components?.string
  }
}
