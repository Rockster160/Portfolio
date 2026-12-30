import AppIntents
import SwiftUI
import WidgetKit

/// What's under way right now with a known end, the way the battery widget lists devices: the
/// print on the 3D printer, any archetype timer switched to show its progress (a nap counting
/// down to waking up), and bars spells put up with `Progress.set`. Each row is its icon and how
/// far along it is, its name, then a bar. "Show" narrows it to some of those.
///
/// The server says when each one began and ends, and the timeline redraws the rows each minute
/// from that, so it counts down without asking again. A push reloads it when something starts
/// or finishes.
struct ProgressWidgetData: Codable, Equatable {
  struct Item: Codable, Equatable, Identifiable {
    var id: String { key }
    var key: String
    var title: String
    var icon: String?
    var color: String?
    var startsAt: Date
    var endsAt: Date

    func fraction(at date: Date) -> Double {
      let length = endsAt.timeIntervalSince(startsAt)
      guard length > 0 else { return 1 }
      return min(max(date.timeIntervalSince(startsAt) / length, 0), 1)
    }

    func percent(at date: Date) -> String { "\(Int((fraction(at: date) * 100).rounded(.down)))%" }

    /// The time left in the short duration format. Past the end it's how far over: whatever it
    /// was waiting on hasn't reported back yet, so it stays until it does.
    func left(at date: Date) -> String {
      let remaining = endsAt.timeIntervalSince(date)
      if remaining > 0 { return WatchTimers.short(max(remaining, 60)) }
      let over = (-remaining / 60).rounded(.down) * 60
      return over < 60 ? "now" : "+\(WatchTimers.short(over))"
    }

    /// Each moment the row reads differently: every whole minute before and after the end.
    func changes(from start: Date, until limit: Date) -> [Date] {
      let first = (start.timeIntervalSince(endsAt) / 60).rounded(.up)
      let last = (limit.timeIntervalSince(endsAt) / 60).rounded(.down)
      guard first <= last else { return [] }
      return stride(from: first, through: last, by: 1).map { endsAt.addingTimeInterval($0 * 60) }
    }
  }

  var items: [Item]
}

struct ProgressWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Progress"
  static let description = IntentDescription("A print, timers set to show progress, and bars from spells, counting down.")

  @Parameter(title: "Show", description: "Leave empty to show everything.") var only: [ProgressSourceEntity]?
}

struct ProgressEntry: TimelineEntry {
  var date: Date
  var data: ProgressWidgetData?
  var stale: Bool
  var signedIn: Bool
}

struct ProgressProvider: AppIntentTimelineProvider {
  /// WidgetKit keeps a timeline's entries cheaply, but an hour of minutes is plenty: the reload
  /// after it, or a push, brings the next stretch.
  static let horizon: TimeInterval = 60 * 60

  func placeholder(in context: Context) -> ProgressEntry {
    ProgressEntry(date: Date(), data: .sample, stale: false, signedIn: true)
  }

  func snapshot(for configuration: ProgressWidgetIntent, in context: Context) async -> ProgressEntry {
    if context.isPreview { return placeholder(in: context) }
    return await entry(configuration)
  }

  func timeline(for configuration: ProgressWidgetIntent, in context: Context) async -> Timeline<ProgressEntry> {
    let first = await entry(configuration)
    let limit = first.date.addingTimeInterval(Self.horizon)
    let items = first.data?.items ?? []
    let moments = Set(items.flatMap { $0.changes(from: first.date, until: limit) }).sorted()
    let entries = [first] + moments.filter { $0 > first.date }.map { ProgressEntry(date: $0, data: first.data, stale: first.stale, signedIn: first.signedIn) }
    return Timeline(entries: entries, policy: .after(Self.refresh(items, from: first.date, until: limit)))
  }

  /// The push is what brings news, but when one never comes the row would sit past its end for
  /// the whole horizon. Whatever it waited on usually reports back around then (a print finishes,
  /// the next one starts), so it asks again a minute after the soonest end, then every few
  /// minutes while something is overdue.
  static func refresh(_ items: [ProgressWidgetData.Item], from now: Date, until limit: Date) -> Date {
    if items.isEmpty { return WidgetFetch.nextRefresh(minutes: 30) }
    if items.contains(where: { $0.endsAt <= now }) { return now.addingTimeInterval(overdueCheck) }
    let soonest = items.map(\.endsAt).min() ?? limit
    return min(soonest.addingTimeInterval(60), limit)
  }

  /// How often a row past its end asks again. WidgetKit allows a few dozen reloads a day.
  static let overdueCheck: TimeInterval = 5 * 60

  private func entry(_ configuration: ProgressWidgetIntent) async -> ProgressEntry {
    guard Session.isSignedIn else { return ProgressEntry(date: Date(), data: nil, stale: false, signedIn: false) }
    let only = (configuration.only ?? []).map(\.id).sorted().joined(separator: ",")
    let (data, stale) = await WidgetFetch.load(
      "api/ios/widgets/progress",
      query: ["only": only.isEmpty ? nil : only],
      cacheKey: only.isEmpty ? "progress" : "progress-\(only.replacingOccurrences(of: ":", with: "_"))",
      as: ProgressWidgetData.self
    )
    return ProgressEntry(date: Date(), data: data, stale: stale, signedIn: true)
  }
}

