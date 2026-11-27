import AVFoundation
import Foundation
import Photos

struct PhotoAlbumOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let videoCount: Int
}

enum PhotoLibraryError: LocalizedError {
    case permissionDenied
    case assetNotFound
    case iCloudOnly
    case timedOut
    case failedToLoadVideo

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Photos access is denied. Enable it in Settings → Privacy & Security → Photos."
        case .assetNotFound:
            return "The selected photo video could not be found."
        case .iCloudOnly:
            return "Video is stored in iCloud and not downloaded locally."
        case .timedOut:
            return "Timed out loading video from Photos library."
        case .failedToLoadVideo:
            return "Could not load video from Photos library."
        }
    }
}

final class PhotoLibraryService {
    func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAuthorization() async -> PHAuthorizationStatus {
        let current = authorizationStatus()
        if current == .authorized || current == .limited {
            return current
        }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func fetchAlbums() async -> [PhotoAlbumOption] {
        await Task.detached(priority: .userInitiated) {
            let videoOptions = PHFetchOptions()
            videoOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)

            var options: [PhotoAlbumOption] = []

            let allVideosCount = PHAsset.fetchAssets(with: .video, options: nil).count
            options.append(PhotoAlbumOption(
                id: VideoSource.allVideosAlbumID,
                title: "All Videos",
                videoCount: allVideosCount
            ))

            let favoritesResult = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: .smartAlbumFavorites,
                options: nil
            )
            favoritesResult.enumerateObjects { collection, _, _ in
                let count = PHAsset.fetchAssets(in: collection, options: videoOptions).count
                if count > 0 {
                    options.append(PhotoAlbumOption(
                        id: collection.localIdentifier,
                        title: collection.localizedTitle ?? "Favorites",
                        videoCount: count
                    ))
                }
            }

            var userAlbums: [PhotoAlbumOption] = []
            let userCollections = PHAssetCollection.fetchAssetCollections(
                with: .album,
                subtype: .any,
                options: nil
            )
            userCollections.enumerateObjects { collection, _, _ in
                let count = PHAsset.fetchAssets(in: collection, options: videoOptions).count
                if count > 0 {
                    userAlbums.append(PhotoAlbumOption(
                        id: collection.localIdentifier,
                        title: collection.localizedTitle ?? "Untitled Album",
                        videoCount: count
                    ))
                }
            }

            userAlbums.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            options.append(contentsOf: userAlbums)
            return options
        }.value
    }

    func fetchVideos(inAlbumID albumID: String) async -> [VideoItem] {
        // 1. Collect candidate PHAssets synchronously off the main thread
        let assets: [PHAsset] = await Task.detached(priority: .userInitiated) {
            let fetchResult: PHFetchResult<PHAsset>

            if albumID == VideoSource.allVideosAlbumID {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                options.includeAssetSourceTypes = [.typeUserLibrary, .typeiTunesSynced]
                fetchResult = PHAsset.fetchAssets(with: .video, options: options)
            } else {
                let collections = PHAssetCollection.fetchAssetCollections(
                    withLocalIdentifiers: [albumID],
                    options: nil
                )
                guard let collection = collections.firstObject else {
                    return []
                }
                let options = PHFetchOptions()
                options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
                options.includeAssetSourceTypes = [.typeUserLibrary, .typeiTunesSynced]
                fetchResult = PHAsset.fetchAssets(in: collection, options: options)
            }

            var collected: [PHAsset] = []
            collected.reserveCapacity(fetchResult.count)
            fetchResult.enumerateObjects { asset, _, _ in
                collected.append(asset)
            }
            return collected
        }.value

        guard !assets.isEmpty else { return [] }

        // 2. Filter to strictly locally stored videos using bounded concurrent checks (no iCloud downloads)
        let maxConcurrency = 16
        var localItems: [VideoItem] = []
        localItems.reserveCapacity(assets.count)

        await withTaskGroup(of: VideoItem?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < assets.count else { return }
                let asset = assets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let isLocal = await Self.isVideoLocallyAvailable(asset)
                    return isLocal ? .photoAsset(localIdentifier: asset.localIdentifier) : nil
                }
            }

            for _ in 0..<min(maxConcurrency, assets.count) {
                enqueueNext()
            }

            for await result in group {
                if let item = result {
                    localItems.append(item)
                }
                enqueueNext()
            }
        }

        return localItems
    }

    private static func isVideoLocallyAvailable(_ asset: PHAsset) async -> Bool {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            options.version = .current

            let lock = NSLock()
            var hasResumed = false
            var requestID: PHImageRequestID = PHInvalidImageRequestID

            func finish(_ isLocal: Bool) {
                lock.lock()
                guard !hasResumed else {
                    lock.unlock()
                    return
                }
                hasResumed = true
                let idToCancel = requestID
                lock.unlock()

                if !isLocal && idToCancel != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(idToCancel)
                }
                continuation.resume(returning: isLocal)
            }

            let id = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if avAsset != nil {
                    finish(true)
                    return
                }
                let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                if isInCloud {
                    finish(false)
                    return
                }
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded {
                    return
                }
                finish(false)
            }

            lock.lock()
            requestID = id
            let alreadyDone = hasResumed
            lock.unlock()

            if !alreadyDone {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.5) {
                    finish(false)
                }
            }
        }
    }

    func loadLocalAVAsset(for localIdentifier: String, timeoutSeconds: Double = 2.5) async throws -> AVAsset {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = assets.firstObject else {
            throw PhotoLibraryError.assetNotFound
        }

        return try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            // Strictly local only — never trigger an iCloud download
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            options.version = .current

            let lock = NSLock()
            var hasResumed = false
            var requestID: PHImageRequestID = PHInvalidImageRequestID

            func finish(_ result: Result<AVAsset, Error>) {
                lock.lock()
                guard !hasResumed else {
                    lock.unlock()
                    return
                }
                hasResumed = true
                let idToCancel = requestID
                lock.unlock()

                if case .failure = result, idToCancel != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(idToCancel)
                }
                continuation.resume(with: result)
            }

            let id = PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options) { avAsset, _, info in
                if let avAsset {
                    finish(.success(avAsset))
                    return
                }

                let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                if isInCloud {
                    finish(.failure(PhotoLibraryError.iCloudOnly))
                    return
                }

                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded {
                    return
                }

                finish(.failure(PhotoLibraryError.failedToLoadVideo))
            }

            lock.lock()
            requestID = id
            let alreadyDone = hasResumed
            lock.unlock()

            if !alreadyDone {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                    finish(.failure(PhotoLibraryError.timedOut))
                }
            }
        }
    }
}
