import AppIntents
import SwiftUI
import WidgetKit

@main
struct BuddyWatchWidgets: WidgetBundle {
  var body: some Widget {
    HotLinksComplication()
  }
}

/// The watch face button that opens Buddy's hot links, or straight into one of its folders.
struct HotLinksComplication: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "BuddyHotLinks", intent: HotLinksComplicationIntent.self, provider: HotLinksComplicationProvider()) { entry in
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

/// Nothing on it changes until the folders do, and the watch app reloads it then.
struct HotLinksComplicationProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> HotLinksComplicationEntry {
    HotLinksComplicationEntry(date: Date())
  }

  func snapshot(for configuration: HotLinksComplicationIntent, in context: Context) async -> HotLinksComplicationEntry {
    entry(configuration)
  }

  func timeline(for configuration: HotLinksComplicationIntent, in context: Context) async -> Timeline<HotLinksComplicationEntry> {
    Timeline(entries: [entry(configuration)], policy: .never)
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

/// The hot links as the Buddy logo in full color; a folder as its own icon, named.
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

  private var logo: some View {
    Image("BuddyLogo")
      .resizable()
      .widgetAccentedRenderingMode(.fullColor)
      .scaledToFit()
  }

  @ViewBuilder
  private var logoView: some View {
    switch family {
    case .accessoryInline:
      Text("Buddy")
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
