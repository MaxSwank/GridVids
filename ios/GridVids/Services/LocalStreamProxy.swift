import Foundation
import Network

struct ProxyStreamSource: Sendable {
    let knownSize: Int64?
    let contentType: String
    let fetchSize: @Sendable () async throws -> Int64
    let fetchRange: @Sendable (_ start: Int64, _ endInclusive: Int64) async throws -> Data
}

/// Lightweight local HTTP/1.1 byte-range server on 127.0.0.1 so AVPlayer can stream
/// SMB and Google Drive videos instantaneously with random-start seeking and zero full-file downloads.
final class LocalStreamProxy: @unchecked Sendable {
    static let shared = LocalStreamProxy()

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.gridvids.localproxy.listener")
    private let connectionQueue = DispatchQueue(label: "com.gridvids.localproxy.conn", attributes: .concurrent)

    private var listener: NWListener?
    private var port: UInt16 = 0
    private var sources: [String: ProxyStreamSource] = [:]
    private var cachedSizes: [String: Int64] = [:]
    /// Caches small metadata/moov probe reads (<= 256 KB) so AVPlayer's repeated header probes return in 0ms.
    private var smallChunkCache: [String: Data] = [:]
    private var startWaiters: [CheckedContinuation<UInt16, Error>] = []

    private init() {}

    func register(id: String, fileExtension: String, source: ProxyStreamSource) async throws -> URL {
        let activePort = try await ensureStarted()
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension.lowercased()
        let key = "\(id).\(ext)"

        lock.lock()
        sources[key] = source
        if let known = source.knownSize, known > 0 {
            cachedSizes[key] = known
        }
        // Keep registry bounded
        if sources.count > 400 {
            sources.removeAll()
            cachedSizes.removeAll()
            smallChunkCache.removeAll()
            sources[key] = source
            if let known = source.knownSize, known > 0 {
                cachedSizes[key] = known
            }
        }
        lock.unlock()

        return URL(string: "http://127.0.0.1:\(activePort)/\(key)")!
    }

