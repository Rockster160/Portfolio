#if os(iOS)
import ActivityKit
#endif
import Foundation

struct SignInReply: Decodable {
  var token: String
  var device: DeviceInfo
  var user: UserInfo
  var primaryConversationId: Int?
}

struct DeviceInfo: Codable, Equatable {
  var id: Int
  var name: String
}

struct UserInfo: Codable, Equatable {
  var id: Int
  var username: String
}

/// What pickers offer: everything a hot link, widget or intent can point at.
struct Catalog: Codable, Equatable {
  struct Item: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    var subtitle: String?
    var icon: String?
    var color: String?
  }

  var lists: [Item] = []
  var spells: [Item] = []
  var rituals: [Item] = []
  var hearths: [Item] = []
  var panels: [Item] = []
  /// What the Progress widget can be set to show: the printer, each tracked thing with a timer set
  /// to show progress, and each bar a spell has put up. Optional so a catalog cached before it
  /// existed still reads.
  var progressSources: [Item]?
  var agendas: [Item] = []
  var conversations: [Item] = []
  var places: [Place] = []
  var primaryConversationId: Int?
  var webPaths: [String: String] = [:]

  struct Place: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    var lat: Double
    var lng: Double
    var radius: Double?
  }

  static var cached: Catalog {
    get { SharedStore.load(Catalog.self, key: SharedStore.Key.catalog) ?? Catalog() }
    set { SharedStore.save(newValue, key: SharedStore.Key.catalog) }
  }

  @discardableResult
  static func refresh() async throws -> Catalog {
    try await CatalogFetch.shared.fetch()
  }
}

/// One fetch of the catalog at a time, and its answer for anyone else asking within a few seconds:
/// when Siri's phrases are refreshed, iOS asks every picker for its suggestions at once, which was
/// a dozen requests for the same list.
private actor CatalogFetch {
  static let shared = CatalogFetch()

  /// Long enough to cover one round of iOS asking, short enough that a change on the site shows
  /// up on the next look.
  private static let fresh: TimeInterval = 10

  private var running: Task<Catalog, Error>?
  private var last: (catalog: Catalog, at: Date)?

  func fetch() async throws -> Catalog {
    if let last, Date().timeIntervalSince(last.at) < Self.fresh { return last.catalog }
    if let running { return try await running.value }
    let task = Task { try await APIClient.shared.get("api/ios/catalog", as: Catalog.self) }
    running = task
    defer { running = nil }
    let catalog = try await task.value
    last = (catalog, Date())
    if catalog != Catalog.cached { Catalog.cached = catalog }
    return catalog
  }
}

// MARK: - Widget payloads

/// A colored, iconed thing the server styles: a list's big button, a panel button, a chip.
struct Styled: Codable, Equatable, Hashable {
  var icon: String?
  var color: String?
  var background: String?
  var image: String?
}

/// What a press does. One shape for hot links, widget buttons, panel buttons and notification
/// actions, so anything that can be pressed can do anything.
struct ButtonAction: Codable, Equatable, Hashable {
  enum Kind: String, Codable, CaseIterable, Identifiable {
    case open
    case command
    /// Logs an event, at the moment it's pressed, under its name (in `value`).
    case log
    /// Takes back the newest log of a name from the last few minutes: what holding a log on the
    /// watch does. No hot link is saved as one.
    case unlog
    case familiar
    case spell
    case ritual
    case invoke = "invocation"
    case checkIn = "check_in"
    case prompt
    /// Records on the watch, then sends what was said the way `.prompt` sends a typed answer.
    case voice
    case listToggle = "list_toggle"
    case url
    /// Opens a list of its own on the watch.
    case folder

    var id: String { rawValue }

    var title: String {
      switch self {
      case .open: return "Open a screen"
      case .command: return "Run a command"
      case .log: return "Log an event"
      case .unlog: return "Take back a log"
      case .familiar: return "Message Familiar"
      case .spell: return "Cast a spell"
      case .ritual: return "Run a ritual"
      case .invoke: return "Invoke a scope"
      case .checkIn: return "Open a check-in"
      case .prompt: return "Ask, then send"
      case .voice: return "Speak, then send"
      case .listToggle: return "Toggle a list item"
      case .url: return "Open a link"
      case .folder: return "Open a folder"
      }
    }

