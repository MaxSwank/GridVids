import AuthenticationServices
import AVFoundation
import CryptoKit
import Foundation
import Security
import UIKit

enum GoogleDriveError: LocalizedError {
    case missingClientID
    case cancelled
    case invalidCallback
    case authFailed(String)
    case notSignedIn
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Google OAuth Client ID is not configured in Info.plist (GIDClientID)."
        case .cancelled:
            return "Sign-in was cancelled."
        case .invalidCallback:
            return "Invalid OAuth callback URL."
        case .authFailed(let msg):
            return "Google sign-in failed: \(msg)"
        case .notSignedIn:
            return "Please sign in to Google Drive first."
        case .apiError(let msg):
            return "Google Drive error: \(msg)"
        }
    }
}

struct GoogleDriveFolder: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
}

@MainActor
final class GoogleDriveService: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static let keychainService = "com.gridvids.ios.googledrive"
    private static let accessTokenAccount = "access_token"
    private static let refreshTokenAccount = "refresh_token"
    private static let expiryAccount = "token_expiry"
    private static let favoriteFoldersKey = "gridvids.gdrive.favoriteFolders"

    private static let playableExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private static let maxCacheBytes: Int64 = 300 * 1024 * 1024 // 300 MB rolling cache

    private var activeAuthSession: ASWebAuthenticationSession?
    private var activeRefreshTask: Task<String, Error>?
    private var inFlightDownloads: [String: Task<URL, Error>] = [:]
    private(set) var lastErrorDetail: String?

    func recordPlaybackError(_ message: String) {
        lastErrorDetail = message
    }

    // MARK: - Favorite Folders

    func loadFavoriteFolders() -> [GoogleDriveFolder] {
        guard let data = UserDefaults.standard.data(forKey: Self.favoriteFoldersKey),
              let decoded = try? JSONDecoder().decode([GoogleDriveFolder].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    func toggleFavoriteFolder(_ folder: GoogleDriveFolder) -> [GoogleDriveFolder] {
        var list = loadFavoriteFolders()
        if let idx = list.firstIndex(where: { $0.id == folder.id }) {
            list.remove(at: idx)
        } else {
            list.insert(folder, at: 0)
        }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.favoriteFoldersKey)
        }
        return list
    }

    @discardableResult
    func removeFavoriteFolder(_ folder: GoogleDriveFolder) -> [GoogleDriveFolder] {
        var list = loadFavoriteFolders()
        list.removeAll { $0.id == folder.id }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.favoriteFoldersKey)
        }
        return list
    }

    private lazy var cacheDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GridVidsDriveCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    var clientID: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.contains("YOUR_IOS_CLIENT_ID") {
            return ""
        }
        return raw
    }

    var isConfigured: Bool {
        !clientID.isEmpty
    }

    var callbackScheme: String {
        // Reversed iOS client ID: "12345-abc.apps.googleusercontent.com" -> "com.googleusercontent.apps.12345-abc"
        let parts = clientID.split(separator: ".")
        guard parts.count >= 4 else { return "" }
        return parts.reversed().joined(separator: ".")
    }

    var isSignedIn: Bool {
        loadKeychain(account: Self.refreshTokenAccount) != nil ||
        loadKeychain(account: Self.accessTokenAccount) != nil
    }

    // MARK: - ASWebAuthenticationPresentationContextProviding

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    // MARK: - OAuth Sign-In / Sign-Out

    func signIn() async throws {
        guard isConfigured else {
            throw GoogleDriveError.missingClientID
        }

        let scheme = callbackScheme
        let redirectURI = "\(scheme):/oauth2redirect"
        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.codeChallenge(for: codeVerifier)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.readonly"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            throw GoogleDriveError.authFailed("Could not build auth URL.")
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: scheme
            ) { url, error in
                self.activeAuthSession = nil
                if let error = error as? ASWebAuthenticationSessionError,
                   error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleDriveError.cancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: GoogleDriveError.authFailed(error.localizedDescription))
                    return
                }
                guard let url else {
                    continuation.resume(throwing: GoogleDriveError.invalidCallback)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeAuthSession = session
            if !session.start() {
                self.activeAuthSession = nil
                continuation.resume(throwing: GoogleDriveError.authFailed("Failed to start authentication session."))
            }
        }

        guard let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
              let code = queryItems.first(where: { $0.name == "code" })?.value else {
            let errParam = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "error" })?.value
            throw GoogleDriveError.authFailed(errParam ?? "No authorization code returned.")
        }

        try await exchangeCodeForTokens(code: code, codeVerifier: codeVerifier, redirectURI: redirectURI)
    }

    func signOut() {
        deleteKeychain(account: Self.accessTokenAccount)
        deleteKeychain(account: Self.refreshTokenAccount)
        deleteKeychain(account: Self.expiryAccount)
        clearCache()
    }

    func clearCache() {
        inFlightDownloads.values.forEach { $0.cancel() }
        inFlightDownloads.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    private func exchangeCodeForTokens(code: String, codeVerifier: String, redirectURI: String) async throws {
        let params: [String: String] = [
            "client_id": clientID,
            "code": code,
            "code_verifier": codeVerifier,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code"
        ]
        try await requestTokens(bodyParams: params)
    }

    private func refreshAccessToken(refreshToken: String) async throws -> String {
        let params: [String: String] = [
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        try await requestTokens(bodyParams: params)
        guard let token = loadKeychain(account: Self.accessTokenAccount) else {
            throw GoogleDriveError.notSignedIn
        }
        return token
    }

    private static let formURLEncodedAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    private func requestTokens(bodyParams: [String: String]) async throws {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyParams
            .map { key, val in
                let k = key.addingPercentEncoding(withAllowedCharacters: Self.formURLEncodedAllowed) ?? key
                let v = val.addingPercentEncoding(withAllowedCharacters: Self.formURLEncodedAllowed) ?? val
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveError.authFailed("Invalid response from Google.")
        }

        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GoogleDriveError.authFailed(msg)
        }

        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        saveKeychain(account: Self.accessTokenAccount, value: decoded.access_token)
        if let refresh = decoded.refresh_token, !refresh.isEmpty {
            saveKeychain(account: Self.refreshTokenAccount, value: refresh)
        }
        let expiryTimestamp = Date().timeIntervalSince1970 + TimeInterval(max(60, decoded.expires_in - 60))
        saveKeychain(account: Self.expiryAccount, value: String(expiryTimestamp))
    }

    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard isConfigured else {
            throw GoogleDriveError.missingClientID
        }

        if !forceRefresh,
           let token = loadKeychain(account: Self.accessTokenAccount),
           let expiryStr = loadKeychain(account: Self.expiryAccount),
           let expiry = TimeInterval(expiryStr),
           Date().timeIntervalSince1970 < expiry {
            return token
        }

        if let existing = activeRefreshTask {
            return try await existing.value
        }

        guard let refreshToken = loadKeychain(account: Self.refreshTokenAccount) else {
            throw GoogleDriveError.notSignedIn
        }

        let task = Task<String, Error> {
            try await self.refreshAccessToken(refreshToken: refreshToken)
        }
        activeRefreshTask = task
        defer { activeRefreshTask = nil }
        return try await task.value
    }

    // MARK: - Drive API Queries

    func listFolders(parentId: String = "root") async throws -> [GoogleDriveFolder] {
        let token = try await validAccessToken()
        let query = "'\(parentId)' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false"
        var folders: [GoogleDriveFolder] = []
        var pageToken: String?

        repeat {
            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name)"),
                URLQueryItem(name: "orderBy", value: "name_natural"),
                URLQueryItem(name: "pageSize", value: "100"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let pageToken {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = items

            var request = URLRequest(url: components.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let msg = String(data: data, encoding: .utf8) ?? "Request failed"
                throw GoogleDriveError.apiError(msg)
            }

            let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            folders.append(contentsOf: decoded.files.map { GoogleDriveFolder(id: $0.id, name: $0.name) })
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return folders
    }

    func listVideosRecursively(in folderId: String) async throws -> [VideoItem] {
        let token = try await validAccessToken()
        var results: [VideoItem] = []
        var queue: [String] = [folderId]
        var visited: Set<String> = []

        while !queue.isEmpty {
            let currentFolder = queue.removeFirst()
            guard !visited.contains(currentFolder) else { continue }
            visited.insert(currentFolder)

            let query = "'\(currentFolder)' in parents and trashed = false"
            var pageToken: String?

            repeat {
                var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
                var items = [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size)"),
                    URLQueryItem(name: "pageSize", value: "200"),
                    URLQueryItem(name: "supportsAllDrives", value: "true"),
                    URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
                ]
                if let pageToken {
                    items.append(URLQueryItem(name: "pageToken", value: pageToken))
                }
                components.queryItems = items

                var request = URLRequest(url: components.url!)
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let msg = String(data: data, encoding: .utf8) ?? "Request failed"
                    throw GoogleDriveError.apiError(msg)
                }

                let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
                for file in decoded.files {
                    if file.mimeType == "application/vnd.google-apps.folder" {
                        queue.append(file.id)
                    } else if Self.isPlayableVideo(name: file.name, mimeType: file.mimeType) {
                        let size = file.size.flatMap { Int64($0) }
                        results.append(.googleDriveFile(fileId: file.id, name: file.name, fileSize: size))
                    }
                }
                pageToken = decoded.nextPageToken
            } while pageToken != nil
        }

        return results
    }

    func streamingAsset(forFileId fileId: String, name: String, fileSize: Int64?) async throws -> AVURLAsset {
        // Verify we have a valid token up front before registering the proxy stream
        _ = try await validAccessToken()

        let rawExt = (name as NSString).pathExtension.lowercased()
        let ext = Self.playableExtensions.contains(rawExt) ? rawExt : "mp4"
        let streamID = "gdrive-\(UUID().uuidString)"
        let mediaURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?alt=media&supportsAllDrives=true&acknowledgeAbuse=true")!
        let metaURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?fields=size&supportsAllDrives=true")!

        let source = ProxyStreamSource(
            knownSize: fileSize,
            contentType: LocalStreamProxy.mimeType(forExtension: ext),
            fetchSize: { [weak self] in
                guard let self else { throw GoogleDriveError.notSignedIn }
                let token = try await self.validAccessToken()
                var req = URLRequest(url: metaURL)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw GoogleDriveError.apiError("Could not read file size.")
                }
                struct SizeResp: Decodable { let size: String? }
                if let decoded = try? JSONDecoder().decode(SizeResp.self, from: data),
                   let str = decoded.size, let val = Int64(str), val > 0 {
                    return val
                }
                throw GoogleDriveError.apiError("File size unavailable.")
            },
            fetchRange: { [weak self] start, endInclusive in
                guard let self else { throw GoogleDriveError.notSignedIn }
                for attempt in 0..<2 {
                    let token = try await self.validAccessToken(forceRefresh: attempt > 0)
                    var req = URLRequest(url: mediaURL)
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    req.setValue("bytes=\(start)-\(endInclusive)", forHTTPHeaderField: "Range")
                    req.timeoutInterval = 20

                    let (data, response) = try await URLSession.shared.data(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw GoogleDriveError.apiError("Invalid response.")
                    }
                    if http.statusCode == 401 && attempt == 0 {
                        continue
                    }
                    guard http.statusCode == 206 || http.statusCode == 200 else {
                        let body = String(data: data.prefix(250), encoding: .utf8) ?? ""
                        let msg = "HTTP \(http.statusCode)\(body.isEmpty ? "" : ": \(body)")"
                        await self.recordPlaybackError(msg)
                        throw GoogleDriveError.apiError(msg)
                    }
                    return data
                }
                throw GoogleDriveError.apiError("Unauthorized (HTTP 401).")
            }
        )

        let proxyURL = try await LocalStreamProxy.shared.register(id: streamID, fileExtension: ext, source: source)
        return AVURLAsset(url: proxyURL, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: false
        ])
    }

    private func downloadToCacheIfNeeded(fileId: String, name: String) async throws -> URL {
        let rawExt = (name as NSString).pathExtension.lowercased()
        let ext = Self.playableExtensions.contains(rawExt) ? rawExt : "mp4"
        let safeID = fileId.replacingOccurrences(of: "/", with: "_")
        let destinationURL = cacheDirectory.appendingPathComponent("\(safeID).\(ext)")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
           let fileSize = attrs[.size] as? Int64, fileSize > 0 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destinationURL.path)
            return destinationURL
        }

        if let existing = inFlightDownloads[fileId] {
            return try await existing.value
        }

        let task = Task<URL, Error> {
            try await self.fetchFileToCache(fileId: fileId, destinationURL: destinationURL)
        }
        inFlightDownloads[fileId] = task
        defer { inFlightDownloads[fileId] = nil }
        return try await task.value
    }

    private func fetchFileToCache(fileId: String, destinationURL: URL) async throws -> URL {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?alt=media&supportsAllDrives=true&acknowledgeAbuse=true")!

        for attempt in 0..<2 {
            let token = try await validAccessToken(forceRefresh: attempt > 0)
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 120

            let (tempURL, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tempURL)
                let msg = "Invalid response while downloading video."
                lastErrorDetail = msg
                throw GoogleDriveError.apiError(msg)
            }

            if http.statusCode == 401 && attempt == 0 {
                try? FileManager.default.removeItem(at: tempURL)
                continue
            }

            guard (200..<300).contains(http.statusCode) else {
                let body = (try? Data(contentsOf: tempURL)).flatMap { String(data: $0.prefix(300), encoding: .utf8) } ?? ""
                try? FileManager.default.removeItem(at: tempURL)
                let msg = "HTTP \(http.statusCode)\(body.isEmpty ? "" : ": \(body)")"
                lastErrorDetail = msg
                throw GoogleDriveError.apiError(msg)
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
        }

        let msg = "Unauthorized (HTTP 401) downloading video from Google Drive."
        lastErrorDetail = msg
        throw GoogleDriveError.apiError(msg)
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
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modDate = values?.contentModificationDate ?? .distantPast
            entries.append(CachedEntry(url: url, size: size, modDate: modDate))
            totalBytes += size
        }

        guard totalBytes > Self.maxCacheBytes else { return }

        // Evict oldest files first until under 80% of the cap
        let targetBytes = Int64(Double(Self.maxCacheBytes) * 0.8)
        for entry in entries.sorted(by: { $0.modDate < $1.modDate }) {
            guard totalBytes > targetBytes else { break }
            if entry.url == protectedURL { continue }
            try? FileManager.default.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }

    private static func isPlayableVideo(name: String, mimeType: String?) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if playableExtensions.contains(ext) {
            return true
        }
        if let mimeType {
            return mimeType == "video/mp4" || mimeType == "video/quicktime" || mimeType == "video/x-m4v"
        }
        return false
    }

    // MARK: - PKCE Helpers

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func codeChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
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

private struct TokenResponse: Decodable {
    let access_token: String
    let expires_in: Int
    let refresh_token: String?
}

private struct DriveFileListResponse: Decodable {
    let nextPageToken: String?
    let files: [DriveFileEntry]
}

private struct DriveFileEntry: Decodable {
    let id: String
    let name: String
    let mimeType: String?
    let size: String?
}
