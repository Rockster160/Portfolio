import AppIntents
import SwiftUI
import WidgetKit

@main
struct FamiliarWatchWidgets: WidgetBundle {
  var body: some Widget {
    HotLinksComplication()
  }
}

/// The watch face button that opens Familiar's hot links, or straight into one of its folders.
struct HotLinksComplication: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: WatchTimers.complicationKind, intent: HotLinksComplicationIntent.self, provider: HotLinksComplicationProvider()) { entry in
      HotLinksComplicationView(folder: entry.folder, timer: entry.timer, others: entry.others, date: entry.date)
    }
    .configurationDisplayName("Hot Links")
    .description("Opens your hot links, or one folder of them, and counts down a running timer.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
  }
}

struct WatchFolderEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Folder"
  static let defaultQuery = WatchFolderQuery()
  var id: String
  var title: String
  var icon: String
  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", image: .init(systemName: icon))
  }

  init(_ folder: WatchFolder) {
    id = folder.id
    title = folder.title
    icon = folder.icon
  }
}

struct WatchFolderQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [WatchFolderEntity] {
    WatchFolder.all.filter { identifiers.contains($0.id) }.map(WatchFolderEntity.init)
  }

  func suggestedEntities() async throws -> [WatchFolderEntity] {
    WatchFolder.all.map(WatchFolderEntity.init)
  }
}

struct HotLinksComplicationIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Hot Links"

  @Parameter(title: "Folder") var folder: WatchFolderEntity?

  init() {}

  init(folder: WatchFolder) {
    self.folder = WatchFolderEntity(folder)
  }
}

struct HotLinksComplicationEntry: TimelineEntry {
  var date: Date
  /// Nil opens the top of the hot links, as does a folder removed since it was picked.
  var folder: WatchFolder?
  /// The running timer that ends soonest, which the complication counts down in place of its
  /// usual look until it ends.
  var timer: TimerData?
  /// How many more timers are running behind it.
  var others = 0
}

/// It changes when the folders do, which the watch app reloads it for, and while a timer runs,
/// which the phone's copy of the timers reloads it for. A running timer's countdown is laid out
/// ahead as one entry for each time its short reading changes. It still asks to be redrawn now and
/// then, to look at the battery and the server's timers: the app can't hear the watch go on the
/// charger, the phone can't always wake to pass a timer on, and the face's redraws come out of a
/// different budget than the app's wakes.
struct HotLinksComplicationProvider: AppIntentTimelineProvider {
  private static let batteryCheck: TimeInterval = 15 * 60
  /// Enough for a few hours of minutes; the redraw every quarter hour lays out the rest.
  private static let entryLimit = 240

  func placeholder(in context: Context) -> HotLinksComplicationEntry {
    HotLinksComplicationEntry(date: Date())
  }

  func snapshot(for configuration: HotLinksComplicationIntent, in context: Context) async -> HotLinksComplicationEntry {
    entry(configuration)
  }

  func timeline(for configuration: HotLinksComplicationIntent, in context: Context) async -> Timeline<HotLinksComplicationEntry> {
    await sendPlugChange()
    await fetchTimers()
    let now = Date()
    let timers = WatchTimers.all
    var moments: Set<Date> = [now]
    for timer in WatchTimers.running(timers, at: now) {
      moments.formUnion(WatchTimers.changes(of: timer, from: now))
    }
    let entries = moments.sorted().prefix(Self.entryLimit).map { moment in
      entry(configuration, at: moment, timers: timers)
    }
    return Timeline(entries: Array(entries), policy: .after(now.addingTimeInterval(Self.batteryCheck)))
  }

  /// Takes the server's timers as well as the phone's, briefly, so a timer whose news the phone
  /// never woke for still reaches the face. A failure keeps the copy already here.
  private func fetchTimers() async {
    guard let request = try? APIClient.shared.request("GET", "api/ios/timers", timeout: 5),
          let data = try? await APIClient.shared.send(request),
          let timers = try? APIClient.shared.decode([TimerData].self, data) else { return }
    WatchTimers.all = WatchTimers.kept(timers)
  }

  /// Sends the reading itself, since nothing else is awake to. One that doesn't go stays queued
  /// for the app's next send.
  private func sendPlugChange() async {
    guard let item = await MainActor.run(body: { WatchBattery.reportPlugChange() }) else { return }
    guard let reply = try? await Outbox.send(item), reply.status != "failed" else { return }
    Outbox.remove(item.id)
  }

