import Foundation
import Synchronization
import TorrentKit
import os

/// The one file being streamed out of an open torrent.
nonisolated struct TorrentFile: Sendable {
    let torrent: LTTorrent
    let file: LTFile
    let pieceLength: Int64

    var infoHash: String { torrent.infoHash }
    var size: Int64 { file.size }
    var url: URL { URL(fileURLWithPath: torrent.savePath).appendingPathComponent(file.path) }

    func pieces(_ range: ClosedRange<Int64>) -> ClosedRange<Int> {
        ByteRange.pieces(range, fileOffset: file.offset, pieceLength: pieceLength)
    }
}

nonisolated struct TorrentStatus: Sendable {
    var peers: Int             // connected
    var knownPeers = 0         // heard of, connected or not
    var downloadRate: Int      // bytes/s
    var buffered: Double       // 0...1, share of the read-ahead window already downloaded
    var have: [Bool] = []      // the file in equal slices, start to end: true where it is on disk
    var swarm = ""             // for the play log: peers connecting, choking us, sending
}

/// Click-to-first-frame timings, logged once per stage per play. Read them in Console (category "play") or with
/// `log stream --predicate 'category == "play"'`.
nonisolated enum PlayTiming {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FreeHubStream", category: "play")
    private static let state = Mutex<(start: ContinuousClock.Instant, seen: [(stage: String, at: Duration)])>((.now, []))

    /// The user picked a stream: the clock starts.
    static func begin() {
        state.withLock { $0 = (.now, []) }
        mark("click")
    }

    static func mark(_ stage: String) {
        let seen = state.withLock { s -> [(stage: String, at: Duration)]? in
            guard !s.seen.contains(where: { $0.stage == stage }) else { return nil }
            s.seen.append((stage, ContinuousClock.now - s.start))
            return s.seen
        }
        guard let seen, let after = seen.last?.at else { return }
        log.notice("\(stage, privacy: .public) +\(String(format: "%.2f", after / .seconds(1)), privacy: .public) s")
        // The last stage: one line with how long each stage took after the one before it.
        guard stage == "playing" else { return }
        let steps = zip(seen, seen.dropFirst()).map { "\($1.stage) \(String(format: "%.2f", ($1.at - $0.at) / .seconds(1)))" }
        log.notice("summary: \(steps.joined(separator: ", "), privacy: .public); total \(String(format: "%.2f", after / .seconds(1)), privacy: .public) s")
    }

    /// A detail line, as often as it is called: what the swarm was doing between two stages.
    static func note(_ text: String) {
        let after = state.withLock { ContinuousClock.now - $0.start }
        log.notice("  \(text, privacy: .public) +\(String(format: "%.2f", after / .seconds(1)), privacy: .public) s")
    }
}

nonisolated enum TorrentError: LocalizedError, Equatable {
    case noPeers, noVideoFile, notEnoughSpace(needed: Int64), failed(String)

    var errorDescription: String? {
        switch self {
        case .noPeers: "Couldn't find anyone sharing this torrent. Try a stream with more seeders."
        case .noVideoFile: "This torrent doesn't contain a video file."
        case .notEnoughSpace(let n):
            "Not enough free space. This video needs \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file))."
        case .failed(let s): s
        }
    }
}

