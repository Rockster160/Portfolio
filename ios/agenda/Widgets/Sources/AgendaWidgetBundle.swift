import AppIntents
import SwiftUI
import WidgetKit

@main
struct AgendaWidgetBundle: WidgetBundle {
  var body: some Widget {
    UpNextWidget()
  }
}

/// The next few events, from the same endpoint and drawn the same way as Familiar's agenda
/// widget (`AgendaWidget.swift`), opening the calendar on a tap.
struct UpNextWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "AgendaUpNext", intent: AgendaWidgetIntent.self, provider: AgendaProvider()) { entry in
      AgendaWidgetView(entry: entry, title: "Up next")
    }
    .configurationDisplayName("Up next")
    .description("The next few events on your calendars.")
    .supportedFamilies(WidgetFamily.offered([.systemSmall, .systemMedium, .systemLarge], lockScreen: [.rectangular, .inline]))
    .reloadsOnPush()
  }
}

/// Lets the server reload the widget the moment an event changes, instead of it waiting for its
/// next timeline. The token goes to the server on the device record. Before iOS 26 a silent push
/// to the app does it instead.
@available(iOS 26, *)
struct AgendaWidgetPushHandler: WidgetPushHandler {
  init() {}

  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    let token = pushInfo.token.map { String(format: "%02x", $0) }.joined()
    SharedStore.defaults.set(token, forKey: AgendaWidgetPush.tokenKey)
    Task {
      _ = try? await APIClient.shared.patch("api/ios/device", body: ["widget_push_token": token], as: JSONValue.self)
    }
  }
}

extension WidgetConfiguration {
  /// Reloads when the server pushes, where iOS can (26 on).
  func reloadsOnPush() -> some WidgetConfiguration {
    if #available(iOS 26, *) { return pushHandler(AgendaWidgetPushHandler.self) }
    return self
  }
}
