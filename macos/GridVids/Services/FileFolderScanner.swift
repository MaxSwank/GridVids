import Foundation

enum FolderAccessError: LocalizedError {
    case securityScopeDenied
    case folderUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .securityScopeDenied:
            return "Could not access the selected folder. Please select it again."
        case .folderUnavailable(let name):
            return "“\(name)” is unavailable. Reconnect the drive or choose another source."
        }
    }
}

final class FileFolderScanner {
    static let supportedExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv"]

    private var activeScopedURL: URL?

    deinit {
        releaseActiveFolder()
    }

    func createBookmark(for url: URL) throws -> Data {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }

    @discardableResult
    func activateFolder(_ url: URL) -> Bool {
        releaseActiveFolder()
        if url.startAccessingSecurityScopedResource() {
            activeScopedURL = url
            return true
        }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    func releaseActiveFolder() {
        if let activeScopedURL {
            activeScopedURL.stopAccessingSecurityScopedResource()
            self.activeScopedURL = nil
        }
    }

    func scanVideos(in folderURL: URL) async throws -> [VideoItem] {
        try await Task.detached(priority: .userInitiated) {
            try Self.enumerateVideosSync(in: folderURL)
        }.value
    }

    private static func enumerateVideosSync(in folderURL: URL) throws -> [VideoItem] {
        let folderName = folderURL.lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw FolderAccessError.folderUnavailable(folderName)
        }

        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey, .ubiquitousItemDownloadingStatusKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw FolderAccessError.folderUnavailable(folderName)
        }

        var results: [VideoItem] = []
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix("._") { continue }

            let ext = fileURL.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }

            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey])
            guard values?.isRegularFile == true else { continue }

            // Strictly local only: skip un-downloaded iCloud Drive placeholders
            if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
                continue
            }

            results.append(.file(fileURL))
        }

        return results
    }
}