/// Owns the app's single libtorrent session. Downloads only the chosen file, pieces nearest the playhead first.
actor TorrentEngine {
    static let shared = TorrentEngine()

    static let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Torrents", isDirectory: true)
    private static let uploadLimit: Int32 = 100_000           // bytes/s while watching
    private static let metadataTimeout: Duration = .seconds(30)
    private static let headBytes: Int64 = 10_000_000          // start of file, read first by the player
    private static let tailBytes: Int64 = 2_000_000           // MP4/MKV index often lives at the end
    private static let grace: Duration = .seconds(180)        // how long a closed torrent is kept
    private static let spareSpace: Int64 = 1_000_000_000

    private lazy var session = LTSession(uploadLimit: Self.uploadLimit) { Task { await TorrentEngine.shared.progressed() } }
    private var torrents: [String: LTTorrent] = [:]            // open torrents by info hash
    private var lastPiece: [String: Int] = [:]                 // per info hash: last piece the player asked for
    private var users: [String: Int] = [:]                     // per info hash: players that opened it and haven't closed
    private var slices: [String: [Bool]] = [:]                 // per info hash: `TorrentStatus.have` so far
    private var linger: [String: Task<Void, Never>] = [:]      // per info hash: closed, removed when this fires
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]   // tasks waiting for a piece or a file list

    /// The prioritised window ahead of the playhead: 30 MB, or a sixtieth of the file when that is more (two
    /// minutes of a two-hour film, whatever its bitrate).
    private static func readAhead(_ f: TorrentFile) -> Int64 { max(30_000_000, f.size / 60) }

    /// Creates the session, which starts finding its way into the DHT. Call at launch; the first `open` does it otherwise.
    func warm() { _ = session }

    /// Deletes leftovers from a crash or a killed app. Call at launch.
    nonisolated static func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    /// Adds the torrent, waits for its file list, and starts fetching the chosen file's head and tail.
    func open(_ ref: TorrentRef) async throws -> TorrentFile {
        let dir = Self.cacheDirectory.appendingPathComponent(ref.infoHash, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // A closed torrent that is still kept: this one stays, any other goes now, so it doesn't take bandwidth
        // and disk from what is being watched.
        linger.removeValue(forKey: ref.infoHash)?.cancel()
        for hash in Array(linger.keys) { if let other = torrents[hash] { remove(other) } }
        // Reuse an open torrent: a season pack is one torrent with a file per episode.
        let t: LTTorrent
        if let open = torrents[ref.infoHash] { t = open } else {
            do { t = try session.addMagnet(ref.magnet, savePath: dir.path) }
            catch { throw TorrentError.failed(error.localizedDescription) }
            torrents[ref.infoHash] = t
            PlayTiming.mark("magnet added")
        }
        // Counted, so the player being closed doesn't take the torrent from the one opening its next episode.
        users[ref.infoHash, default: 0] += 1

        let deadline = ContinuousClock.now + Self.metadataTimeout
        var files = t.files
        while files == nil {
            if ContinuousClock.now > deadline || Task.isCancelled {
                release(t)
                throw Task.isCancelled ? CancellationError() : TorrentError.noPeers
            }
            try? await progress(within: .milliseconds(250))
            files = t.files
        }
        PlayTiming.mark("metadata")
        guard let files, let index = ref.selectFile(files.map { ($0.index, $0.path, $0.size) }),
              let chosen = files.first(where: { $0.index == index }) else {
            release(t)
            throw TorrentError.noVideoFile
        }
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free >= chosen.size + Self.spareSpace else {
            release(t)
            throw TorrentError.notEnoughSpace(needed: chosen.size + Self.spareSpace)
        }

        t.selectOnlyFile(chosen.index)
        slices[ref.infoHash] = nil
        lastPiece[ref.infoHash] = nil   // a reopened torrent starts over: its old playhead must not read as a seek
        let f = TorrentFile(torrent: t, file: chosen, pieceLength: Int64(t.pieceLength))
        PlayTiming.note("piece \(f.pieceLength / 1024) KB, file \(f.size / 1_000_000) MB, first chunk needs \(f.pieces(0...min(f.size - 1, 262_143)).count) piece(s)")
        request(f, f.pieces(0...min(f.size - 1, Self.headBytes)), startMs: 0)
        request(f, f.pieces(max(0, f.size - Self.tailBytes)...(f.size - 1)), startMs: 1000)   // wanted soon, but after the first piece
        return f
    }

    /// Suspends until every piece covering `range` is on disk. Also moves the read-ahead window there,
    /// so a seek re-targets the download. Throws CancellationError if the player hangs up.
    func waitForBytes(_ f: TorrentFile, _ range: ClosedRange<Int64>) async throws {
        try alive(f)
        let need = f.pieces(range)
        let window = f.pieces(range.lowerBound...min(f.size - 1, range.lowerBound + Self.readAhead(f)))
        let last = lastPiece[f.infoHash]
        if let last, !(last...(last + window.count)).contains(need.lowerBound) {
            f.torrent.clearPieceDeadlines()   // seek: stop chasing the old position
        }
        lastPiece[f.infoHash] = need.upperBound
        // The server asks chunk by chunk, many chunks to a piece: the window only moves when the playhead reaches
        // a new piece, so it isn't walked again (a blocking call per piece) for every chunk.
        if last != need.upperBound { request(f, window, startMs: 1000) }
        request(f, need, startMs: 0)
        // During a seek the player's old and new connections overlap and each clears the other's deadlines,
        // so keep re-asserting ours while waiting.
        var reassert = ContinuousClock.now + .milliseconds(500)
        while !need.allSatisfy({ f.torrent.havePiece(Int32($0)) }) {
            try await progress(within: .milliseconds(100))
            try alive(f)   // it may have been closed while this waited
            // Re-assert at half a second, then every second: TorrentKit sets the pieces' priority along with
            // the deadline each time, which is what recovers them if the file selection flattened it (see there).
            if ContinuousClock.now >= reassert {
                request(f, window, startMs: 1000)
                request(f, need, startMs: 0)
                reassert = .now + .seconds(1)
            }
        }
        PlayTiming.mark("first piece")
    }

    /// libtorrent finished a piece or got a file list (TorrentKit calls this): everyone waiting looks again.
    func progressed() {
        for waiter in waiters.values { waiter.resume() }
        waiters.removeAll()
    }

    private func wake(_ id: UUID) { waiters.removeValue(forKey: id)?.resume() }

    /// Suspends until libtorrent reports progress. `limit` is the fallback, as long as the polling this replaced, so
    /// a missed alert costs no more than polling did. Throws CancellationError if the task is cancelled.
    private func progress(within limit: Duration) async throws {
        let id = UUID()
        let timeout = Task { try? await Task.sleep(for: limit); wake(id) }
        defer { timeout.cancel() }
        await withTaskCancellationHandler { await park(id) } onCancel: { Task { await self.wake(id) } }
        try Task.checkCancellation()
    }

    /// A method, not a closure inside `progress`: the call hops onto the actor before `waiters` is touched. Written
    /// inline, a Release build ran it off the actor and the runtime aborted ("Incorrect actor executor assumption")
    /// on every torrent play; Debug builds didn't.
    private func park(_ id: UUID) async {
        await withCheckedContinuation { waiters[id] = $0 }
    }

    /// libtorrent throws (and the app dies) on any call to a torrent that has been removed, so nothing may reach
    /// one after `release`.
    private func alive(_ f: TorrentFile) throws {
        guard torrents[f.infoHash] === f.torrent else { throw CancellationError() }
    }

    /// Peers connected so far to a torrent that is still opening; nil before it has been added.
    func peers(_ infoHash: String) -> Int? {
        torrents[infoHash].map { Int($0.status.peers) }
    }

    func status(_ f: TorrentFile) -> TorrentStatus {
        guard torrents[f.infoHash] === f.torrent else { return TorrentStatus(peers: 0, downloadRate: 0, buffered: 0) }
        let s = f.torrent.status
        let from = lastPiece[f.infoHash] ?? 0
        let window = f.pieces(0...min(f.size - 1, Self.readAhead(f))).count
        let to = min(from + window, Int(f.torrent.pieceCount)) - 1
        let have = to < from ? 0 : (from...to).count(where: { f.torrent.havePiece(Int32($0)) })
        // ponytail: one sampled piece per slice, a blocking call each until it is in; read libtorrent's whole
        // piece bitfield in one call when TorrentKit is next rebuilt.
        let all = f.pieces(0...(f.size - 1))
        var on = slices[f.infoHash] ?? Array(repeating: false, count: min(200, all.count))
        for i in on.indices where !on[i] {
            on[i] = f.torrent.havePiece(Int32(all.lowerBound + (i + 1) * all.count / on.count - 1))   // the slice's last piece
        }
        slices[f.infoHash] = on
        return TorrentStatus(peers: Int(s.peers), knownPeers: Int(s.knownPeers), downloadRate: Int(s.downloadRate),
                             buffered: to < from ? 1 : Double(have) / Double(to - from + 1), have: on,
                             swarm: f.torrent.peerSummary + "; " + startProgress(f))
    }

    /// For the play log: how far each of the file's first 18 pieces (the opening read-ahead window) has got, as
    /// "blocks in/blocks+on request", so the bytes that went to none of them can be worked out from the rate.
    private func startProgress(_ f: TorrentFile) -> String {
        let first = f.pieces(0...0).lowerBound
        let each = (first..<min(first + 18, Int(f.torrent.pieceCount))).map {
            f.torrent.pieceProgress(Int32($0)).replacing(" blocks in, ", with: "+").replacing(" on request", with: "")
                .replacing("not started", with: "-")
        }
        return "first pieces: " + each.joined(separator: " ")
    }

    /// The player closed. Once the last one using the torrent has, it is kept for `grace`, still downloading and
    /// uploading, so the next episode of a pack or the same film reopened starts without the wait for the file
    /// list; then it is stopped and its data deleted.
    func close(_ f: TorrentFile) { release(f.torrent, after: Self.grace) }

    private func release(_ t: LTTorrent, after grace: Duration = .zero) {
        let left = (users[t.infoHash] ?? 1) - 1
        users[t.infoHash] = left > 0 ? left : nil
        guard left <= 0 else { return }
        guard grace > .zero else { return remove(t) }
        linger[t.infoHash] = Task {
            try? await Task.sleep(for: grace)
            if !Task.isCancelled { remove(t) }
        }
    }

    private func remove(_ t: LTTorrent) {
        linger.removeValue(forKey: t.infoHash)?.cancel()
        session.remove(t, deleteFiles: true)
        torrents[t.infoHash] = nil
        lastPiece[t.infoHash] = nil
        slices[t.infoHash] = nil
        try? FileManager.default.removeItem(at: Self.cacheDirectory.appendingPathComponent(t.infoHash))
    }

    /// Deadlines staggered 200 ms apart so pieces arrive roughly in play order.
    private func request(_ f: TorrentFile, _ pieces: ClosedRange<Int>, startMs: Int) {
        for (i, p) in pieces.enumerated() where !f.torrent.havePiece(Int32(p)) {
            f.torrent.setPieceDeadline(Int32(p), milliseconds: Int32(startMs + i * 200))
        }
    }
}
