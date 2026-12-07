import AppIntents
import Foundation

/// A list as Edit Widget and Control Center offer it, read from the App Group copy of the
/// person's lists so the picker opens straight away and with no signal.
struct ListEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
  static let defaultQuery = ListEntityQuery()

  var id: Int
  var name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ list: ListSummary) {
    id = list.id
    name = list.name
  }

  init(id: Int) {
    self.id = id
    name = ListCatalog.find(id)?.name ?? "List \(id)"
  }
}

struct ListEntityQuery: EntityQuery {
  func entities(for identifiers: [Int]) async throws -> [ListEntity] {
    identifiers.map(ListEntity.init(id:))
  }

  /// The copy on the phone first; a picker opened with signal gets the server's.
  func suggestedEntities() async throws -> [ListEntity] {
    let cached = ListCatalog.cached
    if !cached.isEmpty { return cached.map(ListEntity.init) }
    return await ListCatalog.current().lists.map(ListEntity.init)
  }
}
