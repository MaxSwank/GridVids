import AVFoundation
import Foundation
import Observation

@MainActor
final class StagedSlotPlayback {
    let item: VideoItem
    let player: AVPlayer
    let aspectRatio: CGFloat
    private var endObserver: NSObjectProtocol?
    private var isCommitted = false

    init(item: VideoItem, player: AVPlayer, aspectRatio: CGFloat, endObserver: NSObjectProtocol?) {
        self.item = item
        self.player = player
        self.aspectRatio = aspectRatio
        self.endObserver = endObserver
    }

    func takeEndObserver() -> NSObjectProtocol? {
        isCommitted = true
        let obs = endObserver
        endObserver = nil
        return obs
    }

    func discard() {
        guard !isCommitted else { return }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

@MainActor
@Observable
final class VideoSlotController: Identifiable {
    let id: Int

    private(set) var activePlayer: AVPlayer?
    private(set) var currentItem: VideoItem?
    private(set) var aspectRatio: CGFloat = 16.0 / 9.0

    private var activeEndObserver: NSObjectProtocol?

    init(index: Int) {
        self.id = index
    }

    /// Loads, buffers, and seeks a video to its random start position off-screen (paused)
    /// using a single lightweight AVPlayer (1 AVPlayerItem per tile instead of AVPlayerLooper's 3x replicas).
    static func prepareStaged(
        item: VideoItem,
        totalInstances: Int = 1,
        instanceIndex: Int = 0,
        isMuted: Bool,
        photoService: PhotoLibraryService,
        driveService: GoogleDriveService? = nil
    ) async -> StagedSlotPlayback? {
        do {
            let asset: AVAsset
            switch item {
            case .file(let url):
                asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            case .photoAsset(let localIdentifier):
                asset = try await photoService.loadLocalAVAsset(for: localIdentifier)
            case .googleDriveFile(let fileId, let name):
                guard let driveService else { return nil }
                asset = try await driveService.cachedLocalAsset(forFileId: fileId, name: name)
            }

            guard !Task.isCancelled else { return nil }

            let cmDuration = try? await asset.load(.duration)
            let durationSeconds = cmDuration.map { CMTimeGetSeconds($0) } ?? 0
            let aspectRatio = await loadAspectRatio(for: asset)
            let startSeconds = RandomStartCalculator.startSeconds(
                duration: durationSeconds,
                totalInstances: totalInstances,
                instanceIndex: instanceIndex
            )

            guard !Task.isCancelled else { return nil }

            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = 1.0

            // Disable any embedded closed captions / subtitle tracks
            if let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                playerItem.select(nil, in: legibleGroup)
            }

            let stagedPlayer = AVPlayer(playerItem: playerItem)
            stagedPlayer.isMuted = isMuted
            stagedPlayer.appliesMediaSelectionCriteriaAutomatically = false
            stagedPlayer.automaticallyWaitsToMinimizeStalling = false
            stagedPlayer.actionAtItemEnd = .none

            let status = await waitUntilReady(item: playerItem, maxWaitSeconds: 4.0)
            guard !Task.isCancelled else {
                tearDown(player: stagedPlayer, observer: nil)
                return nil
            }

            if status != .readyToPlay {
                let errMsg = playerItem.error?.localizedDescription ?? "AVPlayer timed out (status=\(status.rawValue))"
                print("[GridVids] Item failed to ready: \(item.displayName) — \(errMsg)")
                driveService?.recordPlaybackError("\(item.displayName): \(errMsg)")
                tearDown(player: stagedPlayer, observer: nil)
                return nil
            }

            if startSeconds > 0.25 {
                let seekTime = CMTime(seconds: startSeconds, preferredTimescale: 600)
                let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                await boundedSeek(player: stagedPlayer, to: seekTime, tolerance: tolerance, maxWaitSeconds: 0.8)
            }

            guard !Task.isCancelled else {
                tearDown(player: stagedPlayer, observer: nil)
                return nil
            }

            // Lightweight seamless looping via end-of-item notification
            let observer = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { [weak stagedPlayer] _ in
                stagedPlayer?.seek(to: .zero) { _ in
                    stagedPlayer?.play()
                }
            }

            stagedPlayer.pause()
            return StagedSlotPlayback(item: item, player: stagedPlayer, aspectRatio: aspectRatio, endObserver: observer)
        } catch PhotoLibraryError.iCloudOnly {
            return nil
        } catch {
            print("[GridVids] Failed to prepare \(item.displayName): \(error.localizedDescription)")
            driveService?.recordPlaybackError("\(item.displayName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Atomically swaps a preloaded player into the visible tile and tears down the previous one.
    func commit(_ staged: StagedSlotPlayback, isMuted: Bool, rate: Float = 1.0, shouldPlay: Bool) {
        let newObserver = staged.takeEndObserver()
        staged.player.isMuted = isMuted
        staged.player.defaultRate = rate

        let oldPlayer = activePlayer
        let oldObserver = activeEndObserver

        activePlayer = staged.player
        activeEndObserver = newObserver
        currentItem = staged.item
        aspectRatio = staged.aspectRatio

        if shouldPlay {
            staged.player.play()
        }

        Self.tearDown(player: oldPlayer, observer: oldObserver)
    }

    func setMuted(_ muted: Bool) {
        activePlayer?.isMuted = muted
    }

    func setPlaybackRate(_ rate: Float, isPlaying: Bool) {
        guard let player = activePlayer else { return }
        player.defaultRate = rate
        if isPlaying {
            player.rate = rate
        }
    }

    func play() {
        activePlayer?.play()
    }

    func pause() {
        activePlayer?.pause()
    }

    func stop() {
        let oldPlayer = activePlayer
        let oldObserver = activeEndObserver
        activePlayer = nil
        activeEndObserver = nil
        currentItem = nil

        Self.tearDown(player: oldPlayer, observer: oldObserver)
    }

    private static func loadAspectRatio(for asset: AVAsset) async -> CGFloat {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return 16.0 / 9.0
        }
        guard let naturalSize = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else {
            return 16.0 / 9.0
        }
        let transformed = naturalSize.applying(transform)
        let w = abs(transformed.width)
        let h = abs(transformed.height)
        guard w > 0, h > 0 else { return 16.0 / 9.0 }
        return min(max(w / h, 0.35), 3.0)
    }

    private static func waitUntilReady(item: AVPlayerItem, maxWaitSeconds: Double) async -> AVPlayerItem.Status {
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while item.status == .unknown && Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(35))
        }
        return item.status
    }

    private static func boundedSeek(
        player: AVPlayer,
        to time: CMTime,
        tolerance: CMTime,
        maxWaitSeconds: Double
    ) async {
        var seekFinished = false
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            Task { @MainActor in
                seekFinished = true
            }
        }

        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while !seekFinished && Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func tearDown(player: AVPlayer?, observer: NSObjectProtocol?) {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}
