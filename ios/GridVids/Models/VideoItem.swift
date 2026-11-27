import Foundation

enum VideoItem: Identifiable, Hashable, Sendable {
    case file(URL)
    case photoAsset(localIdentifier: String)

    var id: String {
        switch self {
        case .file(let url):
            return "file:\(url.standardizedFileURL.path)"
        case .photoAsset(let localIdentifier):
            return "photo:\(localIdentifier)"
        }
    }

    var displayName: String {
        switch self {
        case .file(let url):
            return url.lastPathComponent
        case .photoAsset(let localIdentifier):
            return localIdentifier
        }
    }
}
