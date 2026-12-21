import AppIntents
import UIKit

/// The Shortcuts action that opens the app to one list, picked from the person's lists, so an
/// automation (arriving at a store) can bring up the list it's for.
struct OpenListAppIntent: AppIntent {
  static let title: LocalizedStringResource = "Open List"
  static let description = IntentDescription("Opens Lists to the list picked.")
  static let openAppWhenRun = true

  @Parameter(title: "List") var list: ListEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Open \(\.$list)")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let link = ListLink.list(list.id)
    AppModel.shared.handle(url: link)
    // Still coming to the front, the app would otherwise go to the page it opens to after being
    // away, over this list; becoming active opens the launch target last.
    if UIApplication.shared.applicationState != .active { LaunchTarget.url = link }
    return .result()
  }
}
