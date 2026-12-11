import Foundation

/// A torrent stream as add-ons describe it (Torrentio etc.): an info hash, optionally which file to play.
nonisolated struct TorrentRef: Hashable, Sendable, Identifiable {
    let infoHash: String          // 40 lowercase hex chars (BitTorrent v1)
    var fileIdx: Int?
    var filename: String?
    var trackers: [String]

    /// One torrent can hold many episodes, so the file is part of the identity.
    var id: String { "\(infoHash)/\(fileIdx.map(String.init) ?? filename ?? "")" }

    /// Added to the trackers an add-on lists (often none, or dead ones); DHT alone can be slow to find peers.
    static let fallbackTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker.torrent.eu.org:451/announce",
    ]

    static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "webm", "ts"]

    /// `sources` entries look like `tracker:udp://…` or `dht:<hash>`; only trackers are kept (DHT is always on).
    init?(infoHash: String, fileIdx: Int? = nil, filename: String? = nil, sources: [String] = []) {
        let hash = infoHash.lowercased()
        guard hash.count == 40, hash.allSatisfy(\.isHexDigit) else { return nil }
        self.infoHash = hash
        self.fileIdx = fileIdx
        self.filename = filename
        let listed = sources.compactMap { $0.hasPrefix("tracker:") ? String($0.dropFirst(8)) : nil }
        trackers = listed + Self.fallbackTrackers.filter { !listed.contains($0) }
    }

    var magnet: String {
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? s }
        var m = "magnet:?xt=urn:btih:\(infoHash)"
        if let filename { m += "&dn=\(enc(filename))" }
        for t in trackers { m += "&tr=\(enc(t))" }
        return m
    }
    private static let unreserved = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))

    /// Picks the file to play once the torrent's file list is known:
    /// `fileIdx` if valid, else a file whose name matches `filename`, else the largest video.
    func selectFile(_ files: [(index: Int, path: String, size: Int64)]) -> Int? {
        if let fileIdx, files.contains(where: { $0.index == fileIdx }) { return fileIdx }
        if let filename = filename?.lowercased(),
           let f = files.first(where: { ($0.path as NSString).lastPathComponent.lowercased() == filename }) {
            return f.index
        }
        return files
            .filter { Self.videoExtensions.contains(($0.path as NSString).pathExtension.lowercased()) }
            .max { $0.size < $1.size }?.index
    }
}

nonisolated enum ByteRange {
    /// Pieces covering bytes `range` of a file that starts at `fileOffset` inside the torrent.
    static func pieces(_ range: ClosedRange<Int64>, fileOffset: Int64, pieceLength: Int64) -> ClosedRange<Int> {
        Int((fileOffset + range.lowerBound) / pieceLength)...Int((fileOffset + range.upperBound) / pieceLength)
    }

    /// HTTP `Range` header → byte range of a `size`-byte file. Supports `bytes=a-b`, `bytes=a-`, `bytes=-n`.
    /// No header means the whole file; nil means unsatisfiable (reply 416). Multi-range is not supported.
    static func parse(_ header: String?, size: Int64) -> ClosedRange<Int64>? {
        guard size > 0 else { return nil }
        guard let header else { return 0...(size - 1) }
        let h = header.trimmingCharacters(in: .whitespaces)
        guard h.lowercased().hasPrefix("bytes="), !h.contains(",") else { return nil }
        let spec = h.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard spec.count == 2 else { return nil }
        switch (Int64(spec[0]), Int64(spec[1])) {
        case let (a?, b?) where a <= b && a < size: return a...min(b, size - 1)
        case let (a?, nil) where spec[1].isEmpty && a < size: return a...(size - 1)
        case let (nil, n?) where spec[0].isEmpty && n > 0: return max(0, size - n)...(size - 1)
        default: return nil
        }
    }
}
