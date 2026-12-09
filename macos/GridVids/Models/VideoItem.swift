import Foundation

enum VideoItem: Identifiable, Hashable, Sendable {
    case file(URL)
    case photoAsset(localIdentifier: String)
    case googleDriveFile(fileId: String, name: String, fileSize: Int64? = nil)
    case smbFile(path: String, name: String, fileSize: Int64? = nil)

    var id: String {
        switch self {
        case .file(let url):
            return "file:\(url.standardizedFileURL.path)"
        case .photoAsset(let localIdentifier):
            return "photo:\(localIdentifier)"
        case .googleDriveFile(let fileId, _, _):
            return "gdrive:\(fileId)"
        case .smbFile(let path, _, _):
            return "smb:\(path)"
        }
    }

    var displayName: String {
        switch self {
        case .file(let url):
            return url.lastPathComponent
        case .photoAsset(let localIdentifier):
            return localIdentifier
        case .googleDriveFile(_, let name, _):
            return name
        case .smbFile(_, let name, _):
            return name
        }
    }
}
