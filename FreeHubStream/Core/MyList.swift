import Foundation
import Observation

/// What My List keeps of a title: enough to draw its poster card and reopen its page.
nonisolated struct SavedTitle: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var type: String
    var name: String
    var poster: String?

    var meta: MetaItem { MetaItem(id: id, type: type, name: name, poster: poster) }
}

nonisolated extension MetaItem {
    var saved: SavedTitle { SavedTitle(id: id, type: type, name: name, poster: poster) }
}

/// Titles saved from the details page, newest first, persisted to UserDefaults as JSON.
@Observable
final class MyListStore {
    private static let key = "myList"

    private(set) var items: [SavedTitle]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([SavedTitle].self, from: $0) } ?? []
    }

    func contains(_ id: String) -> Bool { items.contains { $0.id == id } }

    /// Saving a title that is already saved changes nothing.
    func add(_ item: MetaItem) {
        guard !contains(item.id) else { return }
        items.insert(item.saved, at: 0)
        save()
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }
}
