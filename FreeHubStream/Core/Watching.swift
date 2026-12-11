import Foundation
import Observation

/// One thing to find streams for: a movie, or one episode of a series.
nonisolated struct StreamsRoute: Codable, Hashable, Sendable {
    var item: SavedTitle     // the title it belongs to
    var videoID: String      // the episode's id; the title's own id for a movie
    var label: String?       // "S2E5"; nil for a movie

    var type: String { item.type }
    var title: String { label.map { "\(item.name) · \($0)" } ?? item.name }
}

/// Where a title was left: which episode, and how far into it.
nonisolated struct Watched: Codable, Hashable, Identifiable, Sendable {
    var route: StreamsRoute
    var positionMs: Int64 = 0
    var lengthMs: Int64 = 0

    var id: String { route.item.id }
}

nonisolated extension MetaItem {
    var route: StreamsRoute { StreamsRoute(item: saved, videoID: id, label: nil) }

    func route(for video: Video) -> StreamsRoute {
        StreamsRoute(item: saved, videoID: video.id, label: video.label)
    }

    /// The episode after `videoID` in play order. The last regular episode doesn't roll into the specials.
    func route(after videoID: String) -> StreamsRoute? {
        let videos = sortedVideos
        guard let i = videos.firstIndex(where: { $0.id == videoID }), i + 1 < videos.count,
              videos[i + 1].season != 0 || videos[i].season == 0 else { return nil }
        return route(for: videos[i + 1])
    }
}

/// Titles in progress, most recent first, persisted to UserDefaults as JSON (as My List is).
@Observable
final class WatchStore {
    private static let key = "watching"
    private static let finished = 0.95   // past this share of the video, it counts as watched

    private(set) var items: [Watched]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Watched].self, from: $0) } ?? []
    }

    subscript(id: String) -> Watched? { items.first { $0.id == id } }

    /// Remembers where `route` was left. A finished video moves the title on to `next`, or drops it when there is none.
    func record(_ route: StreamsRoute, positionMs: Int64 = 0, lengthMs: Int64 = 0, next: StreamsRoute? = nil) {
        items.removeAll { $0.id == route.item.id }
        if lengthMs == 0 || Double(positionMs) < Self.finished * Double(lengthMs) {
            items.insert(Watched(route: route, positionMs: positionMs, lengthMs: lengthMs), at: 0)
        } else if let next {
            items.insert(Watched(route: next), at: 0)
        }
        items = Array(items.prefix(50))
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
