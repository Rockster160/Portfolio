import AppIntents
import SwiftUI
import WidgetKit

/// The agenda page's search decides what shows: the same words the search box takes
/// (is:event, kind:task, name:standup, -location:home, ...), run on the server over saved items
/// and recurring ones alike.
struct AgendaWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Agenda"
  static let description = IntentDescription("Upcoming agenda items, filtered with the agenda page's search.")

  @Parameter(title: "Search (blank for everything)") var query: String?
  @Parameter(title: "Days ahead", default: 2, inclusiveRange: (1, 365)) var days: Int
  @Parameter(title: "Title") var title: String?
  @Parameter(title: "Show locations", default: true) var showLocations: Bool
}

struct AgendaEntry: TimelineEntry {
  var date: Date
  var data: AgendaWidgetData?
  var stale: Bool
  var configuration: AgendaWidgetIntent
  var signedIn: Bool
}

struct AgendaProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> AgendaEntry {
    AgendaEntry(date: Date(), data: .sample, stale: false, configuration: AgendaWidgetIntent(), signedIn: true)
  }

  func snapshot(for configuration: AgendaWidgetIntent, in context: Context) async -> AgendaEntry {
    if context.isPreview { return placeholder(in: context) }
    return await entry(configuration, at: Date())
  }

  /// One entry per item ending and per departure, so the widget drops a finished event, or a
  /// departure that has gone, at that moment instead of waiting for the next fetch.
  func timeline(for configuration: AgendaWidgetIntent, in context: Context) async -> Timeline<AgendaEntry> {
    let first = await entry(configuration, at: Date())
    var entries = [first]
    let items = first.data?.items ?? []
    let moments = items.compactMap { $0.endsAt ?? $0.startsAt } + items.compactMap(\.leaveAt)
    let ends = moments.filter { $0 > Date() }.sorted().prefix(10)
    for end in ends {
      var later = first
      later.date = end
      entries.append(later)
    }
    return Timeline(entries: entries, policy: .after(WidgetFetch.nextRefresh(minutes: 30)))
  }

  private func entry(_ configuration: AgendaWidgetIntent, at date: Date) async -> AgendaEntry {
    guard Session.isSignedIn else {
      return AgendaEntry(date: date, data: nil, stale: false, configuration: configuration, signedIn: false)
    }
    let search = configuration.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let (data, stale) = await WidgetFetch.load(
      "api/ios/widgets/agenda",
      query: ["days": String(configuration.days), "limit": "20", "q": search.isEmpty ? nil : search],
      cacheKey: "agenda-\(configuration.days)-\(search)",
      as: AgendaWidgetData.self,
    )
    return AgendaEntry(date: date, data: data, stale: stale, configuration: configuration, signedIn: true)
  }
}

struct AgendaWidgetView: View {
  var entry: AgendaEntry
  /// The header when the widget's own Title is blank, ahead of the server's.
  var title: String?
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme

  private var theme: WidgetTheme { WidgetTheme.current(scheme) }

  var body: some View {
    Group {
      if !entry.signedIn {
        SignedOutView()
      } else {
        content
      }
    }
    .widgetBackground(.page)
    .widgetURL(DeepLink.web(entry.data?.url ?? "/agenda"))
  }