    /// Kinds that need nothing from the app being open.
    var runsInBackground: Bool {
      switch self {
      case .command, .log, .unlog, .familiar, .spell, .ritual, .invoke, .listToggle: return true
      default: return false
      }
    }

    /// Kinds the watch can carry out: it has no web view to open a page in.
    var runsOnWatch: Bool { runsInBackground || [.prompt, .voice, .folder].contains(self) }
  }

  var kind: Kind
  /// The command text, spell id, invoked scope, path, URL… depending on kind.
  var value: String?
  /// For `.prompt` and `.voice`: what the words are sent as (command, familiar, or a list's item, which
  /// names the list in `value`), and the question a prompt asks.
  var sendAs: Kind?
  var placeholder: String?
  /// Prefix glued in front of whatever's typed, e.g. "Take me to ".
  var prefix: String?
  /// For `.log`: the notes the event is logged with.
  var notes: String?
  var data: JSONValue?
  /// Wait for the reply and show it, instead of queueing quietly.
  var inline: Bool?
  /// For `.folder`: the hot links it opens, as ids, in order.
  var links: [String]?

  init(kind: Kind, value: String? = nil, sendAs: Kind? = nil, placeholder: String? = nil, prefix: String? = nil, notes: String? = nil, data: JSONValue? = nil, inline: Bool? = nil, links: [String]? = nil) {
    self.kind = kind
    self.value = value
    self.sendAs = sendAs
    self.placeholder = placeholder
    self.prefix = prefix
    self.notes = notes
    self.data = data
    self.inline = inline
    self.links = links
  }
}

struct ListWidgetData: Codable, Equatable {
  struct Item: Codable, Equatable, Identifiable {
    var id: Int
    var name: String
    var section: String?
    var checked: Bool?
    var important: Bool?
    var icon: String?
    var color: String?
  }

  struct Button: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var state: String?
    var on: Bool?
    var style: Styled?
    var action: ButtonAction?
  }

  var id: Int
  var name: String
  var url: String?
  var count: Int?
  var items: [Item]
  var buttons: [Button]?
}

struct SpellButtonsData: Codable, Equatable {
  var buttons: [ListWidgetData.Button]
}

struct AgendaWidgetData: Codable, Equatable {
  struct Item: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var startsAt: Date?
    var endsAt: Date?
    /// When to set off to get there on time, for an item with a drive to it.
    var leaveAt: Date?
    /// How they get there: car, bike or walk.
    var travelBy: String?
    var allDay: Bool?
    var location: String?
    var color: String?
    var icon: String?
    var calendar: String?
    var url: String?
  }

  var title: String?
  var url: String?
  var items: [Item]
}

struct HearthWidgetData: Codable, Equatable {
  struct Pet: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var mood: String?
    var expression: String?
    var imageUrl: String?
    var thinking: String?
    var thinkingIcon: String?
    var color: String?
    var url: String?
  }

  var id: String
  var name: String
  var url: String?
  var pets: [Pet]
}

/// A server-described widget. Arcana fills it in (`Widget.set`), so a panel can show anything a spell
/// can compute, and the app needs no update to show something new.
struct PanelData: Codable, Equatable {
  struct Row: Codable, Equatable, Identifiable {
    var id: String { (label ?? "") + (value ?? "") + (icon ?? "") }
    @Loose var label: String? = nil
    @Loose var value: String? = nil
    @Loose var detail: String? = nil
    var icon: String?
    var color: String?
    var progress: Double?
  }

  struct Button: Codable, Equatable, Identifiable {
    var id: String { (label ?? "") + (style?.icon ?? "") + (state ?? "") }
    @Loose var label: String? = nil
    @Loose var state: String? = nil
    var on: Bool?
    var style: Styled?
    /// Styles keyed by state value, picked by `state` — how a button turns green when the door is
    /// open without the spell having to restyle it.
    var styles: [String: Styled]?
    var action: ButtonAction?

    var resolvedStyle: Styled? {
      if let state, let match = styles?[state] { return match }
      if let on, let match = styles?[on ? "on" : "off"] { return match }
      return style
    }
  }

  /// A chart, in the keys a Quests monitor card reads too (support/panel_chart.js), so a spell
  /// draws the same chart in either place.
  struct Chart: Codable, Equatable {
    enum Kind: String, Codable { case line, bar, area, point, ring, gauge }
    struct Point: Codable, Equatable, Identifiable {
      var id: String { "\(series ?? "")-\(x)" }
      var x: String
      /// Nil where the value isn't known: a gap in its series.
      var y: Double?
      var series: String?

