import SwiftUI
import WidgetKit

@main
struct BuddyWatchWidgets: WidgetBundle {
  var body: some Widget {
    HotLinksComplication()
  }
}

/// The watch face button that opens Buddy's hot links.
struct HotLinksComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "BuddyHotLinks", provider: HotLinksComplicationProvider()) { _ in
      HotLinksComplicationView()
    }
    .configurationDisplayName("Hot Links")
    .description("Opens your hot links.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
  }
}

struct HotLinksComplicationEntry: TimelineEntry {
  var date: Date
}

/// It never changes, so one entry serves forever.
struct HotLinksComplicationProvider: TimelineProvider {
  func placeholder(in context: Context) -> HotLinksComplicationEntry {
    HotLinksComplicationEntry(date: Date())
  }

  func getSnapshot(in context: Context, completion: @escaping (HotLinksComplicationEntry) -> Void) {
    completion(HotLinksComplicationEntry(date: Date()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<HotLinksComplicationEntry>) -> Void) {
    completion(Timeline(entries: [HotLinksComplicationEntry(date: Date())], policy: .never))
  }
}

struct HotLinksComplicationView: View {
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      switch family {
      case .accessoryInline:
        Label("Hot Links", systemImage: "bolt.fill")
      case .accessoryCorner:
        Image(systemName: "bolt.fill")
          .font(.title2)
          .widgetLabel("Buddy")
      case .accessoryRectangular:
        Label("Hot Links", systemImage: "bolt.fill")
          .font(.headline)
      default:
        ZStack {
          AccessoryWidgetBackground()
          Image(systemName: "bolt.fill")
            .font(.title3)
        }
      }
    }
    .containerBackground(for: .widget) { Color.clear }
  }
}