  private var items: [AgendaWidgetData.Item] {
    (entry.data?.items ?? []).filter { item in
      if item.allDay == true, let start = item.startsAt {
        let dayAfter = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start))
        return (dayAfter ?? start) > entry.date
      }
      return (item.endsAt ?? item.startsAt ?? .distantFuture) > entry.date
    }
  }

  /// The most items the widget tries to show. The home screen ones show as many of these as fit.
  private var capacity: Int {
    switch family {
    case .systemSmall, .systemMedium: return 8
    case .systemLarge, .systemExtraLarge: return 20
    case _ where family.isLockScreen(.rectangular): return 2
    default: return 1
    }
  }

  @ViewBuilder
  private var content: some View {
    let title = entry.configuration.title ?? self.title ?? entry.data?.title ?? "Agenda"
    switch family {
    case _ where family.isLockScreen(.inline):
      if let next = items.first {
        // The title goes last, so it's what gets cut short.
        if let leave = departure(next) {
          Text("\(Image(systemName: Self.travelSymbol(next))) \(leave) · \(time(next)) \(next.title)")
        } else {
          Text("\(time(next)) \(next.title)")
        }
      } else {
        Text("Nothing scheduled")
      }
    case _ where family.isLockScreen(.circular):
      VStack(spacing: 0) {
        Text("\(items.count)").font(SiteFont.arial(22, bold: true))
        Text("next").font(SiteFont.arial(9))
      }
    case _ where family.isLockScreen(.rectangular):
      VStack(alignment: .leading, spacing: 1) {
        ForEach(items.prefix(capacity)) { item in
          Text(item.title).font(SiteFont.arial(15, bold: true)).lineLimit(1).widgetAccentable()
          Group {
            if let leave = departure(item) {
              Text("\(time(item)) · \(Image(systemName: Self.travelSymbol(item))) \(leave)")
            } else {
              Text(time(item))
            }
          }
          .font(SiteFont.arial(12))
          .opacity(0.7)
        }
        if items.isEmpty { Text("Nothing scheduled").font(SiteFont.arial(12)) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    default:
      VStack(alignment: .leading, spacing: 2) {
        WidgetHeader(title: title, icon: "ti-fa-calendar", stale: entry.stale)
        if items.isEmpty {
          Text("Nothing scheduled")
            .font(SiteFont.arial(13))
            .foregroundStyle(theme.muted)
          Spacer(minLength: 0)
        } else {
          // Each try holds one item fewer, so the list ends on a whole item wherever the height runs
          // out, whatever the size of the phone.
          ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: min(items.count, capacity), through: 1, by: -1)), id: \.self) { count in
              list(Array(items.prefix(count)))
            }
          }
          Spacer(minLength: 0)
        }
      }
    }
  }

  private func list(_ shown: [AgendaWidgetData.Item]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(groups(shown), id: \.0) { day, dayItems in
        if entry.configuration.days > 1 {
          Text(day)
            .font(SiteFont.arial(11, bold: true))
            .foregroundStyle(theme.muted)
            .padding(.top, 1)
        }
        ForEach(dayItems) { row($0) }
      }
    }
  }

  /// The item's color as a dot, when it starts, and when to leave for it behind a car, bike or
  /// walking figure for how they get there, then its title and, on
  /// the wider widgets, where it is. See `TimesThenTitle` for when the title gets a line of its own.
  private func row(_ item: AgendaWidgetData.Item) -> some View {
    let location = item.location.flatMap { $0.isEmpty ? nil : $0 }
    let place = entry.configuration.showLocations && family != .systemSmall ? location : nil
    return TimesThenTitle(indent: 12) {
      HStack(spacing: 5) {
        Circle()
          .fill(Color(css: item.color) ?? theme.site.button)
          .frame(width: 7, height: 7)
        Text(time(item)).font(SiteFont.arial(12).monospacedDigit())
        if let leave = departure(item) {
          HStack(spacing: 3) {
            Image(systemName: Self.travelSymbol(item)).font(.system(size: 9))
            Text(leave).font(SiteFont.arial(12).monospacedDigit())
          }
          .padding(.leading, 3)
        }
      }
      .lineLimit(1)
      .foregroundStyle(theme.muted)
      Text(item.title)
        .font(SiteFont.arial(13))
        .foregroundStyle(theme.site.text)
        .lineLimit(1)
      if let place {
        Text("· \(place)")
          .font(SiteFont.arial(13))
          .foregroundStyle(theme.muted)
          .lineLimit(1)
      }
    }
  }

  /// A bike here is a motorbike.
  private static func travelSymbol(_ item: AgendaWidgetData.Item) -> String {
    switch item.travelBy {
    case "walk": return "figure.walk"
    case "bike": return "motorcycle"
    default: return "car.fill"
    }
  }

  /// When to set off, while that's still ahead. A departure the day before names its day, so it
  /// never reads as the same day as the item under it.
  private func departure(_ item: AgendaWidgetData.Item) -> String? {
    guard item.allDay != true, let leave = item.leaveAt, leave > entry.date, let start = item.startsAt else { return nil }
    if Calendar.current.isDate(leave, inSameDayAs: start) { return Self.clock(leave) }
    return "\(leave.formatted(.dateTime.weekday(.abbreviated))) \(Self.clock(leave))"
  }

  private func time(_ item: AgendaWidgetData.Item) -> String {
    if item.allDay == true { return "All day" }
    guard let start = item.startsAt else { return "" }
    // Already going: only its end is news, and kept short so the time never wraps.
    if start <= entry.date, let end = item.endsAt { return "→\(Self.clock(end))" }
    return Self.clock(start)
  }

  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("jmm")
    formatter.amSymbol = "am"
    formatter.pmSymbol = "pm"
    return formatter
  }()

  /// "8:30am", "8pm", or "20:00" where the clock is 24-hour. iOS puts a narrow no-break space
  /// before am/pm, so every kind of space goes, not just the plain one.
  private static func clock(_ date: Date) -> String {
    let text = formatter.string(from: date).filter { !$0.isWhitespace }
    guard text.hasSuffix("am") || text.hasSuffix("pm") else { return text }
    return text.replacingOccurrences(of: ":00", with: "")
  }

  private func groups(_ items: [AgendaWidgetData.Item]) -> [(String, [AgendaWidgetData.Item])] {
    var order: [String] = []
    var grouped: [String: [AgendaWidgetData.Item]] = [:]
    for item in items {
      let day = label(item.startsAt ?? entry.date)
      if grouped[day] == nil { order.append(day) }
      grouped[day, default: []].append(item)
    }
    return order.map { ($0, grouped[$0] ?? []) }
  }

  private func label(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return "Today" }
    if calendar.isDateInTomorrow(date) { return "Tomorrow" }
    return date.formatted(.dateTime.weekday(.wide).month().day())
  }
}

