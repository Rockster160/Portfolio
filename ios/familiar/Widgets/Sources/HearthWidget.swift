import AppIntents
import SwiftUI
import WidgetKit

struct HearthWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Hearth Pet"
  static let description = IntentDescription("A hearth's pet, wearing its current face, and what it's thinking about.")

  @Parameter(title: "Hearth") var hearth: HearthEntity?
  @Parameter(title: "Show what it's thinking", default: true) var showThinking: Bool
  @Parameter(title: "Tint the background with the pet's color", default: true) var tinted: Bool
}

struct HearthEntry: TimelineEntry {
  var date: Date
  var data: HearthWidgetData?
  var stale: Bool
  var configuration: HearthWidgetIntent
  var signedIn: Bool
}

struct HearthProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> HearthEntry {
    HearthEntry(date: Date(), data: .sample, stale: false, configuration: HearthWidgetIntent(), signedIn: true)
  }

  func snapshot(for configuration: HearthWidgetIntent, in context: Context) async -> HearthEntry {
    if context.isPreview { return placeholder(in: context) }
    return await entry(configuration)
  }

  func timeline(for configuration: HearthWidgetIntent, in context: Context) async -> Timeline<HearthEntry> {
    Timeline(entries: [await entry(configuration)], policy: .after(WidgetFetch.nextRefresh(minutes: 20)))
  }

  private func entry(_ configuration: HearthWidgetIntent) async -> HearthEntry {
    guard Session.isSignedIn else {
      return HearthEntry(date: Date(), data: nil, stale: false, configuration: configuration, signedIn: false)
    }
    let id = configuration.hearth?.id ?? Catalog.cached.hearths.first?.id ?? ""
    let (data, stale) = await WidgetFetch.load("api/ios/widgets/hearth/\(id)", cacheKey: "hearth-\(id)", as: HearthWidgetData.self)
    await ImageCache.prefetch((data?.pets ?? []).flatMap { [$0.imageUrl, $0.thinkingIcon] })
    return HearthEntry(date: Date(), data: data, stale: stale, configuration: configuration, signedIn: true)
  }
}

struct HearthWidgetView: View {
  var entry: HearthEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let pet = entry.data?.pets.first
    Group {
      if !entry.signedIn {
        SignedOutView()
      } else if let data = entry.data, !data.pets.isEmpty {
        content(data)
      } else {
        WidgetNote(text: "Pick a hearth")
      }
    }
    .widgetBackground(tint: entry.configuration.tinted ? Color(css: pet?.color)?.opacity(0.35) : nil)
    .widgetURL(DeepLink.web(entry.data?.url ?? "/familiar/hearth"))
  }

  @ViewBuilder
  private func content(_ data: HearthWidgetData) -> some View {
    switch family {
    case _ where family.isLockScreen(.circular):
      face(data.pets[0])
    case _ where family.isLockScreen(.rectangular):
      HStack(spacing: 6) {
        face(data.pets[0]).frame(width: 44)
        VStack(alignment: .leading) {
          Text(data.pets[0].name).font(SiteFont.arial(15, bold: true))
          if let thinking = data.pets[0].thinking { Text(thinking).font(SiteFont.arial(12)).lineLimit(2) }
        }
      }
    case _ where family.isLockScreen(.inline):
      Text("\(data.pets[0].name): \(data.pets[0].thinking ?? data.pets[0].mood ?? "")")
    case .systemSmall:
      VStack(spacing: 0) {
        petArt(data.pets[0])
        PetBanner(name: data.pets[0].name, color: Color(css: data.pets[0].color), edgeToEdge: true)
      }
    default:
      HStack(spacing: 8) {
        ForEach(data.pets.prefix(family == .systemMedium ? 2 : 4)) { pet in
          Link(destination: DeepLink.web(pet.url ?? data.url ?? "/familiar/hearth")) {
            VStack(spacing: 0) {
              petArt(pet)
              PetBanner(name: pet.name, color: Color(css: pet.color), edgeToEdge: false)
            }
          }
        }
      }
    }
  }

  /// The pet as big as the space allows, what it's thinking over it.
  private func petArt(_ pet: HearthWidgetData.Pet) -> some View {
    VStack(spacing: 2) {
      if entry.configuration.showThinking, let thinking = pet.thinking, !thinking.isEmpty {
        ThoughtBubble(text: thinking, icon: pet.thinkingIcon, color: Color(css: pet.color))
      }
      face(pet).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The pet's picture for its current face. With none, as in the widget gallery's preview, the
  /// bundled picture of Byte stands in.
  @ViewBuilder
  private func face(_ pet: HearthWidgetData.Pet) -> some View {
    if let url = pet.imageUrl {
      RemoteImage(urlString: url)
    } else if let preview = PlatformImage(named: "pet-preview") {
      Image(platformImage: preview).resizable().scaledToFit()
    }
  }
}

/// The pet's name on a band of its color across the bottom: the widget's whole width in a small
/// widget, the pet's own column when several share one.
struct PetBanner: View {
  var name: String
  var color: Color?
  var edgeToEdge: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetContentMargins) private var margins

  var body: some View {
    let band = color ?? WidgetTheme.current(scheme).site.cardTitle
    let label = Text(name)
      .font(SiteFont.arial(12, bold: true))
      .foregroundStyle(band.contrastingText)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 4)
    if edgeToEdge {
      label
        .background {
          band.padding(EdgeInsets(top: 0, leading: -margins.leading, bottom: -margins.bottom, trailing: -margins.trailing))
        }
        .padding(.bottom, -margins.bottom)
    } else {
      label.background(band, in: RoundedRectangle(cornerRadius: 6))
    }
  }
}

/// The hearth's `.familiar-hearth-dream` in pages/familiar.scss: a white cloud outlined in the pet's color,
/// with the thought in bold dark text.
struct ThoughtBubble: View {
  var text: String
  var icon: String?
  var color: Color?

  /// `--bs-them-bg`, the dream's text color.
  private static let ink = Color(css: "#2A3B5F") ?? .black
  /// `--bs-accent`, the outline when the pet has no color of its own.
  private static let line = Color(css: "#3FA0FF") ?? .blue

  var body: some View {
    HStack(spacing: 4) {
      if let icon { FamiliarIcon(name: icon, size: 11, color: ThoughtBubble.ink) }
      Text(text)
        .font(SiteFont.arial(11, bold: true))
        .foregroundStyle(ThoughtBubble.ink)
        .lineLimit(2)
        .minimumScaleFactor(0.7)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Capsule().fill(.white))
    .overlay(Capsule().strokeBorder(color ?? ThoughtBubble.line, lineWidth: 2))
  }
}

struct HearthWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "FamiliarHearth", intent: HearthWidgetIntent.self, provider: HearthProvider()) { entry in
      HearthWidgetView(entry: entry)
    }
    .configurationDisplayName("Hearth Pet")
    .description("The pet on a hearth, its face, and what it's thinking about.")
    .supportedFamilies(WidgetFamily.offered([.systemSmall, .systemMedium, .systemLarge], lockScreen: [.circular, .rectangular, .inline]))
    .reloadsOnPush()
  }
}

extension HearthWidgetData {
  static let sample = HearthWidgetData(
    id: "0",
    name: "Hearth",
    url: "/familiar/hearth",
    pets: [Pet(id: "byte", name: "Byte", mood: "content", thinking: "Laundry's done!", color: "#0E1930")],
  )
}
