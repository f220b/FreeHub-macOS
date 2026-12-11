import Foundation

// Stremio-style add-on protocol: https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/protocol.md
// `<base>/manifest.json` describes an add-on; `<base>/<resource>/<type>/<id>[/<extra>].json`
// serves catalogs, metas and streams. Foundation-only so it compiles and tests without UIKit.

nonisolated struct Addon: Codable, Hashable, Identifiable, Sendable {
    var transportURL: String // full manifest.json URL
    var manifest: Manifest

    var id: String { transportURL }

    /// Base URL that resource paths are appended to.
    var baseURL: String {
        transportURL.replacing(/\/manifest\.json(\?.*)?$/, with: "")
    }

    /// Mirrors stremio-core: a resource entry is a name or an object whose
    /// `types`/`idPrefixes` override the manifest-level ones.
    func supports(_ resource: String, type: String, id: String) -> Bool {
        guard let entry = manifest.resources.first(where: { $0.name == resource }) else { return false }
        guard (entry.types ?? manifest.types ?? []).contains(type) else { return false }
        guard let prefixes = entry.idPrefixes ?? manifest.idPrefixes else { return true }
        return prefixes.contains { id.hasPrefix($0) }
    }

    /// What the add-on offers, in words for the user.
    var capabilities: [String] {
        let names = Set(manifest.resources.map(\.name))
        return [("catalog", "Catalogs"), ("meta", "Details"), ("stream", "Streams"), ("subtitles", "Subtitles")]
            .filter { names.contains($0.0) || ($0.0 == "catalog" && !manifest.catalogs.isEmpty) }
            .map(\.1)
    }
}

nonisolated struct Manifest: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var version: String?
    var description: String?
    var types: [String]?
    var idPrefixes: [String]?
    var resources: [Resource]
    var catalogs: [CatalogDef]

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, types, idPrefixes, resources, catalogs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = c.lossyString(.version)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        types = try? c.decodeIfPresent([String].self, forKey: .types)
        idPrefixes = try? c.decodeIfPresent([String].self, forKey: .idPrefixes)
        resources = (try? c.decodeIfPresent([Resource].self, forKey: .resources)) ?? []
        catalogs = (try? c.decodeIfPresent([CatalogDef].self, forKey: .catalogs)) ?? []
    }

    struct Resource: Codable, Hashable, Sendable {
        var name: String
        var types: [String]?
        var idPrefixes: [String]?

        enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

        init(from decoder: Decoder) throws {
            if let name = try? decoder.singleValueContainer().decode(String.self) {
                self.name = name
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            types = try? c.decodeIfPresent([String].self, forKey: .types)
            idPrefixes = try? c.decodeIfPresent([String].self, forKey: .idPrefixes)
        }
    }
}

nonisolated struct CatalogDef: Codable, Hashable, Sendable {
    struct Extra: Codable, Hashable, Sendable {
        var name: String
        var isRequired: Bool?
    }

    var type: String
    var id: String
    var name: String?
    var extra: [Extra]?
    // Legacy manifests use these string lists instead of `extra`.
    var extraSupported: [String]?
    var extraRequired: [String]?

    var displayName: String { name ?? id }
    var searchable: Bool {
        (extra ?? []).contains { $0.name == "search" } || (extraSupported ?? []).contains("search")
    }
    /// Can't be listed without an extra (e.g. a search query).
    var requiresExtra: Bool {
        (extra ?? []).contains { $0.isRequired == true } || !(extraRequired ?? []).isEmpty
    }
    /// Serves further pages when asked with `skip`.
    var pageable: Bool {
        (extra ?? []).contains { $0.name == "skip" } || (extraSupported ?? []).contains("skip")
    }
}

