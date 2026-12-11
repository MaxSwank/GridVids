import AVFoundation
import Foundation
import Observation

@MainActor
final class StagedSlotPlayback {
    let item: VideoItem
    let player: MPVPlayerInstance
    let aspectRatio: CGFloat
    private var isCommitted = false

    init(item: VideoItem, player: MPVPlayerInstance, aspectRatio: CGFloat) {
        self.item = item
        self.player = player
        self.aspectRatio = aspectRatio
    }

    func markCommitted() {
        isCommitted = true
    }

    func discard() {
        guard !isCommitted else { return }
        player.destroy()
    }
}

@MainActor
@Observable
final class VideoSlotController: Identifiable {
    let id: Int

    private(set) var activePlayer: MPVPlayerInstance?
    private(set) var currentItem: VideoItem?
    private(set) var aspectRatio: CGFloat = 16.0 / 9.0
    /// Quadrant corner overlay players for Stack mode (0=Top-Left, 1=Top-Right, 2=Bottom-Right, 3=Bottom-Left).
    /// Lifetime & teardown of these players is managed by GridPlaybackEngine.
    private(set) var stackPlayers: [Int: MPVPlayerInstance] = [:]

    init(index: Int) {
        self.id = index
    }

    /// Loads and seeks a video to its random start position off-screen (paused) using libmpv
    /// (supports AV1, HEVC, H.264, VP9, MKV, WebM, etc. on all Macs).
    static func prepareStaged(
        item: VideoItem,
        totalInstances: Int = 1,
        instanceIndex: Int = 0,
        isMuted: Bool,
        photoService: PhotoLibraryService,
        driveService: GoogleDriveService? = nil,
        smbService: SMBDriveService? = nil,
        maxResolution: CGSize = CGSize(width: 1280, height: 1280)
    ) async -> StagedSlotPlayback? {
        do {
            let urlString: String
            let isRemoteStream: Bool

            switch item {
            case .file(let url):
                urlString = url.path
                isRemoteStream = false
            case .photoAsset(let localIdentifier):
                let asset = try await photoService.loadLocalAVAsset(for: localIdentifier)
                guard let urlAsset = asset as? AVURLAsset else { return nil }
                urlString = urlAsset.url.path
                isRemoteStream = false
            case .googleDriveFile(let fileId, let name, let fileSize):
                guard let driveService else { return nil }
                let asset = try await driveService.streamingAsset(forFileId: fileId, name: name, fileSize: fileSize)
                urlString = asset.url.absoluteString
                isRemoteStream = true
            case .smbFile(let path, let name, let fileSize):
                guard let smbService else { return nil }
                let asset = try await smbService.streamingAsset(forPath: path, name: name, fileSize: fileSize)
                urlString = asset.url.absoluteString
                isRemoteStream = true
            }

            guard !Task.isCancelled else { return nil }

            let isLowRes = maxResolution.width <= 640
            guard let player = MPVPlayerInstance(
                urlString: urlString,
                isMuted: isMuted,
                rate: 1.0,
                isLowRes: isLowRes
            ) else {
                return nil
            }

            let loaded = await player.loadAndPrepare(
                totalInstances: totalInstances,
                instanceIndex: instanceIndex,
                maxWaitSeconds: isRemoteStream ? 12.0 : 8.0
            )

            guard loaded, !Task.isCancelled else {
                player.destroy()
                return nil
            }

            return StagedSlotPlayback(item: item, player: player, aspectRatio: player.aspectRatio)
        } catch PhotoLibraryError.iCloudOnly {
            return nil
        } catch {
            print("[GridVids/mpv] Failed to prepare \(item.displayName): \(error.localizedDescription)")
            driveService?.recordPlaybackError("\(item.displayName): \(error.localizedDescription)")
            smbService?.recordPlaybackError("\(item.displayName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Atomically swaps a preloaded player into the visible tile and tears down the previous one.
    func commit(_ staged: StagedSlotPlayback, isMuted: Bool, volume: Float = 1.0, rate: Float = 1.0, shouldPlay: Bool) {
        staged.markCommitted()
        staged.player.setMuted(isMuted)
        staged.player.setVolume(volume)
        staged.player.setRate(rate)

        let oldPlayer = activePlayer

        activePlayer = staged.player
        currentItem = staged.item
        aspectRatio = staged.aspectRatio

        if shouldPlay {
            staged.player.play()
        }

        if let oldPlayer {
            oldPlayer.pause()
            DispatchQueue.main.async {
                oldPlayer.destroy()
            }
        }
    }

    func setMuted(_ muted: Bool) {
        activePlayer?.setMuted(muted)
    }

    func setVolume(_ volume: Float) {
        activePlayer?.setVolume(volume)
    }

    private func player(forQuadrant quadrant: Int?) -> MPVPlayerInstance? {
        if let quadrant, let stackPlayer = stackPlayers[quadrant] {
            return stackPlayer
        }
        return activePlayer
    }

    func currentTimeSeconds(forQuadrant quadrant: Int? = nil) -> Double {
        player(forQuadrant: quadrant)?.currentTimeSeconds ?? 0
    }

    func durationSeconds(forQuadrant quadrant: Int? = nil) -> Double {
        player(forQuadrant: quadrant)?.durationSeconds ?? 0
    }

    func seek(toSeconds seconds: Double, exact: Bool = false, forQuadrant quadrant: Int? = nil) {
        player(forQuadrant: quadrant)?.seek(toSeconds: seconds, exact: exact)
    }

    func setPlaybackRate(_ rate: Float, isPlaying: Bool) {
        activePlayer?.setRate(rate)
        if isPlaying {
            activePlayer?.play()
        }
    }

    func play() {
        activePlayer?.play()
    }

    func pause() {
        activePlayer?.pause()
    }

    func setStackPlayer(_ player: MPVPlayerInstance?, forQuadrant quadrant: Int) {
        if let player {
            stackPlayers[quadrant] = player
        } else {
            stackPlayers.removeValue(forKey: quadrant)
        }
    }

    func clearStackPlayers() {
        if !stackPlayers.isEmpty {
            stackPlayers.removeAll()
        }
    }

    func stop() {
        let oldPlayer = activePlayer
        activePlayer = nil
        currentItem = nil
        stackPlayers.removeAll()
        oldPlayer?.destroy()
    }
}
