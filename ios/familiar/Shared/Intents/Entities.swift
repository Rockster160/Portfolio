import AppIntents
import Foundation

/// Pickers read the cached catalog first so a widget's edit sheet opens instantly and offline,
/// and refresh it when they can.
func freshCatalog() async -> Catalog {
  if let fresh = try? await Catalog.refresh() { return fresh }
  return Catalog.cached
}

struct ListEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
  static let defaultQuery = ListQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = "List \(id)"
  }
}

struct ListQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [ListEntity] {
    let items = Catalog.cached.lists
    return identifiers.map { id in items.first { $0.id == id }.map(ListEntity.init) ?? ListEntity(id: id) }
  }

  func suggestedEntities() async throws -> [ListEntity] {
    await freshCatalog().lists.map(ListEntity.init)
  }
}

struct SpellEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Spell"
  static let defaultQuery = SpellQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = "Spell \(id)"
  }
}

struct SpellQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [SpellEntity] {
    let items = Catalog.cached.spells
    return identifiers.map { id in items.first { $0.id == id }.map(SpellEntity.init) ?? SpellEntity(id: id) }
  }

  func suggestedEntities() async throws -> [SpellEntity] {
    await freshCatalog().spells.map(SpellEntity.init)
  }
}

struct RitualEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Ritual"
  static let defaultQuery = RitualQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = "Ritual \(id)"
  }
}

struct RitualQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [RitualEntity] {
    let items = Catalog.cached.rituals
    return identifiers.map { id in items.first { $0.id == id }.map(RitualEntity.init) ?? RitualEntity(id: id) }
  }

  func suggestedEntities() async throws -> [RitualEntity] {
    await freshCatalog().rituals.map(RitualEntity.init)
  }
}

struct HearthEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Hearth"
  static let defaultQuery = HearthQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = "Hearth \(id)"
  }
}

struct HearthQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [HearthEntity] {
    let items = Catalog.cached.hearths
    return identifiers.map { id in items.first { $0.id == id }.map(HearthEntity.init) ?? HearthEntity(id: id) }
  }

  func suggestedEntities() async throws -> [HearthEntity] {
    await freshCatalog().hearths.map(HearthEntity.init)
  }
}

struct PanelEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Panel"
  static let defaultQuery = PanelQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = id
  }
}

struct PanelQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [PanelEntity] {
    let items = Catalog.cached.panels
    return identifiers.map { id in items.first { $0.id == id }.map(PanelEntity.init) ?? PanelEntity(id: id) }
  }

  func suggestedEntities() async throws -> [PanelEntity] {
    await freshCatalog().panels.map(PanelEntity.init)
  }
}

/// Something the Progress widget can be set to show: the printer, one tracked thing, or one of a
/// spell's bars by name.
struct ProgressSourceEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Progress"
  static let defaultQuery = ProgressSourceQuery()
  var id: String
  var name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ item: Catalog.Item) {
    id = item.id
    name = item.name
  }

  init(id: String) {
    self.id = id
    name = id
  }
}

struct ProgressSourceQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [ProgressSourceEntity] {
    let items = Catalog.cached.progressSources ?? []
    return identifiers.map { id in items.first { $0.id == id }.map(ProgressSourceEntity.init) ?? ProgressSourceEntity(id: id) }
  }

  func suggestedEntities() async throws -> [ProgressSourceEntity] {
    (await freshCatalog().progressSources ?? []).map(ProgressSourceEntity.init)
  }
}

/// A hot link as something Shortcuts, widgets and Control Center can pick.
struct HotLinkEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Hot Link"
  static let defaultQuery = HotLinkQuery()
  var id: String
  var title: String
  var icon: String
  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", image: .init(systemName: icon))
  }

  init(_ link: HotLink) {
    id = link.id
    title = link.title
    icon = link.icon
  }

  var link: HotLink? { HotLink.all.first { $0.id == id } }
}

struct HotLinkQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [HotLinkEntity] {
    HotLink.all.filter { identifiers.contains($0.id) }.map(HotLinkEntity.init)
  }

  func suggestedEntities() async throws -> [HotLinkEntity] {
    HotLink.all.map(HotLinkEntity.init)
  }
}
