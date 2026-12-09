import Foundation

enum VideoSource: Codable, Equatable, Sendable {
    static let allVideosAlbumID = "__all_videos__"

    case folder(bookmarkData: Data, displayName: String)
    case photoAlbum(localIdentifier: String, displayName: String)
    case googleDriveFolder(folderId: String, displayName: String)
    case smbFolder(host: String, share: String, folderPath: String, displayName: String)

    var displayName: String {
        switch self {
        case .folder(_, let name):
            return name
        case .photoAlbum(_, let name):
            return name
        case .googleDriveFolder(_, let name):
            return name
        case .smbFolder(_, _, _, let name):
            return name
        }
    }

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}
