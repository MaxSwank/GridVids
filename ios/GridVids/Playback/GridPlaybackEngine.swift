import AVFoundation
import Foundation
import Observation
import Photos
import SwiftUI
import UIKit

@MainActor
@Observable
final class GridPlaybackEngine {
    private(set) var slots: [VideoSlotController]
    let photoService: PhotoLibraryService

    private(set) var gridLayout: GridLayout
    private(set) var isAutoGridSwapEnabled: Bool
    private(set) var currentSourceName: String?
    private(set) var videoCount: Int = 0
    private(set) var isPlaying: Bool = false
    private(set) var isScanning: Bool = false
    private(set) var isPreparingGrid: Bool = false
    private(set) var isMuted: Bool
    private(set) var swapIntervalSeconds: Double
    private(set) var statusMessage: String?

    private let settings: SettingsStore
    private let folderScanner: FileFolderScanner
    private let library: VideoLibrary
    private var swapQueue: ShuffledSlotQueue
    private var swapsCompletedInCycle: Int = 0

    private var playbackGeneration: UInt64 = 0
    private var startupTask: Task<Void, Never>?
    private var swapLoopTask: Task<Void, Never>?
    private var preloadTask: Task<StagedSlotPlayback?, Never>?
    private var manualSwapTasks: [Int: Task<Void, Never>] = [:]
    private var preloadedTargetSlot: Int?
    private var preloadedPlayback: StagedSlotPlayback?

    private var wasPlayingBeforeBackground = false

    init(
        settings: SettingsStore = SettingsStore(),
        folderScanner: FileFolderScanner = FileFolderScanner(),
        photoService: PhotoLibraryService = PhotoLibraryService(),
        library: VideoLibrary = VideoLibrary()
    ) {
        self.settings = settings
        self.folderScanner = folderScanner
        self.photoService = photoService
        self.library = library
        let initialLayout = settings.gridLayout
        self.gridLayout = initialLayout
        self.isAutoGridSwapEnabled = settings.isAutoGridSwapEnabled
        self.slots = (0..<initialLayout.slotCount).map { VideoSlotController(index: $0) }
        self.swapQueue = ShuffledSlotQueue(slotCount: initialLayout.slotCount)
        self.isMuted = settings.isMuted
        self.swapIntervalSeconds = settings.swapIntervalSeconds

        configureAudioSession()
    }