struct AgendaWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "FamiliarAgenda", intent: AgendaWidgetIntent.self, provider: AgendaProvider()) { entry in
      AgendaWidgetView(entry: entry)
    }
    .configurationDisplayName("Agenda")
    .description("What's coming up, from one agenda or all of them.")
    .supportedFamilies(WidgetFamily.offered([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge], lockScreen: [.rectangular, .circular, .inline]))
    .reloadsOnPush()
  }
}

/// An agenda line: the times first, then the title beside them when the WHOLE title fits there, or
/// on one line of its own under them when it doesn't, cut short there if it has to be. A title is
/// never wrapped, so an item is one line or two and never more. The place, when there is one,
/// follows the title and takes whatever room is left on its line, or none.
///
/// Subviews: the times, the title, then the place.
private struct TimesThenTitle: Layout {
  /// Where the second line starts, so the title sits under the time and not under the dot.
  var indent: CGFloat
  var gap: CGFloat = 5

  private struct Lines {
    var inline: Bool
    var times: CGSize
    var title: CGSize
    var size: CGSize
  }

  private func lines(_ width: CGFloat, _ subviews: Subviews) -> Lines {
    let times = subviews[0].sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
    let title = subviews[1].sizeThatFits(.unspecified)
    if times.width + gap + title.width <= width {
      return Lines(inline: true, times: times, title: title, size: CGSize(width: width, height: max(times.height, title.height)))
    }
    let below = subviews[1].sizeThatFits(ProposedViewSize(width: width - indent, height: nil))
    return Lines(inline: false, times: times, title: below, size: CGSize(width: width, height: times.height + below.height))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    lines(proposal.width ?? .infinity, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let found = lines(bounds.width, subviews)
    let firstMid = bounds.minY + (found.inline ? found.size.height : found.times.height) / 2
    subviews[0].place(at: CGPoint(x: bounds.minX, y: firstMid), anchor: .leading, proposal: ProposedViewSize(width: bounds.width, height: nil))

    let titleX = found.inline ? bounds.minX + found.times.width + gap : bounds.minX + indent
    let titleMid = found.inline ? firstMid : bounds.minY + found.times.height + found.title.height / 2
    let titleWidth = min(found.title.width, bounds.maxX - titleX)
    subviews[1].place(at: CGPoint(x: titleX, y: titleMid), anchor: .leading, proposal: ProposedViewSize(width: titleWidth, height: nil))

    guard subviews.count > 2 else { return }
    let placeX = titleX + titleWidth + 4
    let room = bounds.maxX - placeX
    // Too little room for a word of it reads as clutter, so the place is left off.
    let placeWidth = room < 30 ? 0 : room
    subviews[2].place(at: CGPoint(x: placeX, y: titleMid), anchor: .leading, proposal: ProposedViewSize(width: placeWidth, height: nil))
  }
}

extension AgendaWidgetData {
  static let sample = AgendaWidgetData(
    title: "Agenda",
    url: "/agenda",
    items: [
      Item(id: "1", title: "Standup", startsAt: Date().addingTimeInterval(1800), endsAt: Date().addingTimeInterval(2700), color: "#0150d5"),
      Item(id: "2", title: "Lunch", startsAt: Date().addingTimeInterval(9000), leaveAt: Date().addingTimeInterval(7800), location: "Cafe Rio", color: "#34c759"),
    ],
  )
}
