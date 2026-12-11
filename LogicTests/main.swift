// Logic checks for FreeHubStream/Core, runnable without Xcode:
//   LogicTests/run.sh   (ported from the FreeHub iOS app's logic checks, minus the saved-sites checks)
import Foundation

var failures = 0
func check(_ ok: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if !ok() { failures += 1; print("FAIL line \(line): \(msg)") }
}

let metaManifest = """
{"id":"meta.addon","name":"Meta","version":1,"types":["movie","series"],
 "resources":["catalog","meta"],"idPrefixes":["tt"],
 "catalogs":[{"type":"movie","id":"top","name":"Popular"},
   {"type":"movie","id":"search","name":"Search","extra":[{"name":"search","isRequired":true}]},
   {"type":"series","id":"legacy","extraSupported":["search"],"extraRequired":["search"]}]}
"""
let streamManifest = """
{"id":"stream.addon","name":"Streams","version":"2.0.0","types":["movie"],"catalogs":[],
 "resources":[{"name":"stream","types":["movie","series"],"idPrefixes":["tt","kitsu"]}]}
"""
func manifest(_ s: String) -> Manifest { try! JSONDecoder().decode(Manifest.self, from: Data(s.utf8)) }

@MainActor func run() async {
    // URL normalization
    let n = AddonClient.normalizeManifestURL
    check(n(" stremio://a.com/x/manifest.json ") == "https://a.com/x/manifest.json", "stremio scheme")
    check(n("a.com") == "https://a.com/manifest.json", "bare host")
    check(n("http://a.com/cfg=1/") == "http://a.com/cfg=1/manifest.json", "base url w/ config")
    check(n("https://a.com/%7B%22l%22%3A%22en%22%7D/manifest.json") == "https://a.com/%7B%22l%22%3A%22en%22%7D/manifest.json",
          "percent-encoded JSON config kept")
    check(Addon(transportURL: "https://a.com/cfg/manifest.json", manifest: manifest(metaManifest)).baseURL
          == "https://a.com/cfg", "baseURL")

    // supports()
    let meta = Addon(transportURL: "https://m/manifest.json", manifest: manifest(metaManifest))
    let streams = Addon(transportURL: "https://s/manifest.json", manifest: manifest(streamManifest))
    check(meta.manifest.version == "1", "numeric version is lossy-decoded")
    check(meta.supports("meta", type: "movie", id: "tt1"), "meta movie tt")
    check(!meta.supports("meta", type: "movie", id: "kitsu:1"), "prefix mismatch")
    check(!meta.supports("meta", type: "channel", id: "tt1"), "type mismatch")
    check(!meta.supports("stream", type: "movie", id: "tt1"), "resource missing")
    check(streams.supports("stream", type: "series", id: "tt1:1:2"), "resource-level type override")
    check(!streams.supports("stream", type: "movie", id: "yt:abc"), "resource-level prefix override")

    // catalogs
    let flags = meta.manifest.catalogs.map { [$0.searchable, $0.requiresExtra] }
    check(flags == [[false, false], [true, true], [true, true]], "catalog flags \(flags)")
    check(meta.manifest.catalogs[2].displayName == "legacy", "displayName falls back to id")

    // streams(): aggregation, failure skipping, parsing, request URLs
    let requested = Requested()
    var client = AddonClient()
    client.fetch = { url in
        await requested.add(url.absoluteString)
        if url.host() == "broken" { throw AddonError.http(500) }
        return Data("""
        {"streams":[
          {"name":"HD","title":"legacy title","url":"https://cdn/x.mp4",
           "behaviorHints":{"proxyHeaders":{"request":{"Referer":"https://r"}}}},
          {"name":"Trailer","ytId":"abc"},
          {"name":"Torrent","infoHash":"deadbeef"},
          {"name":"Torrentio","title":"Movie.2020.1080p.mkv","infoHash":"08ADA5A7A6183AAE1E09D831DF6748D566095A10",
           "fileIdx":2,"sources":["tracker:udp://t.example:1337/announce","dht:08ada5a7a6183aae1e09d831df6748d566095a10"],
           "behaviorHints":{"filename":"Movie 2020.mkv","bingeGroup":"x"}},
          {"name":"Torrentio","infoHash":"08ada5a7a6183aae1e09d831df6748d566095a11"},
          {"name":"Same torrent again","infoHash":"08ada5a7a6183aae1e09d831df6748d566095a10"}]}
        """.utf8)
    }
    let broken = Addon(transportURL: "https://broken/manifest.json", manifest: streams.manifest)
    var partials: [[StreamItem]] = []
    let result = await client.streams([streams, broken, meta], type: "series", id: "tt1:1:2") { partials.append($0) }
    check(partials == [result], "partial: once per add-on that answered with streams \(partials.count)")
    let urls = await requested.urls.sorted()
    check(urls == ["https://broken/stream/series/tt1%3A1%3A2.json", "https://s/stream/series/tt1%3A1%3A2.json"],
          "requested \(urls)")
    check(result.count == 5, "stream count, the repeated torrent dropped \(result.count)")
    check(result.first?.playableURL?.absoluteString == "https://cdn/x.mp4", "playable url")
    check(result.first?.description == "legacy title", "legacy title -> description")
    check(result.first?.headers == ["Referer": "https://r"], "proxy headers")
    check(result[1].playableURL == nil && result[1].externalLink?.absoluteString == "https://www.youtube.com/watch?v=abc", "ytId")
    check(result[2].playableURL == nil && result[2].externalLink == nil, "torrent not playable")
    check(result[2].torrent == nil, "short hash rejected")
    let tio = result[3].torrent
    check(tio?.infoHash == "08ada5a7a6183aae1e09d831df6748d566095a10", "hash lowercased")
    check(tio?.fileIdx == 2 && tio?.filename == "Movie 2020.mkv", "fileIdx + filename decoded")
    check(tio?.trackers == ["udp://t.example:1337/announce"] + TorrentRef.fallbackTrackers,
          "trackers from sources, dht skipped, fallbacks added")
    check(TorrentRef(infoHash: tio!.infoHash, sources: ["tracker:" + TorrentRef.fallbackTrackers[0]])?.trackers
          == TorrentRef.fallbackTrackers, "a listed fallback isn't added twice")
    check(result[4].torrent?.fileIdx == nil && result[4].torrent?.trackers == TorrentRef.fallbackTrackers,
          "no fileIdx, fallback trackers")

    // Magnet
    check(tio?.magnet.hasPrefix("magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Movie%202020.mkv"
          + "&tr=udp%3A%2F%2Ft.example%3A1337%2Fannounce&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce") == true, "magnet \(tio?.magnet ?? "nil")")
    check(TorrentRef(infoHash: "zz" + String(repeating: "0", count: 38)) == nil, "non-hex rejected")

    // File selection
    let files: [(index: Int, path: String, size: Int64)] = [
        (0, "Movie/sample.mkv", 50), (1, "Movie/Movie 2020.mkv", 900), (2, "Movie/extras.MP4", 1000),
        (3, "Movie/info.nfo", 5000)]
    let ref = TorrentRef(infoHash: String(repeating: "a", count: 40))!
    check(TorrentRef(infoHash: ref.infoHash, fileIdx: 0)?.selectFile(files) == 0, "by fileIdx")
    check(TorrentRef(infoHash: ref.infoHash, fileIdx: 9, filename: "movie 2020.MKV")?.selectFile(files) == 1,
          "bad fileIdx falls back to filename")
    check(ref.selectFile(files) == 2, "largest video, nfo ignored")
    check(ref.selectFile([(0, "a.txt", 1)]) == nil, "no video")

    // Piece math (16-byte pieces, file starts at byte 40 of the torrent)
    let pc = { ByteRange.pieces($0, fileOffset: 40, pieceLength: 16) }
    check(pc(0...7) == 2...2, "inside one piece")
    check(pc(0...8) == 2...3, "spans two pieces")
    check(pc(100...109) == 8...9, "last partial piece")

    // Range parsing (size 1000)
    let r = { ByteRange.parse($0, size: 1000) }
    check(r(nil) == 0...999, "no header = whole")
    check(r("bytes=0-") == 0...999 && r("bytes=10-19") == 10...19, "open + closed")
    check(r("bytes=990-5000") == 990...999, "end clamped")
    check(r("bytes=-100") == 900...999 && r("bytes=-5000") == 0...999, "suffix")
    check(r("bytes=1000-") == nil && r("bytes=5-4") == nil && r("bytes=-0") == nil, "unsatisfiable")
    check(r("bytes=0-1,5-6") == nil && r("items=0-1") == nil && r("bytes=a-b") == nil && r("bytes=1") == nil,
          "malformed")
    check(ByteRange.parse("bytes=0-", size: 0) == nil, "empty file")

    // meta(): lossy releaseInfo, episode sort with specials last
    client.fetch = { _ in Data("""
        {"meta":{"id":"tt1","type":"series","name":"Show","year":2020,"videos":[
          {"id":"tt1:0:1","name":"Special","season":0,"episode":1},
          {"id":"tt1:2:1","title":"S2E1","season":2,"episode":1},
          {"id":"tt1:1:2","title":"S1E2","season":"1","episode":2},
          {"id":"tt1:1:1","title":"S1E1","season":1,"episode":1}]}}
        """.utf8) }
    let m = await client.meta([streams, meta], type: "series", id: "tt1")
    check(m?.releaseInfo == "2020", "year -> releaseInfo")
    check(m?.sortedVideos.map(\.id) == ["tt1:1:1", "tt1:1:2", "tt1:2:1", "tt1:0:1"], "episode order")
    check(m?.imdbRating == nil, "no imdbRating -> nil")
    let rated = try? JSONDecoder().decode(MetaItem.self, from: Data(#"{"id":"tt2","type":"movie","name":"Film","imdbRating":"8.5"}"#.utf8))
    check(rated?.imdbRating == "8.5", "imdbRating decoded")
    let decodeMeta = { (s: String) in try? JSONDecoder().decode(MetaItem.self, from: Data(s.utf8)) }
    let film = decodeMeta(#"{"id":"tt3","type":"movie","name":"F","director":["A","B"],"country":"US"}"#)
    let show = decodeMeta(#"{"id":"tt4","type":"series","name":"S","director":null,"status":"Ended","country":"UK"}"#)
    check(film?.director == ["A", "B"] && film?.country == "US" && film?.status == nil, "movie director/country")
    check(show?.status == "Ended" && show?.country == "UK" && show?.director == nil, "series status/country")
    check(rated != nil && rated?.director == nil && rated?.country == nil && rated?.status == nil, "missing info fields")
    let starring = decodeMeta(#"{"id":"tt5","type":"movie","name":"C","cast":["X","Y"]}"#)
    let noCast = decodeMeta(#"{"id":"tt6","type":"movie","name":"N","cast":null}"#)
    check(starring?.cast == ["X", "Y"] && noCast != nil && noCast?.cast == nil && rated?.cast == nil, "cast present/null/missing")

    // fullestDescription(): a cut-short description loses to the text it starts, and the text never gets shorter
    let described = { (d: String?) -> MetaItem in
        var item = MetaItem(id: "tt7", type: "series", name: "D")
        item.description = d
        return item
    }
    let fullest = { (p: String?, m: String?) in MetaItem.fullestDescription(preview: described(p), meta: m.map(described)) }
    let full = "Two families clash when opposing forces collide.", cut = "Two families clash when opposing forces col..."
    check(fullest(full, cut) == full && fullest(cut, full) == full, "cut-short prefix loses on either side")
    check(fullest("Two families clash when opposing forces col…", full) == full, "one-character ellipsis")
    check(fullest(nil, cut) == cut && fullest(cut, nil) == cut && fullest(full, nil) == full && fullest(nil, nil) == nil
          && MetaItem.fullestDescription(preview: described(nil), meta: described(nil)) == nil
          && fullest(cut, "") == cut && fullest("", cut) == cut, "nil or empty vs present")
    check(fullest("A long preview about something else entirely.", "Short meta.") == "A long preview about something else entirely."
          && fullest("Short.", "The longer, unrelated meta text.") == "The longer, unrelated meta text."
          && fullest("Same size A", "Same size B") == "Same size B", "unrelated: longer wins, meta on a tie")
    check(fullest("Ends in dots...", "Unrelated but much longer than the other one.") == "Unrelated but much longer than the other one."
          && fullest("Ends in dots, and is the longer of the two...", "Unrelated.") == "Ends in dots, and is the longer of the two...",
          "an ellipsis alone is not a prefix match")

    // Search filters: year parsing, rating buckets, AND across groups and OR within one
    let titled = { (name: String, type: String, rating: String?, release: String?, country: String?) -> MetaItem in
        var item = MetaItem(id: name, type: type, name: name)
        (item.imdbRating, item.releaseInfo, item.country) = (rating, release, country)
        return item
    }
    let years = ["2019", "2019–2022", "2019-", nil, "Soon", "20199", "TV 2021"].map { titled("y", "movie", nil, $0, nil).year }
    check(years == [2019, 2019, 2019, nil, nil, nil, 2021], "year parsing \(years)")
    let bucket = { (r: String?) in RatingBucket.allCases.filter { b in titled("r", "movie", r, nil, nil).rating.map(b.contains) == true } }
    check(bucket("1.9") == [.below2] && bucket("0") == [.below2], "below 2")
    check(bucket("2") == [.from2to4] && bucket("3.9") == [.from2to4], "2 is in 2 to 4")
    check(bucket("4") == [.from4to8] && bucket("7.9") == [.from4to8], "4 is in 4 to 8")
    check(bucket("8") == [.from8to10] && bucket("10") == [.from8to10] && bucket(" 8.5 ") == [.from8to10], "8 and 10 are in 8 to 10")
    check(bucket(nil) == [] && bucket("") == [] && bucket("N/A") == [] && bucket("11") == [] && bucket("-1") == [] && bucket("nan") == [],
          "unparseable rating is in no bucket")
    let pool = [titled("Élan", "movie", "8.1", "2019", "France"), titled("zeta", "series", "3.0", "2019–2022", "United Kingdom, United States"),
                titled("Alpha", "movie", nil, "2020", "United States"), titled("beta", "series", "8.1", "2020-", nil),
                titled("Eagle", "channel", "1.5", nil, "France")]
    let names = { (f: SearchFilter) in pool.filter(f.matches).map(\.name) }
    check(!SearchFilter().isActive && names(SearchFilter()) == pool.map(\.name), "no filter keeps everything")
    check(names(SearchFilter(types: ["movie", "channel"])) == ["Élan", "Alpha", "Eagle"], "types: OR within the group")
    check(names(SearchFilter(ratings: [.below2, .from8to10])) == ["Élan", "beta", "Eagle"], "ratings: OR within the group, unrated excluded")
    check(names(SearchFilter(year: 2019)) == ["Élan", "zeta"] && names(SearchFilter(year: 2020)) == ["Alpha", "beta"], "year")
    check(names(SearchFilter(country: "United States")) == ["zeta", "Alpha"], "country matches any listed, unknown excluded")
    check(names(SearchFilter(types: ["movie", "series"], ratings: [.from8to10], year: 2019)) == ["Élan"]
          && names(SearchFilter(types: ["series"], ratings: [.from2to4, .from8to10], country: "United States")) == ["zeta"]
          && names(SearchFilter(types: ["channel"], year: 2019)) == [] && SearchFilter(year: 2019).isActive, "AND across groups")

    // Search sorting: stable, names ignore case and diacritics, unrated last both ways
    let sorted = { (s: SearchSort) in s.apply(pool).map(\.name) }
    check(sorted(.relevance) == ["Élan", "zeta", "Alpha", "beta", "Eagle"], "relevance keeps the add-on order")
    check(sorted(.nameAscending) == ["Alpha", "beta", "Eagle", "Élan", "zeta"], "A to Z \(sorted(.nameAscending))")
    check(sorted(.nameDescending) == ["zeta", "Élan", "Eagle", "beta", "Alpha"], "Z to A \(sorted(.nameDescending))")
    check(sorted(.ratingDescending) == ["Élan", "beta", "zeta", "Eagle", "Alpha"], "high to low, ties stable, unrated last \(sorted(.ratingDescending))")
    check(sorted(.ratingAscending) == ["Eagle", "zeta", "Élan", "beta", "Alpha"], "low to high, ties stable, unrated last \(sorted(.ratingAscending))")
    let twins = [titled("same", "movie", nil, nil, nil), titled("SAME", "series", nil, nil, nil), titled("Sáme", "channel", nil, nil, nil)]
    check(SearchSort.nameAscending.apply(twins).map(\.type) == ["movie", "series", "channel"]
          && SearchSort.nameDescending.apply(twins).map(\.type) == ["movie", "series", "channel"], "equal names keep their order")

    // metas(): never more than `limit` requests at once, every title reported
    let gauge = Gauge()
    client.fetch = { url in
        await gauge.enter()
        try? await Task.sleep(for: .milliseconds(5))
        await gauge.leave()
        if url.absoluteString.contains("tt13") { throw AddonError.http(500) }
        return Data(#"{"meta":{"id":"x","type":"movie","name":"M","country":"US"}}"#.utf8)
    }
    var answered = 0, missing = 0
    await client.metas([meta], for: (1...20).map { MetaItem(id: "tt\($0)", type: "movie", name: "") }) { _, m in
        answered += 1
        if m == nil { missing += 1 }
    }
    let peak = await gauge.peak
    check(answered == 20 && missing == 1 && peak == 6, "metas: \(answered) answered, \(missing) missing, peak \(peak)")

    // My List: newest first, no duplicates, survives a reload
    let suite = "freehub-logic-tests"
    let listDefaults = UserDefaults(suiteName: suite)!
    listDefaults.removePersistentDomain(forName: suite)
    let list = MyListStore(defaults: listDefaults)
    list.add(MetaItem(id: "tt1", type: "movie", name: "One", poster: "https://p/1.jpg"))
    list.add(MetaItem(id: "tt2", type: "series", name: "Two"))
    list.add(MetaItem(id: "tt1", type: "movie", name: "One again"))
    check(list.items.map(\.id) == ["tt2", "tt1"] && list.items[1].name == "One", "add + duplicate add \(list.items.map(\.id))")
    list.remove("tt2")
    check(!list.contains("tt2") && list.contains("tt1"), "remove")
    let reloaded = MyListStore(defaults: listDefaults).items
    check(reloaded == [SavedTitle(id: "tt1", type: "movie", name: "One", poster: "https://p/1.jpg")]
          && reloaded.first?.meta.poster == "https://p/1.jpg", "JSON round trip \(reloaded)")
    listDefaults.removePersistentDomain(forName: suite)

    // Streams: what the free text says, best first, and the stream that carries on into the next episode
    let stream = { (text: String, hash: String?, group: String?) -> StreamItem in
        StreamItem(addonName: "A", description: text, infoHash: hash, bingeGroup: group)
    }
    let pool2 = [stream("Film.720p.mkv 👤 900 💾 1.2 GB", "a", nil), stream("Film.2160p.mkv 👤 2 💾 40 GB", "b", "g"),
                 stream("Film 4K HDR 👤 40 💾 18.5GB", "c", nil), stream("Film.1080p.mkv 👤 40 💾 700 MB", "d", nil),
                 stream("Direct 1080p", nil, nil), stream("no hints", "e", nil)]
    check(pool2.map(\.quality) == [720, 2160, 2160, 1080, 1080, nil] && pool2.map(\.seeders) == [900, 2, 40, 40, nil, nil],
          "quality + seeders \(pool2.map(\.quality)) \(pool2.map(\.seeders))")
    check(pool2.map(\.size) == ["1.2 GB", "40 GB", "18.5 GB", "700 MB", nil, nil], "size \(pool2.map(\.size))")
    let order = pool2.ranked().map(\.infoHash)
    check(order == ["c", "d", nil, "a", "e", "b"], "ranked: healthy, then quality, then seeders; stable \(order)")
    check(pool2.successor(of: stream("", "D", nil))?.infoHash == "d" && pool2.successor(of: stream("", "zz", "g"))?.infoHash == "b"
          && pool2.successor(of: stream("", nil, nil)) == nil, "successor: same torrent, else same binge group")
    check(pool2[0].playsInApp(torrents: false) == false && StreamItem(addonName: "A", url: "https://x/y.mp4").playsInApp(torrents: false),
          "playsInApp")

    // Catalog paging and search failures
    let asked = Requested()
    client.fetch = { url in
        await asked.add(url.absoluteString)
        if url.host() == "broken" { throw AddonError.http(500) }
        return Data(#"{"metas":[{"id":"tt1","type":"movie","name":"One"}]}"#.utf8)
    }
    _ = try? await client.catalog(meta, meta.manifest.catalogs[0], skip: 100)
    _ = try? await client.catalog(meta, meta.manifest.catalogs[1], search: "a b", skip: 20)
    let askedURLs = await asked.urls
    check(askedURLs == ["https://m/catalog/movie/top/skip=100.json", "https://m/catalog/movie/search/search=a%20b&skip=20.json"],
          "skip urls \(askedURLs)")
    let brokenMeta = Addon(transportURL: "https://broken/manifest.json", manifest: manifest(metaManifest.replacingOccurrences(of: "\"Meta\"", with: "\"Broken\"")))
    let searched = await client.search([meta, brokenMeta], query: "x")
    check(searched.found.map(\.id) == ["tt1"] && searched.failed == ["Broken"], "search: results kept, failures named \(searched.failed)")

    // Resume: next episode, and where a title was left
    let series = decodeMeta(#"{"id":"tt9","type":"series","name":"Show","videos":[{"id":"tt9:0:1","season":0,"episode":1},{"id":"tt9:1:1","season":1,"episode":1},{"id":"tt9:1:2","season":1,"episode":2}]}"#)!
    check(series.route(after: "tt9:1:1")?.videoID == "tt9:1:2" && series.route(after: "tt9:1:1")?.title == "Show · S1E2"
          && series.route(after: "tt9:1:2") == nil && series.route(after: "nope") == nil && series.route.label == nil,
          "next episode; the last one doesn't roll into specials")
    let watchSuite = "freehub-logic-tests-watch"
    let watchDefaults = UserDefaults(suiteName: watchSuite)!
    watchDefaults.removePersistentDomain(forName: watchSuite)
    let watch = WatchStore(defaults: watchDefaults)
    let ep1 = series.route(for: series.sortedVideos[0]), ep2 = series.route(after: "tt9:1:1")!
    watch.record(ep1, positionMs: 60_000, lengthMs: 600_000)
    check(watch["tt9"]?.positionMs == 60_000 && WatchStore(defaults: watchDefaults).items == watch.items, "position kept, survives a reload")
    watch.record(ep1, positionMs: 590_000, lengthMs: 600_000, next: ep2)
    check(watch["tt9"]?.route == ep2 && watch["tt9"]?.positionMs == 0 && watch.items.count == 1, "finished: moves on to the next episode")
    watch.record(ep2, positionMs: 590_000, lengthMs: 600_000)
    check(watch.items.isEmpty, "finished with nothing next: forgotten")
    watchDefaults.removePersistentDomain(forName: watchSuite)

    // fetchAddon rejects non-manifests
    client.fetch = { _ in Data(#"{"foo":1}"#.utf8) }
    do { _ = try await client.fetchAddon("a.com"); check(false, "should throw") }
    catch { check(error as? AddonError == .notManifest, "notManifest") }

    print(failures == 0 ? "All logic checks passed" : "\(failures) check(s) failed")
    exit(failures == 0 ? 0 : 1)
}

actor Gauge {
    var now = 0, peak = 0
    func enter() { now += 1; peak = max(peak, now) }
    func leave() { now -= 1 }
}

actor Requested {
    var urls: [String] = []
    func add(_ s: String) { urls.append(s) }
}

await run()
