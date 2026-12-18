import AppIntents
import SwiftUI
import WidgetKit

/// A grid of spell buttons, the same as the big buttons on lists and hearths: a press casts the
/// spell, and each button wears its spell's last monitor frame (icon, text, color), so its state
/// shows the way a HASS entity button's does.
struct ButtonsWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Spell Buttons"
  static let description = IntentDescription("Spell buttons that show their spell's state and cast it when pressed.")

  @Parameter(title: "Spells") var spells: [SpellEntity]?
  @Parameter(title: "Title") var title: String?
}

struct ButtonsEntry: TimelineEntry {
  struct Item: Identifiable {
    var id: String
    var label: String?
    var style: Styled?
    var on: Bool?
    var action: ButtonAction?
  }

  var date: Date
  var title: String?
  var items: [Item]
  var stale: Bool
  var signedIn: Bool
  var showTitle: Bool
}

struct ButtonsProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> ButtonsEntry {
    ButtonsEntry(
      date: Date(),
      title: "Home",
      items: [
        .init(id: "1", label: "Garage", style: Styled(icon: "sf:door.garage.closed", background: "#34c759"), on: true),
        .init(id: "2", label: "Lights", style: Styled(icon: "sf:lightbulb.fill", background: "#ffcc00"), on: true),
        .init(id: "3", label: "Lock", style: Styled(icon: "sf:lock.fill", background: "#0150d5")),
        .init(id: "4", label: "Car", style: Styled(icon: "sf:car.fill", background: "#ff3b30")),
      ],
      stale: false,
      signedIn: true,
      showTitle: true,
    )
  }

  func snapshot(for configuration: ButtonsWidgetIntent, in context: Context) async -> ButtonsEntry {
    if context.isPreview { return placeholder(in: context) }
    return await entry(configuration)
  }

  func timeline(for configuration: ButtonsWidgetIntent, in context: Context) async -> Timeline<ButtonsEntry> {
    Timeline(entries: [await entry(configuration)], policy: .after(WidgetFetch.nextRefresh()))
  }

  private func entry(_ configuration: ButtonsWidgetIntent) async -> ButtonsEntry {
    let signedIn = Session.isSignedIn
    var entry = ButtonsEntry(date: Date(), title: nil, items: [], stale: false, signedIn: signedIn, showTitle: configuration.title != nil)
    guard signedIn else { return entry }
    let ids = (configuration.spells ?? []).map(\.id).joined(separator: ",")
    let (data, stale) = await WidgetFetch.load(
      "api/ios/widgets/buttons",
      query: ["spells": ids],
      cacheKey: "buttons-\(ids)",
      as: SpellButtonsData.self,
    )
    entry.title = configuration.title
    entry.stale = stale
    entry.items = (data?.buttons ?? []).map { .init(id: $0.id, label: $0.name, style: $0.style, on: $0.on, action: $0.action) }
    await ImageCache.prefetch(entry.items.map(\.style?.image))
    return entry
  }
}

struct ButtonsWidgetView: View {
  var entry: ButtonsEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if !entry.signedIn {
        SignedOutView()
      } else if entry.items.isEmpty {
        WidgetNote(text: "Pick spells in Edit Widget")
      } else if family.isLockScreen(.circular), let first = entry.items.first {
        ActionButton(action: first.action, source: "widget_buttons") {
          ZStack {
            AccessoryWidgetBackground()
            FamiliarIcon(name: first.style?.icon, fallbackText: first.label, size: 22)
          }
        }
      } else {
        let titled = entry.showTitle && entry.title != nil && !family.isLockScreen(.rectangular)
        let grid = family.circleGrid(titled: titled)
        let items = Array(entry.items.prefix(grid.columns * grid.rows))
        VStack(spacing: 4) {
          if titled, let title = entry.title {
            WidgetHeader(title: title, icon: "ti-fa-th_large", stale: entry.stale)
          }
          WidgetCircleGrid(count: items.count, columns: grid.columns, rows: grid.rows) { index in
            let item = items[index]
            ActionButton(action: item.action, source: "widget_buttons") {
              WidgetCircleButton(
                label: item.label,
                style: item.style,
                on: item.on,
                size: family.isLockScreen(.rectangular) ? 34 : WidgetCircleButton.size,
                showsLabel: !family.isLockScreen(.rectangular),
              )
            }
          }
        }
      }
    }
    .widgetBackground()
  }
}

struct ButtonsWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "FamiliarButtons", intent: ButtonsWidgetIntent.self, provider: ButtonsProvider()) { entry in
      ButtonsWidgetView(entry: entry)
    }
    .configurationDisplayName("Spell Buttons")
    .description("Spell buttons; each shows its spell's state and casts it when pressed.")
    .supportedFamilies(WidgetFamily.offered([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge], lockScreen: [.circular, .rectangular]))
    .reloadsOnPush()
  }
}
