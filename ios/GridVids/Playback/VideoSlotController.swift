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
    /// Quadrant corner overlay players for Stack mode (0=Top-Left, 1=Top-Right, 2=Bottom-Right, 3=Bottom-Left).
    /// Lifetime & teardown of these players is managed by GridPlaybackEngine.
    private(set) var stackPlayers: [Int: AVPlayer] = [:]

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
        driveService: GoogleDriveService? = nil,
        smbService: SMBDriveService? = nil,
        maxResolution: CGSize = CGSize(width: 1280, height: 1280)
    ) async -> StagedSlotPlayback? {
        do {
            let asset: AVAsset
            let isRemoteStream: Bool
            switch item {
            case .file(let url):
                asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                isRemoteStream = false
            case .photoAsset(let localIdentifier):
                asset = try await photoService.loadLocalAVAsset(for: localIdentifier)
                isRemoteStream = false
            case .googleDriveFile(let fileId, let name, let fileSize):
                guard let driveService else { return nil }
                asset = try await driveService.streamingAsset(forFileId: fileId, name: name, fileSize: fileSize)
                isRemoteStream = true
            case .smbFile(let path, let name, let fileSize):
                guard let smbService else { return nil }
                asset = try await smbService.streamingAsset(forPath: path, name: name, fileSize: fileSize)
                isRemoteStream = true
            }

            guard !Task.isCancelled else { return nil }

            let cmDuration = try? await asset.load(.duration)
            let durationSeconds = cmDuration.map { CMTimeGetSeconds($0) } ?? 0
            guard let aspectRatio = await loadDecodableAspectRatio(for: asset) else {
                print("[GridVids] Skipping non-decodable video: \(item.displayName)")
                return nil
            }
            let startSeconds = RandomStartCalculator.startSeconds(
                duration: durationSeconds,
                totalInstances: totalInstances,
                instanceIndex: instanceIndex
            )

            guard !Task.isCancelled else { return nil }

            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = isRemoteStream ? 4.0 : 1.0
            playerItem.preferredMaximumResolution = maxResolution

            // Disable any embedded closed captions / subtitle tracks
            if let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                playerItem.select(nil, in: legibleGroup)
            }

            let stagedPlayer = AVPlayer(playerItem: playerItem)
            stagedPlayer.isMuted = isMuted
            stagedPlayer.appliesMediaSelectionCriteriaAutomatically = false
            stagedPlayer.automaticallyWaitsToMinimizeStalling = isRemoteStream
            stagedPlayer.actionAtItemEnd = .none

            let status = await waitUntilReady(item: playerItem, maxWaitSeconds: isRemoteStream ? 10.0 : 4.0)
            guard !Task.isCancelled else {
                tearDown(player: stagedPlayer, observer: nil)
                return nil
            }

            if status != .readyToPlay {
                let errMsg = playerItem.error?.localizedDescription ?? "AVPlayer timed out (status=\(status.rawValue))"
                print("[GridVids] Item failed to ready: \(item.displayName) — \(errMsg)")
                driveService?.recordPlaybackError("\(item.displayName): \(errMsg)")
                smbService?.recordPlaybackError("\(item.displayName): \(errMsg)")
                tearDown(player: stagedPlayer, observer: nil)
                return nil
            }

            let safeStart = durationSeconds > 3.0 ? min(startSeconds, durationSeconds - 2.0) : 0
            if safeStart > 0.25 {
                let seekTime = CMTime(seconds: safeStart, preferredTimescale: 600)
                let tolerance = CMTime(seconds: 2.0, preferredTimescale: 600)
                await boundedSeek(player: stagedPlayer, to: seekTime, tolerance: tolerance, maxWaitSeconds: isRemoteStream ? 3.0 : 1.5)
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
            smbService?.recordPlaybackError("\(item.displayName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Atomically swaps a preloaded player into the visible tile and tears down the previous one.
    func commit(_ staged: StagedSlotPlayback, isMuted: Bool, volume: Float = 1.0, rate: Float = 1.0, shouldPlay: Bool) {
        let newObserver = staged.takeEndObserver()
        staged.player.isMuted = isMuted
        staged.player.volume = min(max(volume, 0), 1)
        staged.player.defaultRate = rate

        let oldPlayer = activePlayer
        let oldObserver = activeEndObserver

        activePlayer = staged.player
        activeEndObserver = newObserver
        currentItem = staged.item
        aspectRatio = staged.aspectRatio

        if shouldPlay {
            if staged.player.automaticallyWaitsToMinimizeStalling {
                staged.player.play()
            } else {
                staged.player.playImmediately(atRate: rate)
            }
        }

        // Pause old player immediately and release its hardware decoder on the next runloop turn
        // so teardown never stalls a CADisplayLink frame.
        oldPlayer?.pause()
        if oldPlayer != nil || oldObserver != nil {
            DispatchQueue.main.async {
                Self.tearDown(player: oldPlayer, observer: oldObserver)
            }
        }
    }

    func setMuted(_ muted: Bool) {
        activePlayer?.isMuted = muted
    }

    func setVolume(_ volume: Float) {
        activePlayer?.volume = min(max(volume, 0), 1)
    }

    private func player(forQuadrant quadrant: Int?) -> AVPlayer? {
        if let quadrant, let stackPlayer = stackPlayers[quadrant] {
            return stackPlayer
        }
        return activePlayer
    }

    func currentTimeSeconds(forQuadrant quadrant: Int? = nil) -> Double {
        guard let player = player(forQuadrant: quadrant) else { return 0 }
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    func durationSeconds(forQuadrant quadrant: Int? = nil) -> Double {
        guard let duration = player(forQuadrant: quadrant)?.currentItem?.duration else { return 0 }
        let seconds = CMTimeGetSeconds(duration)
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    func seek(toSeconds seconds: Double, exact: Bool = false, forQuadrant quadrant: Int? = nil) {
        guard let player = player(forQuadrant: quadrant) else { return }
        let dur = durationSeconds(forQuadrant: quadrant)
        let maxTime = dur > 0.2 ? (dur - 0.1) : max(seconds, 0)
        let clamped = min(max(seconds, 0), maxTime)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = exact ? .zero : CMTime(seconds: 0.35, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func setPlaybackRate(_ rate: Float, isPlaying: Bool) {
        guard let player = activePlayer else { return }
        player.defaultRate = rate
        if isPlaying {
            player.rate = rate
        }
    }

    func play() {
        guard let player = activePlayer else { return }
        let targetRate = player.defaultRate > 0 ? player.defaultRate : 1.0
        if player.automaticallyWaitsToMinimizeStalling {
            player.play()
        } else {
            player.playImmediately(atRate: targetRate)
        }
    }

    func pause() {
        activePlayer?.pause()
    }

    func setStackPlayer(_ player: AVPlayer?, forQuadrant quadrant: Int) {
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
        let oldObserver = activeEndObserver
        activePlayer = nil
        activeEndObserver = nil
        currentItem = nil
        stackPlayers.removeAll()

        Self.tearDown(player: oldPlayer, observer: oldObserver)
    }

    private static func loadDecodableAspectRatio(for asset: AVAsset) async -> CGFloat? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return nil
        }
        if let isDecodable = try? await track.load(.isDecodable), !isDecodable {
            return nil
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
