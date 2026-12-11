import AppIntents
import SwiftUI
import WidgetKit

struct ListAccessoryIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "List"

  @Parameter(title: "List") var list: ListEntity?
  @Parameter(title: "Count", default: true) var counts: Bool
}

struct ListAccessoryEntry: TimelineEntry {
  var date: Date
  var snapshot: ListsSnapshot
  var configuration: ListAccessoryIntent

  /// The list picked, or the person's first one.
  var list: ListSummary? {
    snapshot.picked(configuration.list.map { [$0] }, count: 1).first
  }

  /// How many items are left, unless the widget has its count turned off.
  var count: Int? {
    configuration.counts ? list?.unchecked ?? 0 : nil
  }
}

struct ListAccessoryProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> ListAccessoryEntry {
    ListAccessoryEntry(date: Date(), snapshot: .sample, configuration: ListAccessoryIntent())
  }

  func snapshot(for configuration: ListAccessoryIntent, in context: Context) async -> ListAccessoryEntry {
    if context.isPreview { return placeholder(in: context) }
    return ListAccessoryEntry(date: Date(), snapshot: await .load(), configuration: configuration)
  }

  func timeline(for configuration: ListAccessoryIntent, in context: Context) async -> Timeline<ListAccessoryEntry> {
    let entry = ListAccessoryEntry(date: Date(), snapshot: await .load(), configuration: configuration)
    return Timeline(entries: [entry], policy: .after(WidgetFetch.nextRefresh()))
  }
}

/// One list on the Lock Screen: its icon and how many items are left, opening it on a tap.
struct ListAccessoryView: View {
  var entry: ListAccessoryEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let list = entry.list
    Group {
      if family == .accessoryCircular {
        ZStack {
          AccessoryWidgetBackground()
          VStack(spacing: 0) {
            FamiliarIcon(name: ListIcon.drawable(list?.icon), size: 18)
            if let count = entry.count, count > 0 {
              Text("\(count)").font(SiteFont.arial(13, bold: true))
            }
          }
        }
      } else {
        HStack(spacing: 6) {
          FamiliarIcon(name: ListIcon.drawable(list?.icon), size: 20)
          VStack(alignment: .leading, spacing: 0) {
            Text(list?.name ?? "Lists").font(SiteFont.arial(15, bold: true)).lineLimit(1).widgetAccentable()
            if let count = entry.count {
              Text("\(count)").font(SiteFont.arial(13))
            }
          }
          Spacer(minLength: 0)
        }
      }
    }
    .containerBackground(for: .widget) { Color.clear }
    .widgetURL(list?.link ?? ListLink.index)
  }
}

struct ListAccessoryWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "ListsOneList", intent: ListAccessoryIntent.self, provider: ListAccessoryProvider()) { entry in
      ListAccessoryView(entry: entry)
    }
    .configurationDisplayName("List")
    .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    .reloadsOnPush()
  }
}

// MARK: - Control Center

@available(iOS 18.2, *)
struct OpenListControlIntent: ControlConfigurationIntent {
  static let title: LocalizedStringResource = "List"

  @Parameter(title: "List") var list: ListEntity?
}

/// Opens one list from Control Center, the Lock Screen or the Action button.
@available(iOS 18.2, *)
struct OpenListIntent: AppIntent {
  static let title: LocalizedStringResource = "Open List"
  static let isDiscoverable = false

  @Parameter(title: "List") var list: ListEntity?

  init() {}
  init(list: ListEntity?) { self.list = list }

  func perform() async throws -> some IntentResult & OpensIntent {
    .result(opensIntent: OpenURLIntent(list.map { ListLink.list($0.id) } ?? ListLink.index))
  }
}

@available(iOS 18.2, *)
struct OpenListControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(kind: "ListsOpenList", intent: OpenListControlIntent.self) { configuration in
      ControlWidgetButton(action: OpenListIntent(list: configuration.list)) {
        Label(configuration.list?.name ?? "Lists", systemImage: "list.bullet")
      }
    }
    .displayName("List")
  }
}