      init(x: String, y: Double?, series: String? = nil) {
        self.x = x
        self.y = y
        self.series = series
      }

      /// Arcana hands over whatever it computed: numbers as strings, dates as x values.
      init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        x = (try? container.decode(Loose.self, forKey: .x))?.wrappedValue ?? ""
        y = (try? container.decode(JSONValue.self, forKey: .y))?.double
        series = (try? container.decode(Loose.self, forKey: .series))?.wrappedValue
      }
    }

    /// A series drawn without its dots, or with a line `width` wide (0 for none): the edges of a
    /// shaded band.
    struct Style: Codable, Equatable {
      var dots: Bool?
      var width: Double?
    }

    /// Shading between two series, from `low` up to `high`.
    struct Area: Codable, Equatable {
      var low: String
      var high: String
      var color: String?
    }

    /// A level marked across the chart.
    struct Level: Codable, Equatable {
      var y: Double
      var color: String?
      var label: String?
    }

    var kind: Kind
    var points: [Point]
    var min: Double?
    var max: Double?
    var color: String?
    var unit: String?
    var colors: [String: String]? = nil
    var styles: [String: Style]? = nil
    var areas: [Area]? = nil
    var lines: [Level]? = nil
    /// The only x values named on the axis, and the name each one shows.
    var ticks: [String: String]? = nil
    var legend: Bool? = nil

    /// The last value given, which is what a gauge or ring shows.
    var lastValue: Double? { points.compactMap(\.y).last }
  }

  var key: String
  @Loose var title: String? = nil
  @Loose var subtitle: String? = nil
  var icon: String?
  var color: String?
  var background: String?
  @Loose var text: String? = nil
  @Loose var value: String? = nil
  var rows: [Row]?
  var buttons: [Button]?
  var chart: Chart?
  var imageUrl: String?
  var svg: String?
  /// The server's PNG render of `svg`, since widgets can't draw SVG.
  var svgImageUrl: String?
  var url: String?
  var action: ButtonAction?
  var updatedAt: Date?
  /// Seconds the widget may show this before asking again.
  var refreshAfter: Double?
}

struct TimerData: Codable, Equatable, Identifiable {
  var id: Int
  var name: String
  var kind: String?
  var icon: String?
  var color: String?
  var endsAt: Date?
  var startedAt: Date?
  var pausedRemaining: Double?
  var state: String
  /// The bundled sound it rings with (App/Resources/Sounds, without .caf), matching the page.
  var sound: String?
  var url: String?

  #if os(iOS)
  var alertSound: ActivityKit.AlertConfiguration.AlertSound {
    sound.map { .named("\($0).caf") } ?? .default
  }
  #endif
}

/// A key a spell got wrong is dropped on its own, so it never costs the panel its whole chart, and
/// a kind the app doesn't know draws as a line, as it does on a page.
extension PanelData.Chart {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let value = { (key: CodingKeys) in try? container.decode(JSONValue.self, forKey: key) }
    let strings = { (key: CodingKeys) in value(key)?.object?.compactMapValues(\.string) }
    kind = value(.kind)?.string.flatMap(Kind.init(rawValue:)) ?? .line
    points = (try? container.decode([Point].self, forKey: .points)) ?? []
    min = value(.min)?.double
    max = value(.max)?.double
    color = value(.color)?.string
    unit = value(.unit)?.string
    colors = strings(.colors)
    ticks = strings(.ticks)
    legend = value(.legend)?.bool
    styles = value(.styles)?.object?.compactMapValues { style in
      style.object.map { Style(dots: $0["dots"]?.bool, width: $0["width"]?.double) }
    }
    areas = value(.areas)?.array?.compactMap { area in
      guard let low = area["low"]?.string, let high = area["high"]?.string else { return nil }
      return Area(low: low, high: high, color: area["color"]?.string)
    }
    lines = value(.lines)?.array?.compactMap { line in
      guard let y = line["y"]?.double else { return nil }
      return Level(y: y, color: line["color"]?.string, label: line["label"]?.string)
    }
  }
}

/// A string field that also accepts a number or a boolean, for JSON a spell wrote, where `48`
/// and `"48"` mean the same thing. A missing key is nil rather than a decoding failure.
@propertyWrapper
struct Loose: Codable, Equatable, Hashable {
  var wrappedValue: String?