  /// The watch face lists these to pick from: one for the hot links and one for each folder.
  func recommendations() -> [AppIntentRecommendation<HotLinksComplicationIntent>] {
    [AppIntentRecommendation(intent: HotLinksComplicationIntent(), description: "Hot Links")]
      + WatchFolder.all.map { folder in
        AppIntentRecommendation(intent: HotLinksComplicationIntent(folder: folder), description: Text(folder.title))
      }
  }

  private func entry(
    _ configuration: HotLinksComplicationIntent,
    at date: Date = Date(),
    timers: [TimerData] = WatchTimers.all,
  ) -> HotLinksComplicationEntry {
    let id = configuration.folder?.id
    let running = WatchTimers.running(timers, at: date)
    return HotLinksComplicationEntry(
      date: date,
      folder: WatchFolder.all.first { $0.id == id },
      timer: running.first,
      others: max(running.count - 1, 0),
    )
  }
}

/// The hot links as the Familiar logo; a folder as its own icon, named; and while a timer runs,
/// its countdown instead. A tap opens the hot links or the folder either way.
struct HotLinksComplicationView: View {
  var folder: WatchFolder?
  var timer: TimerData?
  var others = 0
  /// The moment the entry is drawn for, which the time left is counted from.
  var date = Date()
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if let timer, let end = timer.endsAt {
        timerView(timer, end: end)
      } else if let folder {
        folderView(folder)
      } else {
        logoView
      }
    }
    .widgetURL(WatchFolder.url(folder))
    .containerBackground(for: .widget) { Color.clear }
  }

  /// The picture is kept at 80px: the watch face draws nothing at all for an image bigger than the
  /// slot allows (about 89px across for a circle), so it can't be a full-size copy.
  private var logo: some View {
    Image("FamiliarLogo")
      .resizable()
      // A tinted face draws a picture as a solid silhouette of its outline, and watchOS ignores
      // `.fullColor`. This keeps its shading and tints it the face's color, as the face does the
      // other complications (`.desaturated` leaves it grey); a full-color face still shows it in
      // color.
      .widgetAccentedRenderingMode(.accentedDesaturated)
      .scaledToFit()
  }

  @ViewBuilder
  private var logoView: some View {
    switch family {
    case .accessoryInline:
      Text("Familiar")
    case .accessoryRectangular:
      HStack(spacing: 6) {
        logo.frame(width: 36, height: 36)
        Text("Hot Links").font(.headline)
        Spacer(minLength: 0)
      }
    case .accessoryCircular:
      logo.padding(4)
    default:
      logo
    }
  }

  /// The countdown in the short duration format, with a ring or bar of the time left that the
  /// face tints like its other gauges.
  @ViewBuilder
  private func timerView(_ timer: TimerData, end: Date) -> some View {
    let remaining = end.timeIntervalSince(date)
    let left = WatchTimers.short(remaining)
    let length = timer.startedAt.map { end.timeIntervalSince($0) } ?? remaining
    let fraction = length > 0 ? min(max(remaining / length, 0), 1) : 1
    let more = others > 0 ? " +\(others)" : ""
    switch family {
    case .accessoryInline:
      Label("\(timer.name) \(left)\(more)", systemImage: "timer")
    case .accessoryCorner:
      Text(left)
        .font(.title3.monospacedDigit())
        .widgetLabel {
          Gauge(value: fraction) { Text(timer.name) }
        }
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 2) {
        Label(timer.name + more, systemImage: "timer")
          .font(.headline)
          .lineLimit(1)
        Text(left)
          .font(.title2.monospacedDigit())
          .widgetAccentable()
        ProgressView(value: fraction)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    default:
      Gauge(value: fraction) {
        Image(systemName: "timer")
      } currentValueLabel: {
        Text(left).monospacedDigit()
      }
      .gaugeStyle(.accessoryCircularCapacity)
    }
  }

  @ViewBuilder
  private func folderView(_ folder: WatchFolder) -> some View {
    switch family {
    case .accessoryInline:
      Label(folder.title, systemImage: folder.icon)
    case .accessoryCorner:
      Image(systemName: folder.icon)
        .font(.title2)
        .widgetLabel(folder.title)
    case .accessoryRectangular:
      Label(folder.title, systemImage: folder.icon)
        .font(.headline)
    default:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: folder.icon)
          .font(.title3)
      }
    }
  }
}
