import AppIntents
import Foundation
import WidgetKit

/// What a widget button does when pressed. The action travels as JSON because a widget button can
/// carry any ButtonAction the server or the user configured.
struct RunActionIntent: AppIntent {
  static let title: LocalizedStringResource = "Run Familiar Action"
  static let isDiscoverable = false

  @Parameter(title: "Action") var payload: String
  @Parameter(title: "Source") var source: String

  init() {}

  init(_ action: ButtonAction, source: String) {
    let data = (try? SharedStore.encoder.encode(action)) ?? Data()
    payload = String(data: data, encoding: .utf8) ?? "{}"
    self.source = source
  }

  func perform() async throws -> some IntentResult {
    guard let data = payload.data(using: .utf8),
          let action = try? SharedStore.decoder.decode(ButtonAction.self, from: data) else {
      return .result()
    }
    switch await ActionRunner.run(action, source: source) {
    case .replied(let reply): await ActionRunner.notify(reply, title: action.value ?? "Familiar")
    case .failed(let notSent): await ActionRunner.notify(notSent, title: action.value ?? "Familiar")
    case .queued, .open: break
    }
    // A press usually changes what the widget shows (a toggle, a state); ask for fresh data now.
    try? await Task.sleep(nanoseconds: 1_200_000_000)
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

/// An "Ask, then send" from a widget or a control: asked where it was pressed, the way a shortcut
/// asks. Where the system can't ask, the app opens straight to the same question.
struct AskIntent: AppIntent {
  static let title: LocalizedStringResource = "Ask, Then Send"
  static let isDiscoverable = false

  @Parameter(title: "Action") var payload: String
  @Parameter(title: "Source") var source: String
  @Parameter(title: "Answer") var answer: String?

  init() {}

  init(_ action: ButtonAction, source: String) {
    let data = (try? SharedStore.encoder.encode(action)) ?? Data()
    payload = String(data: data, encoding: .utf8) ?? "{}"
    self.source = source
  }

  func perform() async throws -> some IntentResult & OpensIntent {
    let page = await pageToOpen()
    if #available(iOS 18.0, *) {
      if let page { return .result(opensIntent: OpenURLIntent(page)) }
      return .result()
    }
    // Before 18 an intent can't open a page, so a question the system couldn't ask goes unasked.
    return .result()
  }

  private func pageToOpen() async -> URL? {
    guard let data = payload.data(using: .utf8),
          let action = try? SharedStore.decoder.decode(ButtonAction.self, from: data) else { return nil }
    return await Self.ask(action, source: source, answer: $answer)
  }

  /// Asks, then sends what was typed; a reply that was waited for comes as a notification. Returns
  /// the prompt page to open instead when the system can't ask here.
  static func ask(_ action: ButtonAction, source: String, answer: IntentParameter<String?>) async -> URL? {
    let question = action.placeholder ?? (action.sendAs == .command ? "Command" : "Familiar")
    let typed: String?
    do {
      typed = try await answer.requestValue(IntentDialog(stringLiteral: question))
    } catch {
      if error is CancellationError || Task.isCancelled { return nil }
      return DeepLink.compose(action)
    }
    guard let typed, !typed.isEmpty else { return nil }
    let send = ButtonAction(kind: action.sendAs ?? .familiar, prefix: action.prefix, data: action.data, inline: action.inline)
    switch await ActionRunner.run(send, typed: typed, source: source) {
    case .replied(let reply): await ActionRunner.notify(reply, title: question)
    case .failed(let notSent): await ActionRunner.notify(notSent, title: question)
    case .queued, .open: break
    }
    return nil
  }
}

/// Checks a list item off from the widget without opening anything.
struct ToggleListItemIntent: AppIntent {
  static let title: LocalizedStringResource = "Toggle List Item"
  static let isDiscoverable = false

  @Parameter(title: "List") var listId: String
  @Parameter(title: "Item") var itemId: Int
  @Parameter(title: "Name") var name: String
  @Parameter(title: "Checked") var checked: Bool

  init() {}

  init(listId: Int, itemId: Int, name: String, checked: Bool) {
    self.listId = String(listId)
    self.itemId = itemId
    self.name = name
    self.checked = checked
  }

  func perform() async throws -> some IntentResult {
    WidgetOverrides.set(listId: listId, itemId: itemId, checked: checked)
    WidgetCenter.shared.reloadAllTimelines()
    Outbox.enqueue(OutboxItem(
      kind: .listToggle,
      text: name,
      key: listId,
      data: .object(["item_id": .number(Double(itemId)), "checked": .bool(checked)]),
      source: "widget",
    ))
    await Outbox.flush()
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

/// A tick shows immediately in the widget even while the request is still queued, then the
/// server's copy takes over once it agrees.
enum WidgetOverrides {
  private static let key = "widget_list_overrides"

  static func set(listId: String, itemId: Int, checked: Bool) {
    var all = SharedStore.load([String: Bool].self, key: key) ?? [:]
    all["\(listId):\(itemId)"] = checked
    SharedStore.save(all, key: key)
  }

  static func apply(to data: ListWidgetData) -> ListWidgetData {
    var all = SharedStore.load([String: Bool].self, key: key) ?? [:]
    var copy = data
    copy.items = data.items.map { item in
      var item = item
      let overrideKey = "\(data.id):\(item.id)"
      if let checked = all[overrideKey] {
        if (item.checked ?? false) == checked {
          all.removeValue(forKey: overrideKey)
        } else {
          item.checked = checked
        }
      }
      return item
    }
    // A checked item leaves the list, and one added back later returns under the same id unchecked,
    // so a tick for an item the list no longer has is let go rather than hiding it for good.
    let present = Set(data.items.map { "\(data.id):\($0.id)" })
    for overrideKey in all.keys where overrideKey.hasPrefix("\(data.id):") && !present.contains(overrideKey) {
      all.removeValue(forKey: overrideKey)
    }
    SharedStore.save(all, key: key)
    return copy
  }
}
