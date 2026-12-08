import AppIntents
import SwiftUI
import WidgetKit

struct ListItemsIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "List"

  @Parameter(title: "List") var list: ListEntity?
  @Parameter(title: "Tap checks items off", default: true) var tapToCheck: Bool
  @Parameter(title: "Important first", default: true) var importantFirst: Bool
}

struct ListItemsEntry: TimelineEntry {
  var date: Date
  var data: ListWidgetData?
  /// The list as the catalog has it, for its icon and color.
  var summary: ListSummary?
  var stale: Bool
  var configuration: ListItemsIntent
  var signedIn: Bool
}

struct ListItemsProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> ListItemsEntry {
    ListItemsEntry(
      date: Date(),
      data: .sample,
      summary: nil,
      stale: false,
      configuration: ListItemsIntent(),
      signedIn: true,
    )
  }

  func snapshot(for configuration: ListItemsIntent, in context: Context) async -> ListItemsEntry {
    if context.isPreview { return placeholder(in: context) }
    return await entry(configuration)
  }

  func timeline(for configuration: ListItemsIntent, in context: Context) async -> Timeline<ListItemsEntry> {
    Timeline(entries: [await entry(configuration)], policy: .after(WidgetFetch.nextRefresh()))
  }

  /// Ticks left on the phone go out first, so the copy fetched after them already has them.
  private func entry(_ configuration: ListItemsIntent) async -> ListItemsEntry {
    guard Session.isSignedIn else {
      return ListItemsEntry(
        date: Date(),
        data: nil,
        summary: nil,
        stale: false,
        configuration: configuration,
        signedIn: false,
      )
    }
    await Outbox.flush()
    let id = configuration.list?.id ?? ListCatalog.cached.first?.id
    guard let id else {
      return ListItemsEntry(
        date: Date(),
        data: nil,
        summary: nil,
        stale: false,
        configuration: configuration,
        signedIn: true,
      )
    }
    let (data, stale) = await WidgetFetch.load(
      "api/ios/widgets/list/\(id)",
      cacheKey: "list-\(id)",
      as: ListWidgetData.self,
    )
    return ListItemsEntry(
      date: Date(),
      data: data.map(ListTicks.apply),
      summary: ListCatalog.find(id),
      stale: stale,
      configuration: configuration,
      signedIn: true,
    )
  }
}

/// One list's items, newest at the top as the list page orders them, each checkable in place.
struct ListItemsView: View {
  var entry: ListItemsEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme

  private var theme: WidgetTheme { WidgetTheme.current(scheme) }

  var body: some View {
    Group {
      if !entry.signedIn {
        SignedOutView()
      } else if let data = entry.data {
        content(data)
      } else {
        WidgetNote(text: "Pick a list")
      }
    }
    .widgetBackground(.page)
    .widgetURL(entry.data.map { ListLink.list($0.id) } ?? ListLink.index)
  }

  /// Rows a column holds under the header.
  private var capacity: Int {
    switch family {
    case .systemLarge, .systemExtraLarge: return 19
    default: return 7
    }
  }

  private var columns: Int {
    family == .systemMedium || family == .systemExtraLarge ? 2 : 1
  }