  init(wrappedValue: String?) {
    self.wrappedValue = wrappedValue
  }

  init(from decoder: Decoder) throws {
    wrappedValue = (try? decoder.singleValueContainer().decode(JSONValue.self))?.string
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(wrappedValue)
  }
}

extension KeyedDecodingContainer {
  func decode(_ type: Loose.Type, forKey key: Key) throws -> Loose {
    try decodeIfPresent(type, forKey: key) ?? Loose(wrappedValue: nil)
  }
}

/// A button kept on the site: the app icon's long-press menu, widgets, controls and the watch each
/// show their own pick of them.
struct HotLink: Codable, Equatable, Identifiable, Hashable {
  var id: String = UUID().uuidString
  var title: String
  var subtitle: String?
  /// An SF Symbol name: the icon wherever it's the only one, and everywhere `image` can't draw.
  var icon: String = "bolt.fill"
  /// Its own icon, as the site sent it for this place: an emoji, a site icon (`ti-…`) or an
  /// image's address.
  var image: String?
  /// The ring around its button in a widget, as a CSS hex color.
  var color: String?
  var action: ButtonAction
  /// What holding it does on the watch, when anything: picked apart from the tap, often to undo it.
  var hold: ButtonAction?
  /// On the watch a tap only says to hold it, and holding runs what a tap would.
  var holdToRun: Bool?

  /// What holding it on the watch runs: the tap's own action when it's held to run, else its
  /// hold, and a log with neither takes itself back.
  var held: ButtonAction? {
    if holdToRun == true { return pressed }
    if let hold { return hold }
    guard action.kind == .log, let name = action.value else { return nil }
    return ButtonAction(kind: .unlog, value: name, notes: action.notes)
  }

  /// The event a log link logs, as the watch and the server key its times: its name, and its notes
  /// on the next line when it has them, so a Drink noted "Sprite Zero" keeps its own time.
  var loggedKey: String? {
    guard action.kind == .log else { return nil }
    let parts = [action.value, action.notes].map { part in
      (part ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
    guard !parts[0].isEmpty else { return nil }
    return parts.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// What a press does, asking with the link's title when it doesn't set a question of its own.
  var pressed: ButtonAction {
    var pressed = action
    if pressed.kind == .prompt && (pressed.placeholder ?? "").isEmpty { pressed.placeholder = title }
    return pressed
  }

  static var all: [HotLink] {
    get { SharedStore.load([HotLink].self, key: SharedStore.Key.hotLinks) ?? [] }
    set { SharedStore.save(newValue, key: SharedStore.Key.hotLinks) }
  }

  /// Folders and voice links run only on the watch, so they're kept apart from the links the
  /// phone runs.
  static var watchOnly: [HotLink] {
    get { SharedStore.load([HotLink].self, key: SharedStore.Key.hotLinkFolders) ?? [] }
    set { SharedStore.save(newValue, key: SharedStore.Key.hotLinkFolders) }
  }

  /// Which links each place shows, in order, as picked on the site.
  struct Places: Codable, Equatable {
    var phoneMenu: [String] = []
    var watch: [String] = []
  }

  static var places: Places {
    get { SharedStore.load(Places.self, key: SharedStore.Key.hotLinkPlaces) ?? Places() }
    set { SharedStore.save(newValue, key: SharedStore.Key.hotLinkPlaces) }
  }

  static func links(_ ids: [String]) -> [HotLink] {
    let links = all
    return ids.compactMap { id in links.first { $0.id == id } }
  }
}

extension HotLink {
  /// Its own icon when it's a picture, by an address the watch and widgets can fetch.
  var imageURL: URL? {
    guard let image, image.hasPrefix("http") || image.hasPrefix("/") || image.hasPrefix("data:image")
    else { return nil }
    return URL(string: image, relativeTo: AppIdentity.serverURL)?.absoluteURL
  }

  /// Its own icon when it's an emoji, drawn as text.
  var emoji: String? {
    guard let image, !image.isEmpty, imageURL == nil, !image.hasPrefix("ti-") else { return nil }
    return image
  }
}

extension HotLink.Places {
  /// What each place shows before any were picked on the site: the first links that run there,
  /// as many as it holds.
  init(links: [HotLink]) {
    phoneMenu = links.prefix(4).map(\.id)
    watch = links.filter(\.action.kind.runsOnWatch).prefix(20).map(\.id)
  }
}