/// Catalog previews and full metas (videos are empty for previews).
nonisolated struct MetaItem: Decodable, Hashable, Identifiable, Sendable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var background: String?
    var description: String?
    var releaseInfo: String?
    var imdbRating: String?
    var director: [String]?
    var cast: [String]?
    var country: String?
    var status: String?
    var videos: [Video]

    enum CodingKeys: String, CodingKey {
        case id, type, name, poster, background, description, releaseInfo, year, imdbRating, director, cast, country, status, videos
    }

    init(id: String, type: String, name: String, poster: String? = nil) {
        self.id = id
        self.type = type
        self.name = name
        self.poster = poster
        self.videos = []
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = c.lossyString(.type) ?? ""
        name = c.lossyString(.name) ?? ""
        poster = try? c.decodeIfPresent(String.self, forKey: .poster)
        background = try? c.decodeIfPresent(String.self, forKey: .background)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        releaseInfo = c.lossyString(.releaseInfo) ?? c.lossyString(.year)
        imdbRating = c.lossyString(.imdbRating)
        director = try? c.decodeIfPresent([String].self, forKey: .director)
        cast = try? c.decodeIfPresent([String].self, forKey: .cast)
        country = c.lossyString(.country)
        status = c.lossyString(.status)
        videos = (try? c.decodeIfPresent([Video].self, forKey: .videos)) ?? []
    }

    /// Episodes sorted by season then episode, specials (season 0) last.
    var sortedVideos: [Video] {
        videos.sorted {
            let a = $0.season == 0 ? Int.max : ($0.season ?? 0)
            let b = $1.season == 0 ? Int.max : ($1.season ?? 0)
            return a != b ? a < b : ($0.episode ?? 0) < ($1.episode ?? 0)
        }
    }
}

nonisolated struct Video: Decodable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var season: Int?
    var episode: Int?

    enum CodingKeys: String, CodingKey { case id, title, name, season, episode }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.lossyString(.title) ?? c.lossyString(.name) ?? ""
        season = c.lossyInt(.season)
        episode = c.lossyInt(.episode)
    }

    var label: String { "S\(season ?? 0)E\(episode ?? 0)" }
}

nonisolated extension MetaItem {
    /// The most complete description the catalog preview and the full meta offer between them, so the text on the
    /// details page never gets shorter when the meta arrives. Add-ons cut long descriptions short and end them in an
    /// ellipsis (Cinemeta at 230 characters): a cut-short description loses to the text it is the start of.
    static func fullestDescription(preview: MetaItem, meta: MetaItem?) -> String? {
        guard let a = preview.description, !a.isEmpty else { return meta?.description }
        guard let b = meta?.description, !b.isEmpty else { return a }
        if isCut(a, from: b) { return b }
        if isCut(b, from: a) { return a }
        return a.count > b.count ? a : b
    }

    /// Whether `short` is `full` cut off and ended with an ellipsis.
    private static func isCut(_ short: String, from full: String) -> Bool {
        guard let dots = ["...", "…"].first(where: short.hasSuffix) else { return false }
        return full.count > short.count - dots.count && full.hasPrefix(short.dropLast(dots.count))
    }
}

nonisolated struct StreamItem: Hashable, Identifiable, Sendable {
    let id = UUID()
    var addonName: String
    var name: String?
    var description: String?
    var url: String?
    var ytId: String?
    var infoHash: String?
    var fileIdx: Int?
    var sources: [String] = []
    var filename: String?
    var externalUrl: String?
    var headers: [String: String] = [:]
    var bingeGroup: String?   // streams sharing one are the same release, episode after episode

    /// Torrent identity for streams that carry only an `infoHash`.
    var torrent: TorrentRef? {
        infoHash.flatMap { TorrentRef(infoHash: $0, fileIdx: fileIdx, filename: filename, sources: sources) }
    }

    /// Direct HTTP(S) streams play in the app; everything else is handed off.
    var playableURL: URL? {
        guard let url, let u = URL(string: url), ["http", "https"].contains(u.scheme?.lowercased()) else { return nil }
        return u
    }

    /// Where non-playable streams go (nil for torrent-only streams).
    var externalLink: URL? {
        if let externalUrl { return URL(string: externalUrl) }
        if let ytId { return URL(string: "https://www.youtube.com/watch?v=\(ytId)") }
        return nil
    }
}

private nonisolated struct RawStream: Decodable {
    struct Hints: Decodable {
        struct Proxy: Decodable { var request: [String: String]? }
        var proxyHeaders: Proxy?
        var filename: String?
        var bingeGroup: String?
    }
    var name: String?
    var title: String? // legacy name for `description`
    var description: String?
    var url: String?
    var ytId: String?
    var infoHash: String?
    var fileIdx: Int?
    var sources: [String]?
    var externalUrl: String?
    var behaviorHints: Hints?
}

nonisolated enum AddonError: LocalizedError, Equatable {
    case badURL(String)
    case http(Int)
    case notManifest

    var errorDescription: String? {
        switch self {
        case .badURL(let s): "Invalid URL: \(s)"
        case .http(let code): "The add-on server responded with HTTP \(code)."
        case .notManifest: "That URL doesn't point to an add-on manifest."
        }
    }
}

