import Foundation
import Observation
import SwiftUI // remove(atOffsets:) / move(fromOffsets:toOffset:)

/// Installed add-ons, in query order, persisted to UserDefaults as JSON.
@Observable
final class AddonStore {
    private static let key = "installedAddons"
    private static let disabledKey = "disabledAddons"

    private(set) var addons: [Addon]
    /// Transport URLs of add-ons that stay installed but are not asked for anything.
    private(set) var disabled: Set<String>
    let client: AddonClient
    /// Full metas of search results, by "type:id" and without their episodes, kept for the session. Search results
    /// carry no rating or country, so the search filters read them from here.
    private(set) var details: [String: MetaItem] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    /// What browsing, details and streams query.
    var enabledAddons: [Addon] { addons.filter { !disabled.contains($0.id) } }

    init(defaults: UserDefaults = .standard, client: AddonClient = AddonClient()) {
        self.defaults = defaults
        self.client = client
        addons = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Addon].self, from: $0) } ?? []
        disabled = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
    }

    /// Fetches the manifest and installs it; re-installing an add-on refreshes it in place.
    @discardableResult
    func install(_ url: String) async throws -> Addon {
        let addon = try await client.fetchAddon(url)
        add(addon)
        return addon
    }

    /// Installs a manifest that has already been fetched (and, for a stremio:// link, agreed to).
    func add(_ addon: Addon) {
        if let i = addons.firstIndex(where: { $0.transportURL == addon.transportURL || $0.manifest.id == addon.manifest.id }) {
            addons[i] = addon
        } else {
            addons.append(addon)
        }
        save()
    }

    func setEnabled(_ addon: Addon, _ enabled: Bool) {
        if enabled { disabled.remove(addon.id) } else { disabled.insert(addon.id) }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        addons.remove(atOffsets: offsets)
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        addons.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Fetches the details `items` still lack, six requests at a time; `progress` hears how many are done, of how many.
    func loadDetails(for items: [MetaItem], progress: (Int, Int) -> Void) async {
        let missing = items.filter { ($0.imdbRating == nil || $0.country == nil) && details["\($0.type):\($0.id)"] == nil }
        var done = 0
        await client.metas(enabledAddons, for: missing) { item, meta in
            done += 1
            if var meta, !Task.isCancelled {
                meta.videos = []
                details["\(item.type):\(item.id)"] = meta
            }
            progress(done, missing.count)
        }
    }

    private func save() {
        disabled.formIntersection(addons.map(\.id))   // forget removed add-ons
        defaults.set(try? JSONEncoder().encode(addons), forKey: Self.key)
        defaults.set(Array(disabled), forKey: Self.disabledKey)
    }
}
