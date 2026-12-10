import SwiftUI
import UserNotifications
import WidgetKit

@main
struct BuddyApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var model = AppModel.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      RootView()
        .environmentObject(model)
        .onOpenURL { model.handle(url: $0) }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
          if let url = activity.webpageURL { model.handle(url: url) }
        }
    }
    .onChange(of: scenePhase) { _, phase in
      switch phase {
      case .active: model.didBecomeActive()
      case .background:
        Outbox.releaseHeld()
        BackgroundWork.schedule()
      default: break
      }
    }
    .commands {
      // On the Mac, and an iPad with a keyboard. Both shortcuts do the same full reload, the way
      // a browser's ⌘R and ⇧⌘R both reload.
      CommandGroup(after: .toolbar) {
        Button("Reload Page") { model.reloadShortcut() }
          .keyboardShortcut("r")
        Button("Reload From Server") { model.reloadShortcut() }
          .keyboardShortcut("r", modifiers: [.command, .shift])
      }
    }
  }
}

/// App-wide state: who's signed in, and the one web view every screen is shown in.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()

  let shell: WebShell
  let progress: PageProgress
  let responsiveness: Responsiveness
  @Published private(set) var signedIn = Session.isSignedIn
  var route: DeepLink.Route? {
    didSet { if let route { apply(route) } }
  }

  var isShowingBuddy: Bool {
    shell.webView.url.map { AppPages.buddyPage($0) == "chat" } ?? false
  }

  init() {
    shell = WebShell { name, args in try await AppBridge.handle(name, args) }
    progress = PageProgress(webView: shell.webView)
    responsiveness = Responsiveness(webView: shell.webView)
    shell.handleAppURL = { AppModel.shared.handle(url: $0) }
    shell.openExternally = { UIApplication.shared.open($0) }
    shell.sessionExpired = { AppModel.shared.reloadPage() }
    shell.loadFailed = { AppModel.shared.pageFailed($0) }
    shell.confirmPanel = { await SiteDialog.confirm($0) }
    NotificationCenter.default.addObserver(forName: .appUnauthorized, object: nil, queue: .main) { _ in
      Task { @MainActor in AppModel.shared.handleUnauthorized() }
    }
    NotificationCenter.default.addObserver(forName: .outboxChanged, object: nil, queue: .main) { _ in
      Task { @MainActor in AppModel.shared.shell.emit("buddy:outbox") }
    }
    if signedIn {
      shell.load(Self.homePath())
    } else {
      showLogin()
    }
  }

  func didBecomeActive() {
    guard signedIn else { return }
    Outbox.holdPageCopies()
    // Recorded notes left on the phone go up, and a stretch nobody heard live can be read now.
    Task { await VoicePieceUploads.shared.flush() }
    // Opening the app clears the icon number, always; the server's next count repaints it.
    UNUserNotificationCenter.current().setBadgeCount(0)
    Task {
      await QuickActions.performPending()
      // Siri's routine and list names come from the catalog, so it's told only when that changed.
      let before = Catalog.cached
      if let fresh = try? await Catalog.refresh(), fresh != before {
        BuddyShortcuts.updateAppShortcutParameters()
      }
      await DeviceSync.push()
      await FeatureManager.shared.syncAll(reason: "foreground")
      WidgetCenter.shared.reloadAllTimelines()
      await WebShell.refreshComposePage()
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
    shell.load(Self.homePath())
    didBecomeActive()
  }

  func signOut() async {
    _ = try? await APIClient.shared.delete("api/ios/session")
    Session.signOut()
    signedIn = false
    shell.forgetSession()
    WidgetCenter.shared.reloadAllTimelines()
    WatchLink.shared.update()
    showLogin()
  }

  func reloadPage() {
    shell.load(shell.lastPath ?? Self.homePath())
  }

  /// ⌘R. A page with its own reload button (Buddy's) cancels `buddy:reload` and presses it, which
  /// waits for the server and empties every cache first; any other page is simply loaded again.
  func reloadShortcut() {
    let webView = shell.webView
    let ask = "window.dispatchEvent(new CustomEvent('buddy:reload', { cancelable: true }))"
    webView.evaluateJavaScript(ask) { result, _ in
      if (result as? Bool) != false { webView.reload() }
    }
  }

  /// A page that couldn't load, with no copy kept, would leave the screen empty with nothing to
  /// tap. Buddy itself opens from the copy it keeps on the phone, so it goes there instead, where
  /// the page says it can't reach the server and keeps trying.
  func pageFailed(_ url: URL) {
    guard signedIn, let buddy = URL(string: Self.buddyPath()), url != buddy else { return }
    shell.load(Self.buddyPath())
  }

  private func handleUnauthorized() {
    guard signedIn else { return }
    Session.signOut()
    signedIn = false
    shell.forgetSession()
    WatchLink.shared.update()
    showLogin()
  }

  func handle(url: URL) {
    guard let route = DeepLink.parse(url) else {
      UIApplication.shared.open(url)
      return
    }
    self.route = route
  }

  func open(urlString: String) {
    if let url = URL(string: urlString), url.scheme != nil {
      handle(url: url)
    } else {
      route = .web(path: urlString)
    }
  }

  private func apply(_ route: DeepLink.Route) {
    guard signedIn else { return }
    switch route {
    case .home:
      shell.load(Self.homePath())
    case .buddy(let id):
      shell.load(Self.buddyPath(conversationId: id))
    case .web(let path):
      // Another page opens where it lives, unless this phone is set to keep pages in the app.
      if let url = URL(string: path, relativeTo: AppIdentity.serverURL)?.absoluteURL, !WebShell.opensInApp(url) {
        UIApplication.shared.open(url)
      } else {
        shell.load(path)
      }
    case .checkIn(let id):
      Task { await openCheckIn(id: id) }
    case .compose(let action):
      shell.loadCompose(Self.composePath(action))
    case .queue:
      shell.load("/app/commands")
    case .settings:
      shell.load("/app/settings")
    case .feature(let feature):
      shell.load("/app/settings#feature-\(feature.rawValue)")
    case .hotLink(let id):
      if let link = HotLink.all.first(where: { $0.id == id }) {
        Task { await run(link.pressed, title: link.title, source: "hot_link") }
      }
    }
  }

  /// What this device opens to, as set on its page on the site: Buddy, another chat, or a board.
  static func homePath() -> String {
    let opensTo = Preferences.current.opensTo.split(separator: ":")
    guard opensTo.count == 2, let id = Int(opensTo[1]) else { return buddyPath() }
    switch opensTo[0] {
    case "chat": return buddyPath(conversationId: id)
    case "board": return bytePath("/board/\(id)", fallback: "/byte/board")
    default: return buddyPath()
    }
  }

  /// The Buddy page on its own subdomain, asked for directly: `/byte` on the main site is only a
  /// redirect there, and with no signal a redirect can't be followed, while the Buddy page's
  /// service worker answers for its own address straight from the phone.
  static func buddyPath(conversationId: Int? = nil) -> String {
    let query = conversationId.map { "?conversation_id=\($0)" } ?? ""
    return bytePath("/", fallback: "/byte") + query
  }

  private static func bytePath(_ path: String, fallback: String) -> String {
    let server = AppIdentity.serverURL
    guard let host = server.host, host.rangeOfCharacter(from: .letters) != nil,
          var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return fallback }
    components.host = "byte.\(host)"
    components.path = path
    return components.string ?? fallback
  }

  /// The quick prompt page for something that asks before it sends, e.g. "Take me to" + typed.
  static func composePath(_ action: ButtonAction) -> String {
    var components = URLComponents()
    components.path = "/app/compose"
    var items = [URLQueryItem(name: "send_as", value: (action.sendAs ?? .buddy).rawValue)]
    if let prefix = action.prefix { items.append(URLQueryItem(name: "prefix", value: prefix)) }
    if let placeholder = action.placeholder { items.append(URLQueryItem(name: "placeholder", value: placeholder)) }
    if let inline = action.inline { items.append(URLQueryItem(name: "inline", value: String(inline))) }
    if let data = action.data, let json = try? SharedStore.encoder.encode(data) {
      items.append(URLQueryItem(name: "data", value: String(data: json, encoding: .utf8)))
    }
    components.queryItems = items
    return components.string ?? "/app/compose"
  }

  /// A check-in opens the oldest unanswered prompt, or the mood check-in when nothing's waiting.
  func openCheckIn(id: String?) async {
    if let id, !id.isEmpty {
      route = .web(path: "/prompts/\(id)")
      return
    }
    struct CheckIns: Decodable {
      struct Prompt: Decodable {
        var id: Int
        var title: String?
        var url: String?
      }
      var prompts: [Prompt]
      var moodUrl: String?
    }
    if let reply = try? await APIClient.shared.get("api/ios/check_ins", as: CheckIns.self) {
      if let first = reply.prompts.first {
        route = .web(path: first.url ?? "/prompts/\(first.id)")
      } else {
        route = .web(path: reply.moodUrl ?? "/prompts")
      }
    } else {
      route = .web(path: "/prompts")
    }
  }

  func run(_ action: ButtonAction, title: String, source: String) async {
    switch await ActionRunner.run(action, source: source) {
    case .queued(let item):
      if Preferences.current.commandsShowConfirmations {
        shell.flash(Confirmation.afterFlush(item))
      }
    case .replied(let text):
      shell.flash(text)
    case .failed(let notSent):
      await ActionRunner.notify(notSent, title: title)
    case .open(let url):
      handle(url: url)
    }
  }
}