    // MARK: - Audio & Idle Timer

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if isMuted {
                // .ambient mixes with other audio automatically; passing .mixWithOthers causes param error (-50)
                try session.setCategory(.ambient, mode: .default)
            } else {
                try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch {
            print("[GridVids] AudioSession warning: \(error.localizedDescription)")
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isPlaying
    }

    // MARK: - Source Selection & Restoration

    func restoreLastSource() async {
        guard let saved = settings.lastSource else { return }

        switch saved {
        case .folder(let bookmarkData, let displayName):
            do {
                let resolved = try folderScanner.resolveBookmark(bookmarkData)
                if resolved.isStale, let refreshed = try? folderScanner.createBookmark(for: resolved.url) {
                    settings.lastSource = .folder(bookmarkData: refreshed, displayName: displayName)
                }
                await loadFolder(url: resolved.url, displayName: displayName, saveBookmark: false)
            } catch {
                currentSourceName = displayName
                statusMessage = FolderAccessError.folderUnavailable(displayName).localizedDescription
            }

        case .photoAlbum(let albumID, let displayName):
            let status = photoService.authorizationStatus()
            if status == .authorized || status == .limited {
                await loadPhotoAlbum(id: albumID, name: displayName, persist: false)
            } else {
                currentSourceName = displayName
                statusMessage = "Tap Source to reconnect Photos library."
            }
        }
    }

    func selectFolder(url: URL) async {
        let name = url.lastPathComponent.isEmpty ? "Selected Folder" : url.lastPathComponent
        await loadFolder(url: url, displayName: name, saveBookmark: true)
    }

    func selectPhotoAlbum(id: String, name: String) async {
        let status = await photoService.requestAuthorization()
        guard status == .authorized || status == .limited else {
            statusMessage = PhotoLibraryError.permissionDenied.localizedDescription
            return
        }
        await loadPhotoAlbum(id: id, name: name, persist: true)
    }

    private func loadFolder(url: URL, displayName: String, saveBookmark: Bool) async {
        isScanning = true
        statusMessage = nil
        stopPlayback(clearSource: false)

        if saveBookmark {
            if let bookmark = try? folderScanner.createBookmark(for: url) {
                settings.lastSource = .folder(bookmarkData: bookmark, displayName: displayName)
            }
        }

        guard folderScanner.activateFolder(url) else {
            isScanning = false
            currentSourceName = displayName
            statusMessage = FolderAccessError.folderUnavailable(displayName).localizedDescription
            return
        }

        do {
            let items = try await folderScanner.scanVideos(in: url)
            isScanning = false
            currentSourceName = displayName
            applyLoadedItems(items, emptyMessage: "No .mp4, .mov, or .m4v videos found in “\(displayName)”.")
        } catch {
            isScanning = false
            currentSourceName = displayName
            statusMessage = error.localizedDescription
        }
    }

    private func loadPhotoAlbum(id: String, name: String, persist: Bool) async {
        isScanning = true
        statusMessage = nil
        stopPlayback(clearSource: false)
        folderScanner.releaseActiveFolder()

        if persist {
            settings.lastSource = .photoAlbum(localIdentifier: id, displayName: name)
        }

        let items = await photoService.fetchVideos(inAlbumID: id)
        isScanning = false
        currentSourceName = name
        applyLoadedItems(items, emptyMessage: "No videos found in “\(name)”.")
    }

    private func applyLoadedItems(_ items: [VideoItem], emptyMessage: String) {
        library.setItems(items)
        videoCount = items.count

        guard !items.isEmpty else {
            statusMessage = emptyMessage
            return
        }

        statusMessage = nil
        startGridPlayback()
    }

    // MARK: - Playback Controls

    func startGridPlayback() {
        guard !library.isEmpty else { return }

        cancelBackgroundTasks()
        playbackGeneration &+= 1
        let generation = playbackGeneration

        let slotCount = gridLayout.slotCount
        swapQueue = ShuffledSlotQueue(slotCount: slotCount)
        swapsCompletedInCycle = 0
        isPlaying = true
        isPreparingGrid = true
        updateIdleTimer()

        // Pick a generous candidate pool so each slot can immediately skip iCloud-only or unreadable items
        let candidateCount = min(library.count, slotCount * 3)
        let candidates = library.pickRandomItems(count: max(slotCount, candidateCount))
        let instanceCounts = Dictionary(grouping: candidates.prefix(slotCount), by: \.id).mapValues(\.count)
        var instanceIndices: [String: [Int]] = [:]
        for (id, count) in instanceCounts {
            instanceIndices[id] = Array(0..<count).shuffled()
        }

        // Partition candidates across all active slots (primary + fallback candidates per slot)
        var slotCandidates: [[(item: VideoItem, total: Int, idx: Int)]] = Array(repeating: [], count: slotCount)
        for slotIndex in 0..<slotCount where slotIndex < candidates.count {
            let primary = candidates[slotIndex]
            let total = instanceCounts[primary.id] ?? 1
            let idx = instanceIndices[primary.id]?.popLast() ?? 0
            slotCandidates[slotIndex].append((primary, total, idx))
        }
        if candidates.count > slotCount {
            for extraIdx in slotCount..<candidates.count {
                let targetSlot = extraIdx % slotCount
                slotCandidates[targetSlot].append((candidates[extraIdx], 1, 0))
            }
        }

        let muted = isMuted
        let service = photoService

        // Prepare all slots in parallel (strictly local-only; skip any cloud-only or unreadable items),
        // then start all slots simultaneously
        startupTask = Task { [weak self] in
            guard let self else { return }

            var prepared: [Int: StagedSlotPlayback] = [:]
            var failedIDs: [String] = []
            await withTaskGroup(of: (Int, StagedSlotPlayback?, [String]).self) { group in
                for slotIndex in 0..<slotCount {
                    let list = slotCandidates[slotIndex]
                    group.addTask {
                        var skipped: [String] = []
                        for candidate in list {
                            if Task.isCancelled { return (slotIndex, nil, skipped) }
                            if let staged = await VideoSlotController.prepareStaged(
                                item: candidate.item,
                                totalInstances: candidate.total,
                                instanceIndex: candidate.idx,
                                isMuted: muted,
                                photoService: service
                            ) {
                                return (slotIndex, staged, skipped)
                            }
                            skipped.append(candidate.item.id)
                        }
                        return (slotIndex, nil, skipped)
                    }
                }
                for await (slotIndex, staged, skipped) in group {
                    failedIDs.append(contentsOf: skipped)
                    if let staged {
                        prepared[slotIndex] = staged
                    }
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else {
                for staged in prepared.values {
                    staged.discard()
                }
                return
            }

            for badID in failedIDs {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count

            // Commit all 4 players in the same turn, then start them together
            self.startupTask = nil
            self.isPreparingGrid = false

            if prepared.isEmpty {
                self.isPlaying = false
                self.updateIdleTimer()
                self.statusMessage = "No locally stored videos found in “\(self.currentSourceName ?? "this source")”. Videos stored only in iCloud are skipped."
                return
            }

            for slotIndex in 0..<self.slots.count {
                if let staged = prepared[slotIndex] {
                    self.slots[slotIndex].commit(staged, isMuted: self.isMuted, shouldPlay: false)
                }
            }

            if self.isPlaying {
                for slot in self.slots {
                    slot.play()
                }
                self.beginPreloadingNextSwap()
                self.restartSwapTimer()
            }
        }
    }

    func togglePlayPause() {
        guard !library.isEmpty else { return }

        if isPlaying {
            isPlaying = false
            swapLoopTask?.cancel()
            swapLoopTask = nil
            slots.forEach { $0.pause() }
        } else {
            if slots.allSatisfy({ $0.activePlayer == nil }) {
                startGridPlayback()
            } else {
                isPlaying = true
                slots.forEach { $0.play() }
                if preloadedTargetSlot == nil {
                    beginPreloadingNextSwap()
                }
                restartSwapTimer()
            }
        }
        updateIdleTimer()
    }

    func toggleMute() {
        isMuted.toggle()
        settings.isMuted = isMuted
        configureAudioSession()
        slots.forEach { $0.setMuted(isMuted) }
    }

    func setSwapInterval(_ seconds: Double) {
        let clamped = min(max(seconds, 2.0), 15.0)
        swapIntervalSeconds = clamped
        settings.swapIntervalSeconds = clamped
        if isPlaying && startupTask == nil {
            restartSwapTimer()
        }
    }

    func swapSlotImmediately(at index: Int) {
        guard index >= 0, index < slots.count, !library.isEmpty else { return }

        // If this tile is already preloaded and ready, commit it instantaneously
        if preloadedTargetSlot == index, let ready = preloadedPlayback {
            preloadedPlayback = nil
            preloadTask = nil
            preloadedTargetSlot = nil
            manualSwapTasks[index]?.cancel()
            manualSwapTasks[index] = nil
            slots[index].commit(ready, isMuted: isMuted, shouldPlay: isPlaying)
            if isPlaying {
                beginPreloadingNextSwap()
            }
            return
        }

        manualSwapTasks[index]?.cancel()

        var excludedIDs = Set(slots.compactMap { $0.currentItem?.id })
        if let preloadedID = preloadedPlayback?.item.id {
            excludedIDs.insert(preloadedID)
        }
        let candidates = library.pickRandomItems(count: min(library.count, 5), excluding: excludedIDs)
        guard !candidates.isEmpty else { return }

        let generation = playbackGeneration
        let muted = isMuted
        let service = photoService

        manualSwapTasks[index] = Task { [weak self] in
            var stagedResult: StagedSlotPlayback?
            var skippedIDs: [String] = []
            for candidate in candidates {
                if Task.isCancelled { break }
                if let staged = await VideoSlotController.prepareStaged(
                    item: candidate,
                    totalInstances: 1,
                    instanceIndex: 0,
                    isMuted: muted,
                    photoService: service
                ) {
                    stagedResult = staged
                    break
                }
                skippedIDs.append(candidate.id)
            }

            guard let self, !Task.isCancelled, self.playbackGeneration == generation, index < self.slots.count else {
                stagedResult?.discard()
                return
            }

            for badID in skippedIDs {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count
            self.manualSwapTasks[index] = nil

            if let stagedResult {
                self.slots[index].commit(stagedResult, isMuted: self.isMuted, shouldPlay: self.isPlaying)
            }
        }
    }

    func toggleAutoGridSwap() {
        isAutoGridSwapEnabled.toggle()
        settings.isAutoGridSwapEnabled = isAutoGridSwapEnabled
    }

    func setGridLayout(_ newLayout: GridLayout) {
        guard newLayout != gridLayout else { return }

        let oldCount = slots.count
        let newCount = newLayout.slotCount
        let wasPlaying = isPlaying

        gridLayout = newLayout
        settings.gridLayout = newLayout
        playbackGeneration &+= 1
        swapLoopTask?.cancel()
        swapLoopTask = nil
        clearPreload()
        swapQueue = ShuffledSlotQueue(slotCount: newCount)
        swapsCompletedInCycle = 0

        if newCount < oldCount {
            // Immediately release excess players to free hardware decoders
            for idx in newCount..<oldCount {
                slots[idx].stop()
            }
            slots = Array(slots.prefix(newCount))
            if wasPlaying && startupTask == nil {
                beginPreloadingNextSwap()
                restartSwapTimer()
            }
        } else {
            // Expand to new slot count and start all tiles together
            for idx in oldCount..<newCount {
                slots.append(VideoSlotController(index: idx))
            }
            if !library.isEmpty && wasPlaying {
                startGridPlayback()
            }
        }
    }

    func stopPlayback(clearSource: Bool = false) {
        playbackGeneration &+= 1
        isPlaying = false
        isPreparingGrid = false
        cancelBackgroundTasks()
        slots.forEach { $0.stop() }
        updateIdleTimer()

        if clearSource {
            library.clear()
            videoCount = 0
            currentSourceName = nil
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background, .inactive:
            if isPlaying {
                wasPlayingBeforeBackground = true
                isPlaying = false
                swapLoopTask?.cancel()
                swapLoopTask = nil
                slots.forEach { $0.pause() }
                updateIdleTimer()
            }
        case .active:
            if wasPlayingBeforeBackground && !library.isEmpty {
                wasPlayingBeforeBackground = false
                isPlaying = true
                slots.forEach { $0.play() }
                if preloadedTargetSlot == nil {
                    beginPreloadingNextSwap()
                }
                restartSwapTimer()
                updateIdleTimer()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Preloaded Single-Tile Swapping Loop

    private func cancelBackgroundTasks() {
        startupTask?.cancel()
        startupTask = nil
        swapLoopTask?.cancel()
        swapLoopTask = nil
        manualSwapTasks.values.forEach { $0.cancel() }
        manualSwapTasks.removeAll()
        clearPreload()
    }

    private func clearPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preloadedPlayback?.discard()
        preloadedPlayback = nil
        preloadedTargetSlot = nil
    }

    /// Picks the next quadrant from the shuffled 0..3 queue (guaranteeing all 4 quadrants
    /// change before any quadrant repeats) and preloads + seeks its replacement video in the background.
    private func beginPreloadingNextSwap() {
        clearPreload()
        guard !library.isEmpty else { return }

        let targetIndex = swapQueue.nextSlotIndex()
        guard targetIndex < slots.count else { return }

        let activeIDs = Set(slots.compactMap { $0.currentItem?.id })
        let candidates = library.pickRandomItems(count: min(library.count, 5), excluding: activeIDs)
        guard !candidates.isEmpty else { return }

        preloadedTargetSlot = targetIndex
        let generation = playbackGeneration
        let muted = isMuted
        let service = photoService

        preloadTask = Task { [weak self] in
            var stagedResult: StagedSlotPlayback?
            var skippedIDs: [String] = []
            for candidate in candidates {
                if Task.isCancelled { break }
                if let staged = await VideoSlotController.prepareStaged(
                    item: candidate,
                    totalInstances: 1,
                    instanceIndex: 0,
                    isMuted: muted,
                    photoService: service
                ) {
                    stagedResult = staged
                    break
                }
                skippedIDs.append(candidate.id)
            }
            guard let self, !Task.isCancelled, self.playbackGeneration == generation else {
                stagedResult?.discard()
                return nil
            }
            for badID in skippedIDs {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count
            self.preloadedPlayback = stagedResult
            return stagedResult
        }
    }

    private func performScheduledSwap() async {
        guard isPlaying, !library.isEmpty else { return }

        let generation = playbackGeneration

        if preloadedTargetSlot == nil {
            beginPreloadingNextSwap()
        }

        guard let targetIndex = preloadedTargetSlot, targetIndex < slots.count else { return }

        // If the preload already finished, commit immediately; otherwise await the in-flight preload
        let staged: StagedSlotPlayback?
        if let ready = preloadedPlayback {
            staged = ready
        } else if let task = preloadTask {
            staged = await task.value
        } else {
            staged = nil
        }

        guard !Task.isCancelled, isPlaying, playbackGeneration == generation else {
            staged?.discard()
            return
        }

        preloadedPlayback = nil
        preloadTask = nil
        preloadedTargetSlot = nil

        if let staged {
            slots[targetIndex].commit(staged, isMuted: isMuted, shouldPlay: true)
            swapsCompletedInCycle += 1

            // If Auto Grid Swap is enabled and every tile in the current grid has been replaced,
            // switch between 2x2 and 3x3 now
            if swapsCompletedInCycle >= gridLayout.slotCount {
                swapsCompletedInCycle = 0
                if isAutoGridSwapEnabled {
                    setGridLayout(gridLayout.toggled)
                    return
                }
            }
        }

        // Immediately start preloading the next quadrant so it's ready for the next tick
        beginPreloadingNextSwap()
    }

    private func restartSwapTimer() {
        swapLoopTask?.cancel()
        let interval = swapIntervalSeconds
        let generation = playbackGeneration

        swapLoopTask = Task { [weak self] in
            let clock = ContinuousClock()
            var nextFire = clock.now.advanced(by: .seconds(interval))

            while !Task.isCancelled {
                try? await clock.sleep(until: nextFire)
                guard !Task.isCancelled, let self, self.isPlaying, self.playbackGeneration == generation else {
                    break
                }

                await self.performScheduledSwap()

                // Schedule next swap on a steady cadence from now (avoiding burst catch-up if a load took longer)
                let now = clock.now
                let candidate = nextFire.advanced(by: .seconds(interval))
                nextFire = candidate > now ? candidate : now.advanced(by: .seconds(interval))
            }
        }
    }
}