struct ProgressWidgetView: View {
  var entry: ProgressEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme

  private var theme: WidgetTheme { WidgetTheme.current(scheme) }
  private var items: [ProgressWidgetData.Item] { entry.data?.items ?? [] }

  var body: some View {
    Group {
      if !entry.signedIn {
        SignedOutView()
      } else if let item = items.first {
        content(first: item)
      } else if family.isLockScreen(.inline) {
        Text(emptyNote)
      } else {
        WidgetNote(text: emptyNote)
      }
    }
    .foregroundStyle(theme.site.text)
    .widgetBackground()
  }

  /// With no answer from the server and nothing saved from an earlier one, "nothing in progress"
  /// would be a guess, so it says it couldn't look instead.
  private var emptyNote: String {
    entry.data == nil && entry.stale ? "Couldn't reach \(AppIdentity.name)" : "Nothing in progress"
  }

  private func tint(_ item: ProgressWidgetData.Item) -> Color { Color(css: item.color) ?? theme.accent }

  /// Just the hour and minute ("10:28"): beside a countdown, AM or PM is never in doubt.
  private func clock(_ date: Date) -> String {
    date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
  }

  @ViewBuilder
  private func content(first: ProgressWidgetData.Item) -> some View {
    let date = entry.date
    switch family {
    case _ where family.isLockScreen(.inline):
      Label("\(first.title) \(first.left(at: date))", systemImage: "hourglass")
    case _ where family.isLockScreen(.circular):
      Gauge(value: first.fraction(at: date)) {
        FamiliarIcon(name: first.icon, size: 10)
      } currentValueLabel: {
        Text(first.left(at: date)).minimumScaleFactor(0.5)
      }
      .gaugeStyle(.accessoryCircularCapacity)
    case _ where family.isLockScreen(.rectangular):
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          FamiliarIcon(name: first.icon, size: 12)
          Text(first.title).font(SiteFont.arial(13, bold: true)).lineLimit(1).widgetAccentable()
        }
        HStack(alignment: .firstTextBaseline) {
          Text("\(first.percent(at: date))  \(first.left(at: date))").font(SiteFont.arial(15, bold: true))
          Spacer(minLength: 4)
          Text(clock(first.endsAt)).font(SiteFont.arial(11)).opacity(0.7)
        }
        ProgressView(value: first.fraction(at: date))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .systemMedium:
      let shown = Array(items.prefix(4))
      Grid(horizontalSpacing: 14, verticalSpacing: 10) {
        ForEach(Array(stride(from: 0, to: shown.count, by: 2)), id: \.self) { index in
          GridRow {
            row(shown[index])
            if index + 1 < shown.count { row(shown[index + 1]) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
          }
        }
      }
      .frame(maxHeight: .infinity, alignment: shown.count > 2 ? .center : .top)
    default:
      VStack(alignment: .leading, spacing: family == .systemSmall ? 8 : 14) {
        ForEach(items.prefix(family == .systemSmall ? 2 : 6)) { item in row(item) }
        Spacer(minLength: 0)
      }
    }
  }

  private func row(_ item: ProgressWidgetData.Item) -> some View {
    let date = entry.date
    return VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        FamiliarIcon(name: item.icon, size: 13, color: tint(item))
        Text(item.percent(at: date)).font(SiteFont.arial(17, bold: true))
        Spacer(minLength: 4)
        Text(item.left(at: date)).font(SiteFont.arial(12)).foregroundStyle(theme.muted)
      }
      Text(item.title).font(SiteFont.arial(13)).lineLimit(1)
      WidgetProgressBar(value: item.fraction(at: date), color: tint(item), height: 7)
      HStack {
        Text(clock(item.startsAt))
        Spacer(minLength: 4)
        Text(clock(item.endsAt))
      }
      .font(SiteFont.arial(9))
      .foregroundStyle(theme.muted.opacity(0.8))
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct ProgressWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "FamiliarProgress", intent: ProgressWidgetIntent.self, provider: ProgressProvider()) { entry in
      ProgressWidgetView(entry: entry)
    }
    .configurationDisplayName("Progress")
    .description("A print, timers set to show progress, and bars from spells, counting down.")
    .supportedFamilies(WidgetFamily.offered([.systemSmall, .systemMedium, .systemLarge], lockScreen: [.circular, .rectangular, .inline]))
    .reloadsOnPush()
  }
}

extension ProgressWidgetData {
  static var sample: ProgressWidgetData {
    let now = Date()
    return ProgressWidgetData(items: [
      Item(key: "print", title: "panel-fit", icon: "sf:printer.fill", startsAt: now.addingTimeInterval(-1100), endsAt: now.addingTimeInterval(1360)),
      Item(key: "nap", title: "Pup napping", icon: "sf:hourglass", color: "#818cf8", startsAt: now.addingTimeInterval(-2400), endsAt: now.addingTimeInterval(4800)),
    ])
  }
}