nonisolated struct AddonClient: Sendable {

    /// Injected so tests can run without the network.
    var fetch: @Sendable (URL) async throws -> Data = AddonClient.urlSessionFetch

    static func urlSessionFetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw AddonError.http(http.statusCode)
        }
        return data
    }

    /// Accepts `stremio://` links, bare hosts, and base URLs without /manifest.json.
    static func normalizeManifestURL(_ input: String) -> String {
        var url = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasPrefix("stremio://") {
            url = "https://" + url.dropFirst("stremio://".count)
        } else if !url.hasPrefix("http://") && !url.hasPrefix("https://") {
            url = "https://" + url
        }
        guard var parts = URLComponents(string: url) else { return url }
        if !parts.path.hasSuffix("/manifest.json") {
            parts.path = (parts.path.hasSuffix("/") ? parts.path : parts.path + "/") + "manifest.json"
        }
        return parts.string ?? url
    }

    private static let componentAllowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))

    private func resourceURL(_ addon: Addon, _ resource: String, _ type: String, _ id: String,
                             extra: String? = nil) throws -> URL {
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: Self.componentAllowed) ?? s }
        var path = "\(addon.baseURL)/\(resource)/\(enc(type))/\(enc(id))"
        if let extra { path += "/\(extra)" }
        guard let url = URL(string: path + ".json") else { throw AddonError.badURL(path) }
        return url
    }

    private func decode<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetch(url))
    }

    /// Fetches and validates a manifest.
    func fetchAddon(_ input: String) async throws -> Addon {
        let normalized = Self.normalizeManifestURL(input)
        guard let url = URL(string: normalized) else { throw AddonError.badURL(input) }
        let data = try await fetch(url)
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            throw AddonError.notManifest
        }
        return Addon(transportURL: normalized, manifest: manifest)
    }

    /// `skip` asks for the page that starts after that many titles.
    func catalog(_ addon: Addon, _ catalog: CatalogDef, search: String? = nil, skip: Int? = nil) async throws -> [MetaItem] {
        struct Response: Decodable { var metas: [MetaItem]? }
        let extra = [search.map { "search=" + ($0.addingPercentEncoding(withAllowedCharacters: Self.componentAllowed) ?? $0) },
                     skip.map { "skip=\($0)" }].compactMap { $0 }.joined(separator: "&")
        let url = try resourceURL(addon, "catalog", catalog.type, catalog.id, extra: extra.isEmpty ? nil : extra)
        return try await decode(Response.self, from: url).metas ?? []
    }

    /// Searches every searchable catalog of every add-on. `failed` names the add-ons that didn't answer.
    func search(_ addons: [Addon], query: String) async -> (found: [MetaItem], failed: [String]) {
        let jobs = addons.flatMap { a in a.manifest.catalogs.filter(\.searchable).map { (a, $0) } }
        let results = await withTaskGroup(of: (Int, [MetaItem]?).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask { (i, try? await catalog(job.0, job.1, search: query)) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }.sorted { $0.0 < $1.0 }
        var seen = Set<String>(), named = Set<String>()
        return (results.flatMap { $0.1 ?? [] }.filter { seen.insert("\($0.type):\($0.id)").inserted },
                results.filter { $0.1 == nil }.map { jobs[$0.0].0.manifest.name }.filter { named.insert($0).inserted })
    }

    /// First add-on that supports `meta` for this id and answers wins.
    func meta(_ addons: [Addon], type: String, id: String) async -> MetaItem? {
        struct Response: Decodable { var meta: MetaItem? }
        for addon in addons where addon.supports("meta", type: type, id: id) {
            guard let url = try? resourceURL(addon, "meta", type, id),
                  let meta = try? await decode(Response.self, from: url).meta else { continue }
            return meta
        }
        return nil
    }

    /// Full metas for many titles, at most `limit` requests at a time. `each` hears about every title as its
    /// answer arrives (nil when no add-on had one).
    func metas(_ addons: [Addon], for items: [MetaItem], limit: Int = 6,
               each: @MainActor (MetaItem, MetaItem?) -> Void) async {
        await withTaskGroup(of: (MetaItem, MetaItem?).self) { group in
            var waiting = items[...]
            for item in waiting.prefix(limit) {
                group.addTask { (item, await meta(addons, type: item.type, id: item.id)) }
            }
            waiting = waiting.dropFirst(limit)
            for await (item, found) in group {
                await each(item, found)
                if let item = waiting.popFirst() {
                    group.addTask { (item, await meta(addons, type: item.type, id: item.id)) }
                }
            }
        }
    }

    /// Streams from every supporting add-on, fetched in parallel, kept in add-on order. A torrent several add-ons
    /// list is kept once, under the first of them. `partial` hears the list so far each time an add-on answers
    /// with streams, so nothing waits for the slowest add-on.
    func streams(_ addons: [Addon], type: String, id: String,
                 partial: @MainActor ([StreamItem]) -> Void = { _ in }) async -> [StreamItem] {
        struct Response: Decodable { var streams: [RawStream]? }
        let sources = addons.filter { $0.supports("stream", type: type, id: id) }
        return await withTaskGroup(of: (Int, [StreamItem]).self) { group in
            for (i, addon) in sources.enumerated() {
                group.addTask {
                    guard let url = try? resourceURL(addon, "stream", type, id),
                          let raw = try? await decode(Response.self, from: url).streams else { return (i, []) }
                    return (i, raw.map {
                        StreamItem(addonName: addon.manifest.name, name: $0.name,
                                   description: $0.description ?? $0.title, url: $0.url, ytId: $0.ytId,
                                   infoHash: $0.infoHash, fileIdx: $0.fileIdx, sources: $0.sources ?? [],
                                   filename: $0.behaviorHints?.filename, externalUrl: $0.externalUrl,
                                   headers: $0.behaviorHints?.proxyHeaders?.request ?? [:],
                                   bingeGroup: $0.behaviorHints?.bingeGroup)
                    })
                }
            }
            var results: [(Int, [StreamItem])] = [], merged: [StreamItem] = []
            for await result in group {
                results.append(result)
                var seen = Set<String>()
                merged = results.sorted { $0.0 < $1.0 }.flatMap(\.1)
                    .filter { $0.torrent.map { seen.insert($0.infoHash).inserted } ?? true }
                if !result.1.isEmpty { await partial(merged) }
            }
            return merged
        }
    }
}

