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
    AppIntentConfiguration(kind: "FamiliarHotLinks", intent: HotLinksComplicationIntent.self, provider: HotLinksComplicationProvider()) { entry in
      HotLinksComplicationView(folder: entry.folder)
    }
    .configurationDisplayName("Hot Links")
    .description("Opens your hot links, or one folder of them.")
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
}

/// Nothing on it changes until the folders do, and the watch app reloads it then. It still asks to
/// be redrawn now and then, only to look at the battery: the app can't hear the watch go on the
/// charger, and the face's redraws come out of a different budget than the app's wakes.
struct HotLinksComplicationProvider: AppIntentTimelineProvider {
  private static let batteryCheck: TimeInterval = 15 * 60

  func placeholder(in context: Context) -> HotLinksComplicationEntry {
    HotLinksComplicationEntry(date: Date())
  }

  func snapshot(for configuration: HotLinksComplicationIntent, in context: Context) async -> HotLinksComplicationEntry {
    entry(configuration)
  }

  func timeline(for configuration: HotLinksComplicationIntent, in context: Context) async -> Timeline<HotLinksComplicationEntry> {
    await sendPlugChange()
    return Timeline(entries: [entry(configuration)], policy: .after(Date(timeIntervalSinceNow: Self.batteryCheck)))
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

  private func entry(_ configuration: HotLinksComplicationIntent) -> HotLinksComplicationEntry {
    let id = configuration.folder?.id
    return HotLinksComplicationEntry(date: Date(), folder: WatchFolder.all.first { $0.id == id })
  }
}

/// The hot links as the Familiar logo; a folder as its own icon, named.
struct HotLinksComplicationView: View {
  var folder: WatchFolder?
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if let folder {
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
