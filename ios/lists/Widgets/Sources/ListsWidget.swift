import AppIntents
import SwiftUI
import WidgetKit

struct ListsWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Lists"

  @Parameter(title: "Lists") var lists: [ListEntity]?
  @Parameter(title: "Counts", default: true) var counts: Bool
}

struct ListsEntry: TimelineEntry {
  var date: Date
  var snapshot: ListsSnapshot
  var configuration: ListsWidgetIntent
}

struct ListsProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> ListsEntry {
    ListsEntry(date: Date(), snapshot: .sample, configuration: ListsWidgetIntent())
  }

  func snapshot(for configuration: ListsWidgetIntent, in context: Context) async -> ListsEntry {
    if context.isPreview { return placeholder(in: context) }
    return ListsEntry(date: Date(), snapshot: await .load(), configuration: configuration)
  }

  func timeline(for configuration: ListsWidgetIntent, in context: Context) async -> Timeline<ListsEntry> {
    let entry = ListsEntry(date: Date(), snapshot: await .load(), configuration: configuration)
    return Timeline(entries: [entry], policy: .after(WidgetFetch.nextRefresh()))
  }
}

/// Buttons that each open one list, as many as the size holds: 4, 8 or 16.
struct ListsWidgetView: View {
  var entry: ListsEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let grid = family.circleGrid()
    let lists = entry.snapshot.picked(entry.configuration.lists, count: grid.columns * grid.rows)
    Group {
      if !entry.snapshot.signedIn {
        SignedOutView()
      } else if lists.isEmpty {
        WidgetNote(text: "No lists")
      } else {
        WidgetCircleGrid(count: lists.count, columns: grid.columns, rows: grid.rows) { index in
          Link(destination: lists[index].link) {
            ListButton(list: lists[index], counted: entry.configuration.counts)
          }
        }
      }
    }
    .overlay(alignment: .topTrailing) { StaleBadge(stale: entry.snapshot.stale, color: .secondary) }
    .widgetBackground(.page)
    .widgetURL(ListLink.index)
  }
}

/// One list as the board draws a button: a dark disc washed with the list's color, its icon in the
/// middle, its name under it, and how many items are left on it, unless the widget or the list has
/// counts turned off.
struct ListButton: View {
  var list: ListSummary
  var counted = true
  var size: CGFloat = WidgetCircleButton.size
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tint = Color(css: list.color) ?? WidgetCircleButton.task
    VStack(spacing: 3) {
      ZStack {
        Circle().fill(WidgetCircleButton.disc)
        Circle().fill(tint.opacity(0.16))
        Circle().strokeBorder(tint.opacity(0.75), lineWidth: max(size / 18, 1.5))
        BuddyIcon(name: ListIcon.drawable(list.icon), size: size * 0.46, color: SitePalette.dark.text)
      }
      .frame(width: size, height: size)
      .overlay(alignment: .topTrailing) {
        if counted, let count = list.shownCount { ListCount(count: count).offset(x: 5, y: -3) }
      }
      Text(list.name)
        .font(SiteFont.arial(10, bold: true))
        .foregroundStyle(WidgetTheme.current(scheme).site.text)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
  }
}

/// How many items are left on a list, as a badge; nothing when it's empty.
struct ListCount: View {
  var count: Int

  var body: some View {
    if count > 0 {
      Text(count > 99 ? "99+" : "\(count)")
        .font(SiteFont.arial(10, bold: true))
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .frame(minWidth: 17, minHeight: 17)
        .background(Capsule().fill(WidgetTheme.complementary))
    }
  }
}

struct ListsWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "ListsButtons", intent: ListsWidgetIntent.self, provider: ListsProvider()) { entry in
      ListsWidgetView(entry: entry)
    }
    .configurationDisplayName("Lists")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .reloadsOnPush()
  }
}