// What a stream's free text says about it, and which stream to offer first. Add-ons (Torrentio and its kin) write
// "Movie.2020.1080p.mkv 👤 123 💾 4.5 GB" into the name and description; there are no fields for any of it.
nonisolated extension StreamItem {
    // Simple word boundaries: the default (Unicode) ones see no break at the dots in "Film.720p.mkv".
    private var text: String { [name, description, filename].compactMap { $0 }.joined(separator: " ") }

    /// Lines of picture named in the text: "1080p" is 1080, "4K" is 2160.
    var quality: Int? {
        if let m = text.firstMatch(of: /\b(2160|1440|1080|720|576|480|360)p\b/.ignoresCase().wordBoundaryKind(.simple)) { return Int(m.1) }
        return text.contains(/\b(4k|uhd)\b/.ignoresCase().wordBoundaryKind(.simple)) ? 2160 : nil
    }

    var seeders: Int? { text.firstMatch(of: /👤\s*(\d+)/).flatMap { Int($0.1) } }

    /// "4.5 GB", as the add-on wrote it.
    var size: String? {
        text.firstMatch(of: /\b(\d+(?:\.\d+)?)\s?(GB|MB)\b/.ignoresCase().wordBoundaryKind(.simple)).map { "\($0.1) \($0.2.uppercased())" }
    }

    /// Plays inside the app: a direct URL, or a torrent while torrent streaming is on.
    func playsInApp(torrents: Bool) -> Bool {
        playableURL != nil || (torrents && externalLink == nil && torrent != nil)
    }
}

nonisolated extension Array where Element == StreamItem {
    /// Best first: streams with enough seeders to start promptly, then the sharper picture, then the most seeders.
    /// Stable, so equals keep the add-on's order. A stream that names no seeders (a direct URL) counts as healthy.
    // ponytail: "enough" is a fixed 5 seeders; tune it against the play timings once they show real start times
    func ranked() -> [StreamItem] {
        func key(_ s: StreamItem) -> (Int, Int, Int) { ((s.seeders ?? .max) >= 5 ? 1 : 0, s.quality ?? 0, s.seeders ?? 0) }
        return enumerated().sorted {
            let a = key($0.element), b = key($1.element)
            return a == b ? $0.offset < $1.offset : a > b
        }.map(\.element)
    }

    /// The stream that carries on from `current` in the next episode: the same torrent (a season pack), else the
    /// same release group.
    func successor(of current: StreamItem) -> StreamItem? {
        first { $0.infoHash != nil && $0.infoHash?.lowercased() == current.infoHash?.lowercased() }
            ?? first { $0.bingeGroup != nil && $0.bingeGroup == current.bingeGroup }
    }
}

nonisolated extension KeyedDecodingContainer {
    /// Add-ons are loose about types: accept a string or a number.
    func lossyString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }

    func lossyInt(_ key: Key) -> Int? {
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }
}
