import AMSMB2
import AVFoundation
import Foundation
import Network
import Observation
import Security

enum SMBDriveError: LocalizedError {
    case invalidHost(String)
    case notConnected
    case connectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost(let host):
            return "Invalid SMB server address: “\(host)”."
        case .notConnected:
            return "Not connected to an SMB share."
        case .connectionFailed(let msg):
            return "SMB error: \(msg)"
        }
    }
}

struct DiscoveredSMBServer: Identifiable, Hashable, Sendable {
    var id: String { "\(name)|\(host)" }
    let name: String
    let host: String
}

struct SMBServerConnection: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(host.lowercased())|\(username.lowercased())" }
    let host: String
    let username: String
    let displayName: String

    var isGuest: Bool {
        username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct SMBShare: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let comment: String
}

struct SMBFolder: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
}

struct SMBFavoriteFolder: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(host.lowercased())|\(share.lowercased())|\(folderPath.lowercased())" }
    let host: String
    let username: String
    let serverDisplayName: String
    let share: String
    let folderPath: String
    let folderName: String

    var connection: SMBServerConnection {
        SMBServerConnection(host: host, username: username, displayName: serverDisplayName)
    }

    var subtitle: String {
        folderPath.isEmpty ? "\(serverDisplayName) • \(share)" : "\(serverDisplayName) • \(share)/\(folderPath)"
    }
}

