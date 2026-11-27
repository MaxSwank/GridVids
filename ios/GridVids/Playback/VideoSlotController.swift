import AVFoundation
import Foundation
import Observation

@MainActor
final class StagedSlotPlayback {
    let item: VideoItem
    let player: AVQueuePlayer
    let looper: AVPlayerLooper
    private var isCommitted = false

    init(item: VideoItem, player: AVQueuePlayer, looper: AVPlayerLooper) {
        self.item = item
        self.player = player
        self.looper = looper
    }

    func markCommitted() {
        isCommitted = true
    }

    func discard() {
        guard !isCommitted else { return }
        looper.disableLooping()
        player.pause()
        player.removeAllItems()
    }
}

@MainActor
@Observable
final class VideoSlotController: Identifiable {
    let id: Int

    private(set) var activePlayer: AVQueuePlayer?
    private(set) var currentItem: VideoItem?

    private var activeLooper: AVPlayerLooper?

    init(index: Int) {
        self.id = index
    }

    /// Loads, buffers, and seeks a video to its random start position off-screen (paused),
    /// returning a ready-to-commit `StagedSlotPlayback` without disturbing the currently playing tile.
    static func prepareStaged(
        item: VideoItem,
        totalInstances: Int = 1,
        instanceIndex: Int = 0,
        isMuted: Bool,
        photoService: PhotoLibraryService
    ) async -> StagedSlotPlayback? {
        do {
            let asset: AVAsset
            switch item {
            case .file(let url):
                asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            case .photoAsset(let localIdentifier):
                asset = try await photoService.loadLocalAVAsset(for: localIdentifier)
            }

            guard !Task.isCancelled else { return nil }

            let cmDuration = try? await asset.load(.duration)
            let durationSeconds = cmDuration.map { CMTimeGetSeconds($0) } ?? 0
            let startSeconds = RandomStartCalculator.startSeconds(
                duration: durationSeconds,
                totalInstances: totalInstances,
                instanceIndex: instanceIndex
            )

            guard !Task.isCancelled else { return nil }

            let templateItem = AVPlayerItem(asset: asset)
            templateItem.preferredForwardBufferDuration = 2.0

            let stagedPlayer = AVQueuePlayer()
            stagedPlayer.isMuted = isMuted
            stagedPlayer.appliesMediaSelectionCriteriaAutomatically = false
            stagedPlayer.automaticallyWaitsToMinimizeStalling = false
            stagedPlayer.actionAtItemEnd = .none

            // Disable any embedded closed captions / subtitle tracks
            if let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                templateItem.select(nil, in: legibleGroup)
            }

            let stagedLooper = AVPlayerLooper(player: stagedPlayer, templateItem: templateItem)

            // Re-read currentItem each tick since AVPlayerLooper populates the queue asynchronously
            let status = await waitUntilReady(player: stagedPlayer, maxWaitSeconds: 1.5)
            guard !Task.isCancelled else {
                tearDown(player: stagedPlayer, looper: stagedLooper)
                return nil
            }

            if status == .failed {
                print("[GridVids] Item failed to load: \(item.displayName) — \(stagedPlayer.currentItem?.error?.localizedDescription ?? "unknown error")")
                tearDown(player: stagedPlayer, looper: stagedLooper)
                return nil
            }

            // Also ensure the active replica item created by AVPlayerLooper has captions disabled
            if let currentItem = stagedPlayer.currentItem,
               let legibleGroup = try? await currentItem.asset.loadMediaSelectionGroup(for: .legible) {
                currentItem.select(nil, in: legibleGroup)
            }

            if startSeconds > 0.25 {
                let seekTime = CMTime(seconds: startSeconds, preferredTimescale: 600)
                let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                await boundedSeek(player: stagedPlayer, to: seekTime, tolerance: tolerance, maxWaitSeconds: 0.8)
            }

            guard !Task.isCancelled else {
                tearDown(player: stagedPlayer, looper: stagedLooper)
                return nil
            }

            stagedPlayer.pause()
            return StagedSlotPlayback(item: item, player: stagedPlayer, looper: stagedLooper)
        } catch PhotoLibraryError.iCloudOnly {
            return nil
        } catch {
            print("[GridVids] Failed to prepare \(item.displayName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Atomically swaps a preloaded player into the visible tile and tears down the previous one.
    func commit(_ staged: StagedSlotPlayback, isMuted: Bool, shouldPlay: Bool) {
        staged.markCommitted()
        staged.player.isMuted = isMuted

        let oldPlayer = activePlayer
        let oldLooper = activeLooper

        activePlayer = staged.player
        activeLooper = staged.looper
        currentItem = staged.item

        if shouldPlay {
            staged.player.play()
        }

        Self.tearDown(player: oldPlayer, looper: oldLooper)
    }

    func setMuted(_ muted: Bool) {
        activePlayer?.isMuted = muted
    }

    func play() {
        activePlayer?.play()
    }

    func pause() {
        activePlayer?.pause()
    }

    func stop() {
        let oldPlayer = activePlayer
        let oldLooper = activeLooper
        activePlayer = nil
        activeLooper = nil
        currentItem = nil

        Self.tearDown(player: oldPlayer, looper: oldLooper)
    }

    private static func waitUntilReady(player: AVQueuePlayer, maxWaitSeconds: Double) async -> AVPlayerItem.Status {
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while Date() < deadline && !Task.isCancelled {
            if let item = player.currentItem {
                if item.status == .readyToPlay || item.status == .failed {
                    return item.status
                }
            }
            try? await Task.sleep(for: .milliseconds(35))
        }
        return player.currentItem?.status ?? .unknown
    }

    /// Seeks with a strict upper bound so an unready/stalled item can never hang startup or swaps.
    private static func boundedSeek(
        player: AVQueuePlayer,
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

    private static func tearDown(player: AVQueuePlayer?, looper: AVPlayerLooper?) {
        looper?.disableLooping()
        player?.pause()
        player?.removeAllItems()
    }
}