    private func ensureStarted() async throws -> UInt16 {
        lock.lock()
        if port != 0, listener != nil {
            let currentPort = port
            lock.unlock()
            return currentPort
        }
        lock.unlock()

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if port != 0, listener != nil {
                let currentPort = port
                lock.unlock()
                continuation.resume(returning: currentPort)
                return
            }

            startWaiters.append(continuation)
            guard listener == nil else {
                lock.unlock()
                return
            }

            do {
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
                let newListener = try NWListener(using: params)
                self.listener = newListener
                lock.unlock()

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let boundPort = newListener.port?.rawValue ?? 0
                        self.lock.lock()
                        self.port = boundPort
                        let waiters = self.startWaiters
                        self.startWaiters.removeAll()
                        self.lock.unlock()
                        for w in waiters {
                            w.resume(returning: boundPort)
                        }
                    case .failed(let error):
                        self.lock.lock()
                        self.listener = nil
                        self.port = 0
                        let waiters = self.startWaiters
                        self.startWaiters.removeAll()
                        self.lock.unlock()
                        for w in waiters {
                            w.resume(throwing: error)
                        }
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }

                newListener.start(queue: listenerQueue)
            } catch {
                let waiters = startWaiters
                startWaiters.removeAll()
                lock.unlock()
                for w in waiters {
                    w.resume(throwing: error)
                }
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: connectionQueue)
        receiveHTTPRequest(on: connection, accumulated: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let data {
                buffer.append(data)
            }

            if let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer.subdata(in: 0..<headerEnd.lowerBound)
                let headerText = String(data: headerData, encoding: .utf8) ?? ""
                Task {
                    await self.processRequest(headerText: headerText, connection: connection)
                }
            } else if isComplete || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, accumulated: buffer)
            }
        }
    }

    private func processRequest(headerText: String, connection: NWConnection) async {
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(status: "400 Bad Request", connection: connection)
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleResponse(status: "400 Bad Request", connection: connection)
            return
        }

        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1])
        let key = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .components(separatedBy: "?").first ?? ""

        lock.lock()
        let source = sources[key]
        let existingSize = cachedSizes[key]
        lock.unlock()

        guard let source else {
            sendSimpleResponse(status: "404 Not Found", connection: connection)
            return
        }

        var rangeHeader: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let totalSize: Int64
        if let existingSize, existingSize > 0 {
            totalSize = existingSize
        } else {
            do {
                let fetched = try await source.fetchSize()
                guard fetched > 0 else {
                    sendSimpleResponse(status: "404 Not Found", connection: connection)
                    return
                }
                lock.lock()
                cachedSizes[key] = fetched
                lock.unlock()
                totalSize = fetched
            } catch {
                sendSimpleResponse(status: "502 Bad Gateway", connection: connection)
                return
            }
        }

        let (start, endInclusive, isPartial) = Self.parseRange(header: rangeHeader, totalSize: totalSize)
        guard start >= 0, start <= endInclusive, endInclusive < totalSize else {
            sendSimpleResponse(status: "416 Range Not Satisfiable", connection: connection)
            return
        }

        let contentLength = endInclusive - start + 1
        var headers = isPartial
            ? "HTTP/1.1 206 Partial Content\r\n"
            : "HTTP/1.1 200 OK\r\n"
        headers += "Content-Type: \(source.contentType)\r\n"
        headers += "Accept-Ranges: bytes\r\n"
        headers += "Content-Length: \(contentLength)\r\n"
        if isPartial {
            headers += "Content-Range: bytes \(start)-\(endInclusive)/\(totalSize)\r\n"
        }
        headers += "Connection: close\r\n\r\n"

        guard await sendData(Data(headers.utf8), on: connection) else {
            connection.cancel()
            return
        }

        if method == "HEAD" {
            connection.cancel()
            return
        }

        // Stream requested range in 2 MB chunks (4x fewer SMB/HTTP round-trips)
        // and cache small <= 256 KB metadata/moov probes in memory for instant repeat reads.
        let chunkSize: Int64 = 2 * 1024 * 1024
        var cursor = start
        while cursor <= endInclusive {
            if connection.state == .cancelled { break }
            let chunkEnd = min(cursor + chunkSize - 1, endInclusive)
            let requestedLen = chunkEnd - cursor + 1
            let cacheKey = "\(key):\(cursor)-\(chunkEnd)"

            if requestedLen <= 256 * 1024 {
                lock.lock()
                let cached = smallChunkCache[cacheKey]
                lock.unlock()
                if let cached {
                    let sent = await sendData(cached, on: connection)
                    if !sent { break }
                    cursor += Int64(cached.count)
                    continue
                }
            }

            do {
                let chunk = try await source.fetchRange(cursor, chunkEnd)
                if chunk.isEmpty { break }
                if requestedLen <= 256 * 1024 {
                    lock.lock()
                    if smallChunkCache.count > 200 {
                        smallChunkCache.removeAll()
                    }
                    smallChunkCache[cacheKey] = chunk
                    lock.unlock()
                }
                let sent = await sendData(chunk, on: connection)
                if !sent { break }
                cursor += Int64(chunk.count)
            } catch {
                break
            }
        }

        connection.cancel()
    }

    private func sendSimpleResponse(status: String, connection: NWConnection) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func sendData(_ data: Data, on connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static func parseRange(header: String?, totalSize: Int64) -> (Int64, Int64, Bool) {
        guard let header, header.lowercased().hasPrefix("bytes=") else {
            return (0, totalSize - 1, false)
        }
        let spec = header.dropFirst(6).components(separatedBy: ",").first ?? ""
        let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else {
            return (0, totalSize - 1, false)
        }

        let startStr = bounds[0].trimmingCharacters(in: .whitespaces)
        let endStr = bounds[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty, let suffix = Int64(endStr), suffix > 0 {
            let start = max(0, totalSize - suffix)
            return (start, totalSize - 1, true)
        }

        guard let start = Int64(startStr) else {
            return (0, totalSize - 1, false)
        }
        let end = endStr.isEmpty ? (totalSize - 1) : min(Int64(endStr) ?? (totalSize - 1), totalSize - 1)
        return (start, end, true)
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mov": return "video/quicktime"
        case "m4v": return "video/x-m4v"
        default: return "video/mp4"
        }
    }
}