@MainActor
@Observable
final class SMBDriveService: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private static let keychainService = "com.gridvids.ios.smb"
    private static let savedServersKey = "gridvids.smb.savedServers"
    private static let favoriteFoldersKey = "gridvids.smb.favoriteFolders"
    private static let playableExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private static let maxCacheBytes: Int64 = 300 * 1024 * 1024 // 300 MB rolling cache

    private(set) var isScanningNetwork: Bool = false
    private(set) var discoveredServers: [DiscoveredSMBServer] = []
    private(set) var savedServers: [SMBServerConnection] = []
    private(set) var favoriteFolders: [SMBFavoriteFolder] = []
    private(set) var lastErrorDetail: String?

    @ObservationIgnored private var serviceBrowser: NetServiceBrowser?
    @ObservationIgnored private var resolvingServices: [NetService] = []
    @ObservationIgnored private var scanTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var subnetScanTask: Task<Void, Never>?

    @ObservationIgnored private var activeConnection: SMBServerConnection?
    @ObservationIgnored private var activePassword: String = ""
    @ObservationIgnored private var activeShare: String?
    @ObservationIgnored private var clientPool: [SMB2Manager] = []
    @ObservationIgnored private var nextClientIndex: Int = 0
    @ObservationIgnored private var inFlightDownloads: [String: Task<URL, Error>] = [:]
    @ObservationIgnored private let cacheDirectory: URL
    private static let poolSize = 6

    override init() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GridVidsSMBCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDirectory = dir
        super.init()
        loadSavedServers()
        loadFavoriteFolders()
    }

    func recordPlaybackError(_ message: String) {
        lastErrorDetail = message
    }

    // MARK: - Bonjour + LAN Port-445 SMB Discovery

    func startNetworkScan() {
        stopNetworkScan()
        discoveredServers = []
        isScanningNetwork = true

        // 1. Bonjour _smb._tcp discovery (Macs, NASes, Avahi/Samba)
        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.includesPeerToPeer = true
        serviceBrowser = browser
        browser.searchForServices(ofType: "_smb._tcp.", inDomain: "local.")

        // 2. Fast local /24 subnet TCP port 445 scan (finds Windows PCs & non-Bonjour SMB servers)
        if let localInfo = Self.localWiFiIPv4() {
            let prefix = localInfo.subnetPrefix
            let selfIP = localInfo.ip
            subnetScanTask = Task { [weak self] in
                await Self.scanSubnetPort445(prefix: prefix, excludingIP: selfIP) { foundIP, resolvedName in
                    Task { @MainActor [weak self] in
                        guard let self, self.isScanningNetwork else { return }
                        let display = resolvedName ?? "SMB Device"
                        self.addDiscoveredServer(DiscoveredSMBServer(name: display, host: foundIP))
                    }
                }
                await MainActor.run { [weak self] in
                    self?.stopNetworkScan()
                }
            }
        } else {
            // Fallback timeout if Wi-Fi IPv4 couldn't be determined
            scanTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, let self else { return }
                self.stopNetworkScan()
            }
        }
    }

    func stopNetworkScan() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        subnetScanTask?.cancel()
        subnetScanTask = nil
        serviceBrowser?.stop()
        serviceBrowser?.delegate = nil
        serviceBrowser = nil
        for svc in resolvingServices {
            svc.stop()
            svc.delegate = nil
        }
        resolvingServices.removeAll()
        isScanningNetwork = false
    }

    private func addDiscoveredServer(_ server: DiscoveredSMBServer) {
        if let existingIdx = discoveredServers.firstIndex(where: { $0.host == server.host }) {
            // Upgrade generic "SMB Device" label if Bonjour/DNS later provides a friendly name
            if discoveredServers[existingIdx].name == "SMB Device" && server.name != "SMB Device" {
                discoveredServers[existingIdx] = server
                discoveredServers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            return
        }
        if !discoveredServers.contains(where: { $0.name == server.name && $0.host == server.host }) {
            discoveredServers.append(server)
            discoveredServers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private nonisolated static func localWiFiIPv4() -> (ip: String, subnetPrefix: String)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: (ip: String, subnetPrefix: String)?
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let ip = String(cString: hostname)
            let parts = ip.split(separator: ".")
            guard parts.count == 4 else { continue }
            let prefix = "\(parts[0]).\(parts[1]).\(parts[2])."

            if name == "en0" {
                return (ip, prefix)
            }
            if fallback == nil && name.hasPrefix("en") {
                fallback = (ip, prefix)
            }
        }
        return fallback
    }

    private nonisolated static func scanSubnetPort445(
        prefix: String,
        excludingIP: String,
        onFound: @escaping @Sendable (String, String?) -> Void
    ) async {
        let targets = (1...254).map { "\(prefix)\($0)" }.filter { $0 != excludingIP }
        let maxConcurrency = 48

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < targets.count else { return }
                let ip = targets[nextIndex]
                nextIndex += 1
                group.addTask {
                    if await probeTCPPort445(host: ip, timeoutSeconds: 0.65) {
                        let resolvedName = reverseDNSName(for: ip)
                        onFound(ip, resolvedName)
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, targets.count) {
                enqueueNext()
            }

            for await _ in group {
                enqueueNext()
            }
        }
    }

    private nonisolated static func probeTCPPort445(host: String, timeoutSeconds: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.gridvids.smb.probe.\(host)")
            let connection = NWConnection(host: NWEndpoint.Host(host), port: 445, using: .tcp)
            let lock = NSLock()
            var finished = false

            func finish(_ result: Bool) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(false)
            }
        }
    }

    private nonisolated static func reverseDNSName(for ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }

        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getnameinfo(sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard result == 0 else { return nil }
        let name = String(cString: hostBuffer)
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return name.isEmpty || name == ip ? nil : name
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            service.delegate = self
            self.resolvingServices.append(service)
            service.resolve(withTimeout: 5.0)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Task { @MainActor in
            self.isScanningNetwork = false
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let name = sender.name
        let ipHost = Self.extractIPv4(from: sender.addresses)
        let hostName = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let resolvedHost = ipHost ?? hostName ?? name

        Task { @MainActor in
            let server = DiscoveredSMBServer(name: name, host: resolvedHost)
            self.addDiscoveredServer(server)
            self.resolvingServices.removeAll { $0 === sender }
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let name = sender.name
        Task { @MainActor in
            // Fall back to mDNS .local hostname if address resolution timed out
            let fallbackHost = name.hasSuffix(".local") ? name : "\(name).local"
            let server = DiscoveredSMBServer(name: name, host: fallbackHost)
            self.addDiscoveredServer(server)
            self.resolvingServices.removeAll { $0 === sender }
        }
    }

    private nonisolated static func extractIPv4(from addresses: [Data]?) -> String? {
        guard let addresses else { return nil }
        for data in addresses {
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let family: sa_family_t = data.withUnsafeBytes { ptr in
                guard let addr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                    return sa_family_t(AF_UNSPEC)
                }
                return addr.pointee.sa_family
            }
            guard family == sa_family_t(AF_INET) else { continue }
            let result = data.withUnsafeBytes { ptr -> Int32 in
                guard let addr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return -1 }
                return getnameinfo(addr, socklen_t(data.count), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
            }
            if result == 0 {
                let ip = String(cString: hostname)
                if !ip.isEmpty { return ip }
            }
        }
        return nil
    }

    // MARK: - Saved Servers & Keychain

    func saveServer(_ connection: SMBServerConnection, password: String) {
        savedServers.removeAll { $0.id == connection.id }
        savedServers.insert(connection, at: 0)
        if let data = try? JSONEncoder().encode(savedServers) {
            UserDefaults.standard.set(data, forKey: Self.savedServersKey)
        }
        if password.isEmpty {
            deleteKeychain(account: connection.id)
        } else {
            saveKeychain(account: connection.id, value: password)
        }
    }

    func removeSavedServer(_ connection: SMBServerConnection) {
        savedServers.removeAll { $0.id == connection.id }
        if let data = try? JSONEncoder().encode(savedServers) {
            UserDefaults.standard.set(data, forKey: Self.savedServersKey)
        }
        deleteKeychain(account: connection.id)
    }

    func savedPassword(for connection: SMBServerConnection) -> String {
        loadKeychain(account: connection.id) ?? ""
    }

    private func loadSavedServers() {
        guard let data = UserDefaults.standard.data(forKey: Self.savedServersKey),
              let decoded = try? JSONDecoder().decode([SMBServerConnection].self, from: data) else {
            return
        }
        savedServers = decoded
    }

    // MARK: - Favorite Folders

    func isFavoriteFolder(host: String, share: String, folderPath: String) -> Bool {
        let key = "\(host.lowercased())|\(share.lowercased())|\(folderPath.lowercased())"
        return favoriteFolders.contains { $0.id == key }
    }

    func toggleFavoriteFolder(_ favorite: SMBFavoriteFolder) {
        if let idx = favoriteFolders.firstIndex(where: { $0.id == favorite.id }) {
            favoriteFolders.remove(at: idx)
        } else {
            favoriteFolders.insert(favorite, at: 0)
        }
        persistFavoriteFolders()
    }

    func removeFavoriteFolder(_ favorite: SMBFavoriteFolder) {
        favoriteFolders.removeAll { $0.id == favorite.id }
        persistFavoriteFolders()
    }

    private func persistFavoriteFolders() {
        if let data = try? JSONEncoder().encode(favoriteFolders) {
            UserDefaults.standard.set(data, forKey: Self.favoriteFoldersKey)
        }
    }

    private func loadFavoriteFolders() {
        guard let data = UserDefaults.standard.data(forKey: Self.favoriteFoldersKey),
              let decoded = try? JSONDecoder().decode([SMBFavoriteFolder].self, from: data) else {
            return
        }
        favoriteFolders = decoded
    }

    // MARK: - SMB2 Client Operations

    private func makeClient(host: String, username: String, password: String) throws -> SMB2Manager {
        let trimmedHost = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "smb://", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !trimmedHost.isEmpty,
              let url = URL(string: "smb://\(trimmedHost)") else {
            throw SMBDriveError.invalidHost(host)
        }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential: URLCredential? = cleanUser.isEmpty
            ? nil
            : URLCredential(user: cleanUser, password: password, persistence: .forSession)

        guard let client = SMB2Manager(url: url, credential: credential) else {
            throw SMBDriveError.invalidHost(host)
        }
        return client
    }

    func listShares(host: String, username: String, password: String) async throws -> [SMBShare] {
        let client = try makeClient(host: host, username: username, password: password)
        let rawShares = try await client.listShares(enumerateHidden: false)
        return rawShares
            .filter { !$0.name.hasSuffix("$") }
            .map { SMBShare(name: $0.name, comment: $0.comment) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func listSubfolders(
        host: String,
        username: String,
        password: String,
        share: String,
        path: String
    ) async throws -> [SMBFolder] {
        let client = try makeClient(host: host, username: username, password: password)
        try await client.connectShare(name: share)
        let cleanPath = Self.normalizeSMBPath(path)
        let entries = try await client.contentsOfDirectory(atPath: cleanPath, recursive: false)

        var folders: [SMBFolder] = []
        for entry in entries {
            guard let name = entry[.nameKey] as? String,
                  !name.isEmpty,
                  !name.hasPrefix(".") else { continue }
            let type = entry[.fileResourceTypeKey] as? URLFileResourceType
            guard type == .directory else { continue }
            let childPath = cleanPath.isEmpty ? name : "\(cleanPath)/\(name)"
            folders.append(SMBFolder(name: name, path: childPath))
        }
        return folders.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func connectAndScanVideos(
        connection: SMBServerConnection,
        password: String,
        share: String,
        folderPath: String
    ) async throws -> [VideoItem] {
        clearCache()
        let client = try makeClient(host: connection.host, username: connection.username, password: password)
        try await client.connectShare(name: share)

        activeConnection = connection
        activePassword = password
        activeShare = share
        clientPool = [client]
        nextClientIndex = 0

        let rootPath = Self.normalizeSMBPath(folderPath)
        var results: [VideoItem] = []
        var queue: [String] = [rootPath]
        var visited: Set<String> = []

        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard !visited.contains(current) else { continue }
            visited.insert(current)

            let entries = try await client.contentsOfDirectory(atPath: current, recursive: false)
            for entry in entries {
                guard let name = entry[.nameKey] as? String,
                      !name.isEmpty,
                      !name.hasPrefix(".") else { continue }

                let childPath = current.isEmpty ? name : "\(current)/\(name)"
                let type = entry[.fileResourceTypeKey] as? URLFileResourceType
                if type == .directory {
                    queue.append(childPath)
                } else if Self.isPlayableVideo(name: name) {
                    let size = (entry[.fileSizeKey] as? NSNumber)?.int64Value
                    results.append(.smbFile(path: childPath, name: name, fileSize: size))
                }
            }
        }

        return results
    }

    /// Returns a parallel SMB2Manager connection from a 6-socket pool so concurrent video streams
    /// don't serialize behind a single TCP connection.
    private func acquirePooledClient() async throws -> SMB2Manager {
        guard let connection = activeConnection, let share = activeShare else {
            throw SMBDriveError.notConnected
        }

        if clientPool.count < Self.poolSize {
            if let created = try? makeClient(host: connection.host, username: connection.username, password: activePassword) {
                if (try? await created.connectShare(name: share)) != nil {
                    clientPool.append(created)
                    return created
                }
            }
        }

        if clientPool.isEmpty {
            let created = try makeClient(host: connection.host, username: connection.username, password: activePassword)
            try await created.connectShare(name: share)
            clientPool.append(created)
            return created
        }

        let client = clientPool[nextClientIndex % clientPool.count]
        nextClientIndex = (nextClientIndex + 1) % clientPool.count
        return client
    }

    func streamingAsset(forPath smbPath: String, name: String, fileSize: Int64?) async throws -> AVURLAsset {
        let client = try await acquirePooledClient()

        let rawExt = (name as NSString).pathExtension.lowercased()
        let ext = Self.playableExtensions.contains(rawExt) ? rawExt : "mp4"
        let streamID = "smb-\(UUID().uuidString)"

        let source = ProxyStreamSource(
            knownSize: fileSize,
            contentType: LocalStreamProxy.mimeType(forExtension: ext),
            fetchSize: {
                let attrs = try await client.attributesOfItem(atPath: smbPath)
                if let size = (attrs[.fileSizeKey] as? NSNumber)?.int64Value, size > 0 {
                    return size
                }
                throw SMBDriveError.connectionFailed("Could not determine file size for \(name).")
            },
            fetchRange: { start, endInclusive in
                let range: Range<UInt64> = UInt64(start)..<UInt64(endInclusive + 1)
                return try await client.contents(atPath: smbPath, range: range)
            }
        )

        let proxyURL = try await LocalStreamProxy.shared.register(id: streamID, fileExtension: ext, source: source)
        return AVURLAsset(url: proxyURL, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: false
        ])
    }

    private func downloadToCacheIfNeeded(smbPath: String, name: String) async throws -> URL {
        let rawExt = (name as NSString).pathExtension.lowercased()
        let ext = Self.playableExtensions.contains(rawExt) ? rawExt : "mp4"
        let safeKey = Data(smbPath.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        let trimmedKey = String(safeKey.suffix(80))
        let destinationURL = cacheDirectory.appendingPathComponent("\(trimmedKey).\(ext)")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
           let fileSize = attrs[.size] as? Int64, fileSize > 0 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destinationURL.path)
            return destinationURL
        }

        if let existing = inFlightDownloads[smbPath] {
            return try await existing.value
        }

        let task = Task<URL, Error> {
            try await self.fetchFileToCache(smbPath: smbPath, destinationURL: destinationURL)
        }
        inFlightDownloads[smbPath] = task
        defer { inFlightDownloads[smbPath] = nil }
        return try await task.value
    }

    private func fetchFileToCache(smbPath: String, destinationURL: URL) async throws -> URL {
        let client = try await acquirePooledClient()

        let tempURL = cacheDirectory.appendingPathComponent("dl-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try await client.downloadItem(atPath: smbPath, to: tempURL) { _, _ in
                !Task.isCancelled
            }
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destinationURL.path)
            pruneCacheIfNeeded(keeping: destinationURL)
            lastErrorDetail = nil
            return destinationURL
        } catch {
            lastErrorDetail = error.localizedDescription
            throw error
        }
    }

    func clearCache() {
        inFlightDownloads.values.forEach { $0.cancel() }
        inFlightDownloads.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    private func pruneCacheIfNeeded(keeping protectedURL: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct CachedEntry {
            let url: URL
            let size: Int64
            let modDate: Date
        }

        var entries: [CachedEntry] = []
        var totalBytes: Int64 = 0
        for url in urls {
            if url.pathExtension == "tmp" { continue }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modDate = values?.contentModificationDate ?? .distantPast
            entries.append(CachedEntry(url: url, size: size, modDate: modDate))
            totalBytes += size
        }

        guard totalBytes > Self.maxCacheBytes else { return }

        let targetBytes = Int64(Double(Self.maxCacheBytes) * 0.8)
        for entry in entries.sorted(by: { $0.modDate < $1.modDate }) {
            guard totalBytes > targetBytes else { break }
            if entry.url == protectedURL { continue }
            try? FileManager.default.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }

    private static func normalizeSMBPath(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func isPlayableVideo(name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return playableExtensions.contains(ext)
    }

    // MARK: - Keychain Helpers

    private func saveKeychain(account: String, value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func loadKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
