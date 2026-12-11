import AppIntents
import SwiftUI
import WidgetKit

@main
struct FamiliarWidgetBundle: WidgetBundle {
  var body: some Widget {
    // The order the widget gallery lists them in.
    HotLinksWidget()
    ListWidget()
    AgendaWidget()
    ButtonsWidget()
    HearthWidget()
    PanelWidget()
    #if !targetEnvironment(macCatalyst)
    TimerLiveActivity()
    #endif
    // Control Center buttons came with iOS 18, and opening a page from one with 18.2.
    if #available(iOS 18.2, *) {
      HotLinkControl()
      CommandControl()
    }
  }
}

/// Lets the server reload widgets the moment their data changes, instead of each widget waiting
/// for its next timeline refresh. The token goes to the server on the device record. Before iOS 26
/// widgets only refresh on their timelines.
@available(iOS 26, *)
struct FamiliarWidgetPushHandler: WidgetPushHandler {
  init() {}

  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    let token = pushInfo.token.map { String(format: "%02x", $0) }.joined()
    SharedStore.defaults.set(token, forKey: "widget_push_token")
    Task {
      _ = try? await APIClient.shared.patch("api/ios/device", body: ["widget_push_token": token], as: JSONValue.self)
    }
  }
}

extension WidgetConfiguration {
  /// Reloads when the server pushes, where iOS can (26 on).
  func reloadsOnPush() -> some WidgetConfiguration {
    if #available(iOS 26, *) { return pushHandler(FamiliarWidgetPushHandler.self) }
    return self
  }
}

// MARK: - Control Center / Lock Screen / Action button

@available(iOS 18.2, *)
struct RunHotLinkControlIntent: ControlConfigurationIntent {
  static let title: LocalizedStringResource = "Hot Link"
  @Parameter(title: "Hot link") var link: HotLinkEntity?
}

/// Runs a hot link from Control Center, the Lock Screen or the Action button.
@available(iOS 18.2, *)
struct PerformHotLinkIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Hot Link"
  static let isDiscoverable = false

  @Parameter(title: "Hot link") var link: HotLinkEntity?
  @Parameter(title: "Answer") var answer: String?

  init() {}
  init(link: HotLinkEntity?) { self.link = link }

  func perform() async throws -> some IntentResult & OpensIntent {
    guard let hotLink = link?.link else { return .result() }
    if hotLink.action.kind == .prompt {
      let fallback = await AskIntent.ask(hotLink.pressed, source: "control", answer: $answer)
      return fallback.map { .result(opensIntent: OpenURLIntent($0)) } ?? .result()
    }
    switch await ActionRunner.run(hotLink.action, source: "control") {
    case .open(let url):
      return .result(opensIntent: OpenURLIntent(url))
    case .replied(let reply):
      await ActionRunner.notify(reply, title: hotLink.title)
      return .result()
    case .failed(let notSent):
      await ActionRunner.notify(notSent, title: hotLink.title)
      return .result()
    case .queued:
      return .result()
    }
  }
}

@available(iOS 18.2, *)
struct HotLinkControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(kind: "FamiliarHotLinkControl", intent: RunHotLinkControlIntent.self) { configuration in
      ControlWidgetButton(action: PerformHotLinkIntent(link: configuration.link)) {
        Label(configuration.link?.title ?? "Hot Link", systemImage: configuration.link?.icon ?? "bolt.fill")
      }
    }
    .displayName("Familiar Hot Link")
    .description("Run one of your hot links.")
  }
}

/// "Tell Familiar" from Control Center, the Lock Screen or the Action button, asked in place.
@available(iOS 18.2, *)
struct CommandControl: ControlWidget {
  static let tell = ButtonAction(kind: .prompt, sendAs: .familiar, placeholder: "Tell Familiar", inline: true)

  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "FamiliarComposeControl") {
      ControlWidgetButton(action: AskIntent(Self.tell, source: "control")) {
        Label("Tell Familiar", systemImage: "bubble.left.and.text.bubble.right.fill")
      }
    }
    .displayName("Tell Familiar")
    .description("Type a command or a message to Familiar.")
  }
}
