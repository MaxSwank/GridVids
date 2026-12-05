import Foundation

enum VideoItem: Identifiable, Hashable, Sendable {
    case file(URL)
    case photoAsset(localIdentifier: String)
    case googleDriveFile(fileId: String, name: String)

    var id: String {
        switch self {
        case .file(let url):
            return "file:\(url.standardizedFileURL.path)"
        case .photoAsset(let localIdentifier):
            return "photo:\(localIdentifier)"
        case .googleDriveFile(let fileId, _):
            return "gdrive:\(fileId)"
        }
    }

    var displayName: String {
        switch self {
        case .file(let url):
            return url.lastPathComponent
        case .photoAsset(let localIdentifier):
            return localIdentifier
        case .googleDriveFile(_, let name):
            return name
        }
    }
}
