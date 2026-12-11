import AppIntents
import SwiftUI
import WidgetKit

/// Each widget set up on its own under Edit Widget: which list goes in each place, and which of
/// them show how many items are left. The lists are numbered slots because iOS needs each as its
/// own parameter to keep an order; none picked shows the person's first lists.
struct ListsWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Lists"

  static var parameterSummary: some ParameterSummary {
    When(widgetFamily: .equalTo, .systemSmall) {
      When(\.$countMode, .equalTo, .chosen) {
        Summary {
          \.$list1
          \.$list2
          \.$list3
          \.$list4
          \.$countMode
          \.$countedLists
        }
      } otherwise: {
        Summary {
          \.$list1
          \.$list2
          \.$list3
          \.$list4
          \.$countMode
        }
      }
    } otherwise: {
      When(widgetFamily: .equalTo, .systemMedium) {
        When(\.$countMode, .equalTo, .chosen) {
          Summary {
            \.$list1
            \.$list2
            \.$list3
            \.$list4
            \.$list5
            \.$list6
            \.$list7
            \.$list8
            \.$countMode
            \.$countedLists
          }
        } otherwise: {
          Summary {
            \.$list1
            \.$list2
            \.$list3
            \.$list4
            \.$list5
            \.$list6
            \.$list7
            \.$list8
            \.$countMode
          }
        }
      } otherwise: {
        When(\.$countMode, .equalTo, .chosen) {
          Summary {
            \.$list1
            \.$list2
            \.$list3
            \.$list4
            \.$list5
            \.$list6
            \.$list7
            \.$list8
            \.$list9
            \.$list10
            \.$list11
            \.$list12
            \.$list13
            \.$list14
            \.$list15
            \.$list16
            \.$countMode
            \.$countedLists
          }
        } otherwise: {
          Summary {
            \.$list1
            \.$list2
            \.$list3
            \.$list4
            \.$list5
            \.$list6
            \.$list7
            \.$list8
            \.$list9
            \.$list10
            \.$list11
            \.$list12
            \.$list13
            \.$list14
            \.$list15
            \.$list16
            \.$countMode
          }
        }
      }
    }
  }

  @Parameter(title: "List 1") var list1: ListEntity?
  @Parameter(title: "List 2") var list2: ListEntity?
  @Parameter(title: "List 3") var list3: ListEntity?
  @Parameter(title: "List 4") var list4: ListEntity?
  @Parameter(title: "List 5") var list5: ListEntity?
  @Parameter(title: "List 6") var list6: ListEntity?
  @Parameter(title: "List 7") var list7: ListEntity?
  @Parameter(title: "List 8") var list8: ListEntity?
  @Parameter(title: "List 9") var list9: ListEntity?
  @Parameter(title: "List 10") var list10: ListEntity?
  @Parameter(title: "List 11") var list11: ListEntity?
  @Parameter(title: "List 12") var list12: ListEntity?
  @Parameter(title: "List 13") var list13: ListEntity?
  @Parameter(title: "List 14") var list14: ListEntity?
  @Parameter(title: "List 15") var list15: ListEntity?
  @Parameter(title: "List 16") var list16: ListEntity?
  @Parameter(title: "Counts", default: .all) var countMode: ListCountMode
  @Parameter(title: "Counted Lists") var countedLists: [ListEntity]?

  /// The slots picked, in their order; empty ones are skipped.
  var pickedLists: [ListEntity] {
    [list1, list2, list3, list4, list5, list6, list7, list8,
     list9, list10, list11, list12, list13, list14, list15, list16].compactMap { $0 }
  }

  func counts(_ list: ListSummary) -> Bool {
    switch countMode {
    case .all: return true
    case .none: return false
    case .chosen: return countedLists?.contains { $0.id == list.id } ?? false
    }
  }
}

/// Which of a widget's lists show how many items are left on them.
enum ListCountMode: String, AppEnum {
  case all, none, chosen

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Counts"
  static let caseDisplayRepresentations: [ListCountMode: DisplayRepresentation] = [
    .all: "All lists",
    .none: "None",
    .chosen: "Chosen lists",
  ]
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
    let lists = entry.snapshot.picked(entry.configuration.pickedLists, count: grid.columns * grid.rows)
    Group {
      if !entry.snapshot.signedIn {
        SignedOutView()
      } else if lists.isEmpty {
        WidgetNote(text: "No lists")
      } else {
        WidgetCircleGrid(count: lists.count, columns: grid.columns, rows: grid.rows) { index in
          Link(destination: lists[index].link) {
            ListButton(list: lists[index], counted: entry.configuration.counts(lists[index]))
          }
        }
      }
    }
    .overlay(alignment: .topTrailing) { StaleBadge(stale: entry.snapshot.stale, color: .secondary) }
    .widgetBackground(.page)
    .widgetURL(ListLink.index)
  }
}

/// One list as the hearth draws a button: a dark disc washed with the list's color, its icon in the
/// middle, its name under it, and how many items are left on it when the widget counts that list.
struct ListButton: View {
  var list: ListSummary
  var counted = true
  var size: CGFloat = WidgetCircleButton.size
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tint = Color(css: list.color) ?? WidgetCircleButton.spell
    VStack(spacing: 3) {
      ZStack {
        Circle().fill(WidgetCircleButton.disc)
        Circle().fill(tint.opacity(0.16))
        Circle().strokeBorder(tint.opacity(0.75), lineWidth: max(size / 18, 1.5))
        FamiliarIcon(name: ListIcon.drawable(list.icon), size: size * 0.46, color: SitePalette.dark.text)
      }
      .frame(width: size, height: size)
      .overlay(alignment: .topTrailing) {
        if counted { ListCount(count: list.unchecked ?? 0).offset(x: 5, y: -3) }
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
