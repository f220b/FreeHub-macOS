import Foundation
import Network
import Synchronization

/// Serves one torrent file to the player at http://127.0.0.1:<port>/<infoHash>/<fileIdx>.<ext>, with HTTP Range
/// support. Requests for bytes not downloaded yet wait for the pieces instead of failing, so the player
/// sees a slow server, not an error. Loopback only: unreachable from the network, and no Local Network prompt.
nonisolated final class LocalStreamServer: Sendable {
    let file: TorrentFile
    private let path: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalStreamServer")
    private let requests = Mutex<[ObjectIdentifier: (task: Task<Void, Never>, conn: NWConnection)]>([:])
    private static let chunk: Int64 = 256 * 1024

    init(file: TorrentFile) throws {
        self.file = file
        path = "/\(file.infoHash)/\(file.file.index).\((file.file.path as NSString).pathExtension.lowercased())"
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    /// Starts listening; returns the URL to give the player.
    func start() async throws -> URL {
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let resumed = Mutex(false)
            let resume: @Sendable (Result<UInt16, any Error>) -> Void = { result in
                if resumed.withLock({ done in defer { done = true }; return !done }) { cont.resume(with: result) }
            }
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let e): resume(.failure(e))
                case .cancelled: resume(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [self] conn in accept(conn) }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// Stops listening and abandons every in-flight request.
    func stop() {
        listener.cancel()
        requests.withLock { open in
            open.values.forEach { $0.task.cancel(); $0.conn.cancel() }
            open.removeAll()
        }
    }

    private func accept(_ conn: NWConnection) {
        let id = ObjectIdentifier(conn)
        let task = Task { [self] in
            await respond(conn)
            conn.cancel()
            _ = requests.withLock { $0.removeValue(forKey: id) }
        }
        requests.withLock { $0[id] = (task, conn) }
        conn.start(queue: queue)
    }

    private func respond(_ conn: NWConnection) async {
        guard let head = await readHead(conn) else { return }
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3 else { return await reply(conn, "400 Bad Request") }
        guard request[0] == "GET" || request[0] == "HEAD" else { return await reply(conn, "405 Method Not Allowed") }
        guard request[1] == path else { return await reply(conn, "404 Not Found") }

        let rangeHeader = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
            .map { String($0.dropFirst(6)) }
        guard let range = ByteRange.parse(rangeHeader, size: file.size) else {
            return await reply(conn, "416 Range Not Satisfiable", extra: "Content-Range: bytes */\(file.size)\r\n")
        }
        PlayTiming.note("\(request[0]) from byte \(range.lowerBound) (\(range.lowerBound * 100 / file.size)% in)")   // where the player reads, and each time it jumps
        let status = rangeHeader == nil ? "200 OK" : "206 Partial Content"
        let contentRange = rangeHeader == nil ? "" : "Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(file.size)\r\n"
        let headers = "HTTP/1.1 \(status)\r\n\(contentRange)Accept-Ranges: bytes\r\nContent-Length: \(range.count)\r\n"
            + "Content-Type: application/octet-stream\r\nConnection: close\r\n\r\n"
        guard await send(conn, Data(headers.utf8)), request[0] == "GET" else { return }

        // The player hangs up on every seek. A remote close only shows up on a pending receive (the
        // connection stays .ready), so race the body against one; whichever ends first stops the other.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.sendBody(conn, range) }
            group.addTask { await self.waitForHangUp(conn) }
            await group.next()
            group.cancelAll()
            conn.cancel()   // completes the pending receive if the body finished first
        }
    }

    private func sendBody(_ conn: NWConnection, _ range: ClosedRange<Int64>) async {
        do {
            var pos = range.lowerBound
            var handle: FileHandle?
            defer { try? handle?.close() }
            while pos <= range.upperBound {
                let end = min(range.upperBound, pos + Self.chunk - 1)
                try await TorrentEngine.shared.waitForBytes(file, pos...end)
                if handle == nil { handle = try FileHandle(forReadingFrom: file.url) }
                try handle!.seek(toOffset: UInt64(pos))
                guard let data = try handle!.read(upToCount: Int(end - pos + 1)), !data.isEmpty,
                      await send(conn, data) else { return }
                PlayTiming.mark("first byte served")
                pos += Int64(data.count)
            }
        } catch {
            return   // cancelled (player hung up / server stopped) or file error: drop the connection
        }
    }

    private func waitForHangUp(_ conn: NWConnection) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in cont.resume() }
        }
    }


    private func reply(_ conn: NWConnection, _ status: String, extra: String = "") async {
        await send(conn, Data("HTTP/1.1 \(status)\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8))
    }

    /// Reads up to the blank line that ends the request headers (16 KB cap).
    private func readHead(_ conn: NWConnection) async -> String? {
        var buffer = Data()
        while buffer.count < 16_384 {
            let (data, done): (Data?, Bool) = await withCheckedContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                    cont.resume(returning: (data, complete || error != nil))
                }
            }
            if let data { buffer.append(data) }
            if let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) {
                return String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            }
            if done { return nil }
        }
        return nil
    }

    @discardableResult
    private func send(_ conn: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { cont.resume(returning: $0 == nil) })
        }
    }
}