  @ViewBuilder
  private func content(_ data: ListWidgetData) -> some View {
    let open = items(data)
    VStack(alignment: .leading, spacing: 3) {
      WidgetHeader(
        title: data.name,
        icon: ListIcon.drawable(entry.summary?.icon),
        color: Color(css: entry.summary?.color),
        stale: entry.stale,
        trailing: "\(open.count)",
      )
      if open.isEmpty {
        Spacer()
        Text("All done")
          .font(SiteFont.arial(13, bold: true))
          .foregroundStyle(theme.muted)
          .frame(maxWidth: .infinity)
        Spacer()
      } else {
        let shown = Array(open.prefix(capacity * columns))
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: columns),
          alignment: .leading,
          spacing: 2,
        ) {
          ForEach(shown) { item in row(item, list: data) }
        }
        Spacer(minLength: 0)
        if open.count > shown.count {
          Text("+\(open.count - shown.count) more").font(SiteFont.arial(10)).foregroundStyle(theme.muted)
        }
      }
    }
  }

  private func items(_ data: ListWidgetData) -> [ListWidgetData.Item] {
    let open = data.items.filter { $0.checked != true }
    guard entry.configuration.importantFirst else { return open }
    return open.filter { $0.important == true } + open.filter { $0.important != true }
  }

  /// A box to tick and the item's name, an important item's box in gold.
  @ViewBuilder
  private func row(_ item: ListWidgetData.Item, list: ListWidgetData) -> some View {
    let mark = item.important == true ? WidgetTheme.important : theme.site.text.opacity(0.5)
    let label = HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 2.5)
        .strokeBorder(mark, lineWidth: 1.5)
        .frame(width: 10, height: 10)
      Text(item.name)
        .font(SiteFont.arial(13))
        .lineLimit(1)
        .foregroundStyle(Color(css: item.color) ?? theme.site.text)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    if entry.configuration.tapToCheck {
      Button(intent: CheckListItemIntent(listId: list.id, itemId: item.id, name: item.name)) { label }
        .buttonStyle(.plain)
    } else {
      label
    }
  }
}

struct ListItemsWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "ListsItems", intent: ListItemsIntent.self, provider: ListItemsProvider()) { entry in
      ListItemsView(entry: entry)
    }
    .configurationDisplayName("List")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    .reloadsOnPush()
  }
}

/// Checks an item off from the widget without opening the app. It goes out as a list change under
/// its own uuid with the time of the tap, the same as a tick on the list page, so it lands once
/// and never undoes a later tick made elsewhere.
struct CheckListItemIntent: AppIntent {
  static let title: LocalizedStringResource = "Check List Item"
  static let isDiscoverable = false

  @Parameter(title: "List") var listId: Int
  @Parameter(title: "Item") var itemId: Int
  @Parameter(title: "Name") var name: String

  init() {}

  init(listId: Int, itemId: Int, name: String) {
    self.listId = listId
    self.itemId = itemId
    self.name = name
  }

  func perform() async throws -> some IntentResult {
    let pressed = Date()
    var change = OutboxItem(
      kind: .listChange,
      text: name,
      key: String(listId),
      data: .object([
        "list_id": .number(Double(listId)),
        "kind": .string("check"),
        "item": .string(String(itemId)),
        "name": .string(name),
        "pressed_at": .string(ISO8601.string(pressed)),
      ]),
      source: "widget",
    )
    change.pressedAt = pressed
    Outbox.enqueue(change)
    WidgetCenter.shared.reloadAllTimelines()
    await Outbox.flush()
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

/// A tick shows in the widget straight away, while its change is still on the phone waiting for
/// signal. Once it's sent, the server's copy already has the item checked off.
enum ListTicks {
  static func apply(to data: ListWidgetData) -> ListWidgetData {
    let waiting = Set(Outbox.items.compactMap { change -> Int? in
      guard change.kind == .listChange, change.state != .rejected, change.key == String(data.id),
            change.data?["kind"]?.string == "check" else { return nil }
      return change.data?["item"]?.string.flatMap(Int.init)
    })
    guard !waiting.isEmpty else { return data }
    var copy = data
    copy.items = data.items.map { item in
      var item = item
      if waiting.contains(item.id) { item.checked = true }
      return item
    }
    return copy
  }
}

extension ListWidgetData {
  static let sample = ListWidgetData(
    id: 0,
    name: "Groceries",
    url: nil,
    count: 4,
    items: [
      Item(id: 1, name: "Milk", important: true),
      Item(id: 2, name: "Eggs"),
      Item(id: 3, name: "Coffee"),
      Item(id: 4, name: "Bananas"),
    ],
    buttons: nil,
  )
}
