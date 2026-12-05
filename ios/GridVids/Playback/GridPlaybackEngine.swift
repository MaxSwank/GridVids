import AVFoundation
import Foundation
import Observation
import Photos
import QuartzCore
import SwiftUI
import UIKit

private final class DisplayLinkProxy: NSObject {
    var onTick: ((CADisplayLink) -> Void)?

    @objc func tick(_ link: CADisplayLink) {
        onTick?(link)
    }
}

@MainActor
@Observable
final class ScrollOffsetState {
    var rowOffsets: [Double] = []
}

@MainActor
@Observable
final class GridPlaybackEngine {
    private(set) var slots: [VideoSlotController]
    let photoService: PhotoLibraryService
    let driveService: GoogleDriveService
    let scrollState = ScrollOffsetState()

    private(set) var gridLayout: GridLayout
    private(set) var isAutoGridSwapEnabled: Bool
    private(set) var isScrollModeEnabled: Bool = false
    private(set) var scrollSpeed: Double
    private(set) var scrollDirection: ScrollDirection
    private(set) var currentSourceName: String?
    private(set) var videoCount: Int = 0
    private(set) var isPlaying: Bool = false
    private(set) var isScanning: Bool = false
    private(set) var isPreparingGrid: Bool = false
    private(set) var isMuted: Bool
    private(set) var isSloMoEnabled: Bool
    private(set) var isFitModeEnabled: Bool
    private(set) var isStackModeEnabled: Bool
    private(set) var stackDelaySeconds: Double
    private(set) var swapIntervalSeconds: Double
    private(set) var statusMessage: String?

    var playbackRate: Float {
        isSloMoEnabled ? 0.7 : 1.0
    }

    var hasActivePlayback: Bool {
        slots.contains { $0.activePlayer != nil }
    }

    var visibleStripCount: Int {
        scrollDirection.isHorizontal ? gridLayout.columns : gridLayout.rows
    }

    /// Use 2 extra off-screen strips whenever total slots stay <= 15 (covers 2x2 [8], 3x2 [10/12], and 3x3 [15]).
    /// That gives every wrapped strip a full tile-height of off-screen runway to load, seek, and paint
    /// its first decoded frames onto AVPlayerLayer well before entering the visible viewport.
    private var extraScrollStrips: Int {
        let stripSize = scrollDirection.isHorizontal ? gridLayout.rows : gridLayout.columns
        let twoExtraTotal = (visibleStripCount + 2) * stripSize
        return twoExtraTotal <= 15 ? 2 : 1
    }

    /// Only pre-stage an additional hidden strip when we only have 1 off-screen strip AND decoder budget allows.
    /// With 2 off-screen strips, the far off-screen strip itself IS the preloading runway.
    private var canPreloadScrollStrip: Bool {
        extraScrollStrips == 1 && (activeSlotCount + itemsPerStrip <= 12)
    }

    var activeStripCount: Int {
        isScrollModeEnabled ? (visibleStripCount + extraScrollStrips) : gridLayout.rows
    }

    var itemsPerStrip: Int {
        if isScrollModeEnabled {
            return scrollDirection.isHorizontal ? gridLayout.rows : gridLayout.columns
        }
        return gridLayout.columns
    }

    var activeSlotCount: Int {
        activeStripCount * itemsPerStrip
    }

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
    private var scrollRowRecycleTasks: [Int: Task<Void, Never>] = [:]
    private var scrollStripPreloadTask: Task<[Int: StagedSlotPlayback], Never>?
    private var scrollStripPreloadID: UInt64 = 0
    private var preloadedScrollStrip: [Int: StagedSlotPlayback]?
    private var preloadedTargetSlot: Int?
    private var preloadedPlayback: StagedSlotPlayback?

    private var stackLoopTask: Task<Void, Never>?
    private var stackGeneration: UInt64 = 0
    private var stackQuadrantStep: Int = 0
    private var stackOwnedPlaybacks: [(player: AVPlayer, observer: NSObjectProtocol?, itemID: String)] = []

    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    private var currentCellWidth: Double = 200.0
    private var currentCellHeight: Double = 360.0

    private var wasPlayingBeforeBackground = false

    init(
        settings: SettingsStore = SettingsStore(),
        folderScanner: FileFolderScanner = FileFolderScanner(),
        photoService: PhotoLibraryService = PhotoLibraryService(),
        driveService: GoogleDriveService? = nil,
        library: VideoLibrary = VideoLibrary()
    ) {
        self.settings = settings
        self.folderScanner = folderScanner
        self.photoService = photoService
        self.driveService = driveService ?? GoogleDriveService()
        self.library = library
        let initialLayout = settings.gridLayout
        self.gridLayout = initialLayout
        self.isAutoGridSwapEnabled = settings.isAutoGridSwapEnabled
        self.isScrollModeEnabled = false
        self.scrollSpeed = settings.scrollSpeed
        self.scrollDirection = settings.scrollDirection
        self.slots = (0..<initialLayout.slotCount).map { VideoSlotController(index: $0) }
        self.swapQueue = ShuffledSlotQueue(slotCount: initialLayout.slotCount)
        self.isMuted = settings.isMuted
        self.isSloMoEnabled = settings.isSloMoEnabled
        self.isFitModeEnabled = settings.isFitModeEnabled
        self.isStackModeEnabled = settings.isStackModeEnabled
        self.stackDelaySeconds = settings.stackDelaySeconds
        self.swapIntervalSeconds = settings.swapIntervalSeconds
        let initialVisibleStrips = settings.scrollDirection.isHorizontal ? initialLayout.columns : initialLayout.rows
        self.scrollState.rowOffsets = Self.initialScrollOffsets(visibleRows: initialVisibleStrips, extraStrips: 1, direction: settings.scrollDirection)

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

        case .googleDriveFolder(let folderId, let displayName):
            if driveService.isSignedIn {
                await loadGoogleDriveFolder(id: folderId, name: displayName, persist: false)
            } else {
                currentSourceName = displayName
                statusMessage = "Tap Source to sign in to Google Drive."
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

    func selectGoogleDriveFolder(id: String, name: String) async {
        await loadGoogleDriveFolder(id: id, name: name, persist: true)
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

    private func loadGoogleDriveFolder(id: String, name: String, persist: Bool) async {
        isScanning = true
        statusMessage = nil
        stopPlayback(clearSource: false)
        folderScanner.releaseActiveFolder()

        if persist {
            settings.lastSource = .googleDriveFolder(folderId: id, displayName: name)
        }

        do {
            let items = try await driveService.listVideosRecursively(in: id)
            isScanning = false
            currentSourceName = name
            applyLoadedItems(items, emptyMessage: "No .mp4, .mov, or .m4v videos found in “\(name)”.")
        } catch {
            isScanning = false
            currentSourceName = name
            statusMessage = error.localizedDescription
        }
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
        // Release all existing hardware decoders before preparing the new grid/scroll batch
        slots.forEach { $0.stop() }
        playbackGeneration &+= 1
        let generation = playbackGeneration

        let slotCount = activeSlotCount
        if slots.count != slotCount {
            if slots.count > slotCount {
                for idx in slotCount..<slots.count {
                    slots[idx].stop()
                }
                slots = Array(slots.prefix(slotCount))
            } else {
                for idx in slots.count..<slotCount {
                    slots.append(VideoSlotController(index: idx))
                }
            }
        }

        swapQueue = ShuffledSlotQueue(slotCount: gridLayout.slotCount)
        swapsCompletedInCycle = 0
        scrollState.rowOffsets = Self.initialScrollOffsets(visibleRows: visibleStripCount, extraStrips: extraScrollStrips, direction: scrollDirection)
        isPlaying = true
        isPreparingGrid = true
        updateIdleTimer()

        // Pick a generous candidate pool (at least 3 per slot) so no slot is left blank if a clip fails
        let candidateCount = max(slotCount * 3, min(library.count, slotCount * 3))
        let candidates = library.pickRandomItems(count: candidateCount)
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
        let drive = driveService

        // Prepare all slots in parallel (strictly local-only; skip any cloud-only or unreadable items),
        // then start all slots simultaneously
        startupTask = Task { [weak self] in
            guard let self else { return }

            var prepared: [Int: StagedSlotPlayback] = [:]
            var failedIDs: [String] = []
            let maxStartupConcurrency = 4
            await withTaskGroup(of: (Int, StagedSlotPlayback?, [String]).self) { group in
                var nextSlotToEnqueue = 0

                func enqueueNext() {
                    guard nextSlotToEnqueue < slotCount else { return }
                    let slotIndex = nextSlotToEnqueue
                    nextSlotToEnqueue += 1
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
                                photoService: service,
                                driveService: drive
                            ) {
                                return (slotIndex, staged, skipped)
                            }
                            skipped.append(candidate.item.id)
                        }
                        return (slotIndex, nil, skipped)
                    }
                }

                for _ in 0..<min(maxStartupConcurrency, slotCount) {
                    enqueueNext()
                }

                for await (slotIndex, staged, skipped) in group {
                    failedIDs.append(contentsOf: skipped)
                    if let staged {
                        prepared[slotIndex] = staged
                    }
                    enqueueNext()
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else {
                for staged in prepared.values {
                    staged.discard()
                }
                return
            }

            for badID in failedIDs where !badID.hasPrefix("gdrive:") {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count

            // Commit all 4 players in the same turn, then start them together
            self.startupTask = nil
            self.isPreparingGrid = false

            if prepared.isEmpty {
                self.isPlaying = false
                self.updateIdleTimer()
                if case .googleDriveFolder = self.settings.lastSource {
                    let detail = self.driveService.lastErrorDetail.map { "\n\($0)" } ?? ""
                    self.statusMessage = "Could not load videos from “\(self.currentSourceName ?? "Google Drive")”.\(detail)"
                } else {
                    self.statusMessage = "No locally stored videos found in “\(self.currentSourceName ?? "this source")”. Videos stored only in iCloud are skipped."
                }
                return
            }

            for slotIndex in 0..<self.slots.count {
                if let staged = prepared[slotIndex] {
                    self.slots[slotIndex].commit(staged, isMuted: self.isMuted, rate: self.playbackRate, shouldPlay: false)
                }
            }

            if self.isPlaying {
                for slot in self.slots {
                    slot.play()
                }
                if self.isScrollModeEnabled {
                    self.startDisplayLink()
                    self.beginPreloadingNextScrollStrip()
                } else {
                    self.beginPreloadingNextSwap()
                    self.restartSwapTimer()
                }
                if self.isStackModeEnabled {
                    self.startStackLoop()
                }
            }
        }
    }

    func togglePlayPause() {
        guard !library.isEmpty else { return }

        if isPlaying {
            isPlaying = false
            swapLoopTask?.cancel()
            swapLoopTask = nil
            stackLoopTask?.cancel()
            stackLoopTask = nil
            stopDisplayLink()
            slots.forEach { $0.pause() }
            stackOwnedPlaybacks.forEach { $0.player.pause() }
        } else {
            if slots.allSatisfy({ $0.activePlayer == nil }) {
                startGridPlayback()
            } else {
                isPlaying = true
                slots.forEach { $0.play() }
                let rate = playbackRate
                stackOwnedPlaybacks.forEach { $0.player.playImmediately(atRate: rate) }
                if isScrollModeEnabled {
                    startDisplayLink()
                    if preloadedScrollStrip == nil && scrollStripPreloadTask == nil {
                        beginPreloadingNextScrollStrip()
                    }
                } else {
                    if preloadedTargetSlot == nil {
                        beginPreloadingNextSwap()
                    }
                    restartSwapTimer()
                }
                if isStackModeEnabled {
                    startStackLoop(resetCycle: false)
                }
            }
        }
        updateIdleTimer()
    }

    func toggleMute() {
        isMuted.toggle()
        settings.isMuted = isMuted
        configureAudioSession()
        slots.forEach { $0.setMuted(isMuted) }
        stackOwnedPlaybacks.forEach { $0.player.isMuted = isMuted }
    }

    func toggleSloMo() {
        isSloMoEnabled.toggle()
        settings.isSloMoEnabled = isSloMoEnabled
        let rate = playbackRate
        slots.forEach { $0.setPlaybackRate(rate, isPlaying: isPlaying) }
        for entry in stackOwnedPlaybacks {
            entry.player.defaultRate = rate
            if isPlaying {
                entry.player.rate = rate
            }
        }
    }

    func toggleFitMode() {
        isFitModeEnabled.toggle()
        settings.isFitModeEnabled = isFitModeEnabled
    }

    func toggleStackMode() {
        isStackModeEnabled.toggle()
        settings.isStackModeEnabled = isStackModeEnabled
        if isStackModeEnabled {
            if isPlaying && !library.isEmpty && startupTask == nil {
                startStackLoop(resetCycle: true)
            }
        } else {
            clearStackOverlays()
        }
    }

    func setStackDelay(_ seconds: Double) {
        let clamped = min(max(seconds, 0.5), 10.0)
        stackDelaySeconds = clamped
        settings.stackDelaySeconds = clamped
        if isStackModeEnabled && isPlaying && startupTask == nil {
            startStackLoop(resetCycle: false)
        }
    }

    func setSwapInterval(_ seconds: Double) {
        let clamped = seconds <= 0 ? 0 : min(max(seconds, 2.0), 15.0)
        swapIntervalSeconds = clamped
        settings.swapIntervalSeconds = clamped
        if clamped <= 0 {
            swapLoopTask?.cancel()
            swapLoopTask = nil
            clearPreload()
        } else if isPlaying && !isScrollModeEnabled && startupTask == nil {
            if preloadedTargetSlot == nil {
                beginPreloadingNextSwap()
            }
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
            slots[index].commit(ready, isMuted: isMuted, rate: playbackRate, shouldPlay: isPlaying)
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
        let drive = driveService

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
                    photoService: service,
                    driveService: drive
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

            for badID in skippedIDs where !badID.hasPrefix("gdrive:") {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count
            self.manualSwapTasks[index] = nil

            if let stagedResult {
                self.slots[index].commit(stagedResult, isMuted: self.isMuted, rate: self.playbackRate, shouldPlay: self.isPlaying)
            }
        }
    }

    func toggleAutoGridSwap() {
        isAutoGridSwapEnabled.toggle()
        settings.isAutoGridSwapEnabled = isAutoGridSwapEnabled
    }

    func toggleScrollMode() {
        isScrollModeEnabled.toggle()
        settings.isScrollModeEnabled = isScrollModeEnabled

        let wasPlaying = isPlaying
        stopDisplayLink()
        swapLoopTask?.cancel()
        swapLoopTask = nil
        clearPreload()
        scrollRowRecycleTasks.values.forEach { $0.cancel() }
        scrollRowRecycleTasks.removeAll()
        clearScrollStripPreload()
        clearStackOverlays()

        scrollState.rowOffsets = Self.initialScrollOffsets(visibleRows: visibleStripCount, extraStrips: extraScrollStrips, direction: scrollDirection)

        let targetCount = activeSlotCount
        if slots.count > targetCount {
            for idx in targetCount..<slots.count {
                slots[idx].stop()
            }
            slots = Array(slots.prefix(targetCount))
        } else if slots.count < targetCount {
            for idx in slots.count..<targetCount {
                slots.append(VideoSlotController(index: idx))
            }
        }

        if wasPlaying && !library.isEmpty {
            startGridPlayback()
        }
    }

    func setScrollSpeed(_ speed: Double) {
        let clamped = min(max(speed, 20.0), 300.0)
        scrollSpeed = clamped
        settings.scrollSpeed = clamped
    }

    func setScrollDirection(_ newDirection: ScrollDirection) {
        guard newDirection != scrollDirection else { return }
        let axisChanged = newDirection.isHorizontal != scrollDirection.isHorizontal
        let oldSlotCount = activeSlotCount
        scrollDirection = newDirection
        settings.scrollDirection = newDirection
        if axisChanged {
            scrollState.rowOffsets = Self.initialScrollOffsets(visibleRows: visibleStripCount, extraStrips: extraScrollStrips, direction: newDirection)
            if isScrollModeEnabled && activeSlotCount != oldSlotCount {
                let targetCount = activeSlotCount
                if slots.count > targetCount {
                    for idx in targetCount..<slots.count {
                        slots[idx].stop()
                    }
                    slots = Array(slots.prefix(targetCount))
                } else {
                    for idx in slots.count..<targetCount {
                        slots.append(VideoSlotController(index: idx))
                    }
                }
                if isPlaying && !library.isEmpty {
                    startGridPlayback()
                }
            }
        }
    }

    func updateViewportCellSize(width: CGFloat, height: CGFloat) {
        let safeW = Double(width)
        let safeH = Double(height)
        if safeW > 40 { currentCellWidth = safeW }
        if safeH > 40 { currentCellHeight = safeH }
    }

    func setGridLayout(_ newLayout: GridLayout) {
        guard newLayout != gridLayout else { return }

        let oldCount = slots.count
        let wasPlaying = isPlaying

        gridLayout = newLayout
        settings.gridLayout = newLayout
        let newCount = activeSlotCount

        playbackGeneration &+= 1
        swapLoopTask?.cancel()
        swapLoopTask = nil
        stopDisplayLink()
        clearPreload()
        scrollRowRecycleTasks.values.forEach { $0.cancel() }
        scrollRowRecycleTasks.removeAll()
        clearScrollStripPreload()
        clearStackOverlays()
        swapQueue = ShuffledSlotQueue(slotCount: newLayout.slotCount)
        swapsCompletedInCycle = 0
        scrollState.rowOffsets = Self.initialScrollOffsets(visibleRows: visibleStripCount, extraStrips: extraScrollStrips, direction: scrollDirection)

        if isScrollModeEnabled {
            if newCount < oldCount {
                for idx in newCount..<oldCount {
                    slots[idx].stop()
                }
                slots = Array(slots.prefix(newCount))
            } else {
                for idx in oldCount..<newCount {
                    slots.append(VideoSlotController(index: idx))
                }
            }
            if !library.isEmpty && wasPlaying {
                startGridPlayback()
            }
            return
        }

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
                stackLoopTask?.cancel()
                stackLoopTask = nil
                stopDisplayLink()
                slots.forEach { $0.pause() }
                stackOwnedPlaybacks.forEach { $0.player.pause() }
                updateIdleTimer()
            }
        case .active:
            if wasPlayingBeforeBackground && !library.isEmpty {
                wasPlayingBeforeBackground = false
                isPlaying = true
                slots.forEach { $0.play() }
                let rate = playbackRate
                stackOwnedPlaybacks.forEach { $0.player.playImmediately(atRate: rate) }
                if isScrollModeEnabled {
                    startDisplayLink()
                    if preloadedScrollStrip == nil && scrollStripPreloadTask == nil {
                        beginPreloadingNextScrollStrip()
                    }
                } else {
                    if preloadedTargetSlot == nil {
                        beginPreloadingNextSwap()
                    }
                    restartSwapTimer()
                }
                if isStackModeEnabled {
                    startStackLoop(resetCycle: false)
                }
                updateIdleTimer()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Scrolling Wall DisplayLink & Row Recycling

    private static func initialScrollOffsets(visibleRows: Int, extraStrips: Int, direction: ScrollDirection) -> [Double] {
        let totalStrips = visibleRows + extraStrips
        if direction.isPositiveDirection {
            return (0..<totalStrips).map { Double($0 - extraStrips) }
        } else {
            return (0..<totalStrips).map { Double($0) }
        }
    }

    private func startDisplayLink() {
        stopDisplayLink()
        lastDisplayLinkTimestamp = 0
        let proxy = DisplayLinkProxy()
        proxy.onTick = { [weak self] link in
            self?.handleDisplayLinkTick(link)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLinkProxy = proxy
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy?.onTick = nil
        displayLinkProxy = nil
        lastDisplayLinkTimestamp = 0
    }

    private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard isScrollModeEnabled, isPlaying else { return }

        if lastDisplayLinkTimestamp == 0 {
            lastDisplayLinkTimestamp = link.timestamp
            return
        }

        let dt = min(max(link.timestamp - lastDisplayLinkTimestamp, 0), 0.05)
        lastDisplayLinkTimestamp = link.timestamp

        let cellSpan = scrollDirection.isHorizontal ? currentCellWidth : currentCellHeight
        let deltaStrips = (scrollSpeed * dt) / max(cellSpan, 60.0)
        let signedDelta = scrollDirection.isPositiveDirection ? deltaStrips : -deltaStrips
        let visibleStrips = Double(scrollDirection.isHorizontal ? gridLayout.columns : gridLayout.rows)

        var updated = scrollState.rowOffsets
        guard updated.count == activeStripCount else { return }

        for i in 0..<updated.count {
            updated[i] += signedDelta
        }

        var stripsToRecycle: [Int] = []
        if !scrollDirection.isPositiveDirection {
            // Up or Left: exits at <= -1.0, wraps to far edge
            for i in 0..<updated.count where updated[i] <= -1.0 {
                let maxOffset = updated.max() ?? visibleStrips
                updated[i] = maxOffset + 1.0
                stripsToRecycle.append(i)
            }
        } else {
            // Down or Right: exits at >= visibleStrips, wraps to near edge
            for i in 0..<updated.count where updated[i] >= visibleStrips {
                let minOffset = updated.min() ?? 0.0
                updated[i] = minOffset - 1.0
                stripsToRecycle.append(i)
            }
        }

        scrollState.rowOffsets = updated

        for strip in stripsToRecycle {
            recycleScrollRow(strip)
        }
    }

    private func clearScrollStripPreload() {
        scrollStripPreloadID &+= 1
        scrollStripPreloadTask?.cancel()
        scrollStripPreloadTask = nil
        if let staged = preloadedScrollStrip {
            for item in staged.values {
                item.discard()
            }
            preloadedScrollStrip = nil
        }
    }

    /// Preloads a full strip of ready-to-play, seeked videos off-screen ahead of time
    /// so the next wrapped scroll strip commits instantaneously without any blank gap.
    private func beginPreloadingNextScrollStrip() {
        clearScrollStripPreload()
        guard isScrollModeEnabled, isPlaying, canPreloadScrollStrip, !library.isEmpty else { return }

        let stripSize = itemsPerStrip
        guard stripSize > 0 else { return }

        let activeIDs = Set(slots.compactMap { $0.currentItem?.id })
        let candidates = library.pickRandomItems(count: max(stripSize * 3, min(library.count, stripSize * 3)), excluding: activeIDs)
        guard !candidates.isEmpty else { return }

        let generation = playbackGeneration
        let preloadID = scrollStripPreloadID
        let muted = isMuted
        let service = photoService
        let drive = driveService

        scrollStripPreloadTask = Task { [weak self] in
            var prepared: [Int: StagedSlotPlayback] = [:]
            var skippedIDs: [String] = []

            await withTaskGroup(of: (Int, StagedSlotPlayback?, [String]).self) { group in
                for itemIdx in 0..<stripSize {
                    let primary = candidates[itemIdx % candidates.count]
                    var list = [primary]
                    if candidates.count > stripSize {
                        for extra in stride(from: stripSize + itemIdx, to: candidates.count, by: stripSize) {
                            list.append(candidates[extra])
                        }
                    }

                    group.addTask {
                        var skipped: [String] = []
                        for item in list {
                            if Task.isCancelled { return (itemIdx, nil, skipped) }
                            if let staged = await VideoSlotController.prepareStaged(
                                item: item,
                                totalInstances: 1,
                                instanceIndex: 0,
                                isMuted: muted,
                                photoService: service,
                                driveService: drive
                            ) {
                                return (itemIdx, staged, skipped)
                            }
                            skipped.append(item.id)
                        }
                        return (itemIdx, nil, skipped)
                    }
                }

                for await (itemIdx, staged, skipped) in group {
                    skippedIDs.append(contentsOf: skipped)
                    if let staged {
                        prepared[itemIdx] = staged
                    }
                }
            }

            guard let self, !Task.isCancelled, self.playbackGeneration == generation else {
                for staged in prepared.values {
                    staged.discard()
                }
                return [:]
            }

            for badID in skippedIDs where !badID.hasPrefix("gdrive:") {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count

            // Only cache if nobody already claimed this preload task
            if self.scrollStripPreloadID == preloadID {
                self.preloadedScrollStrip = prepared
                self.scrollStripPreloadTask = nil
            }
            return prepared
        }
    }

    private func commitStagedStrip(_ prepared: [Int: StagedSlotPlayback], toRow rowIndex: Int) {
        let stripSize = itemsPerStrip
        let startSlot = rowIndex * stripSize
        for (itemIdx, staged) in prepared {
            let slotIndex = startSlot + itemIdx
            if slotIndex < slots.count {
                slots[slotIndex].commit(staged, isMuted: isMuted, rate: playbackRate, shouldPlay: isPlaying)
            } else {
                staged.discard()
            }
        }
    }

    private func recycleScrollRow(_ rowIndex: Int) {
        guard !library.isEmpty else { return }
        let stripSize = itemsPerStrip
        let startSlot = rowIndex * stripSize
        let endSlot = min(startSlot + stripSize, slots.count)
        guard startSlot < endSlot else { return }

        scrollRowRecycleTasks[rowIndex]?.cancel()

        // Fast path: commit the already-preloaded off-screen strip instantaneously (zero blank frame),
        // then start preloading the next strip shortly after old decoders are released.
        if let ready = preloadedScrollStrip {
            preloadedScrollStrip = nil
            scrollStripPreloadTask = nil
            commitStagedStrip(ready, toRow: rowIndex)
            let gen = playbackGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                if self.preloadedScrollStrip == nil && self.scrollStripPreloadTask == nil {
                    self.beginPreloadingNextScrollStrip()
                }
            }
            return
        }

        // In-flight path: claim and await the background preload that is already underway
        if let inFlight = scrollStripPreloadTask {
            scrollStripPreloadID &+= 1
            scrollStripPreloadTask = nil
            let generation = playbackGeneration

            scrollRowRecycleTasks[rowIndex] = Task { [weak self] in
                let prepared = await inFlight.value
                guard let self, !Task.isCancelled, self.playbackGeneration == generation else {
                    for staged in prepared.values {
                        staged.discard()
                    }
                    return
                }
                self.scrollRowRecycleTasks[rowIndex] = nil
                self.commitStagedStrip(prepared, toRow: rowIndex)
                if self.preloadedScrollStrip == nil && self.scrollStripPreloadTask == nil {
                    self.beginPreloadingNextScrollStrip()
                }
            }
            return
        }

        // Release the wrapped strip's old hardware decoders immediately while it is completely off-screen
        // (with extraScrollStrips == 2 it has a full tile-height runway before entering the viewport)
        // so total concurrent decoders stay strictly bounded.
        if !canPreloadScrollStrip {
            for slotIndex in startSlot..<endSlot {
                slots[slotIndex].stop()
            }
        }

        let activeIDs = Set(slots.compactMap { $0.currentItem?.id })
        let candidates = library.pickRandomItems(count: max(stripSize * 3, min(library.count, stripSize * 3)), excluding: activeIDs)
        guard !candidates.isEmpty else { return }

        let generation = playbackGeneration
        let muted = isMuted
        let service = photoService
        let drive = driveService

        scrollRowRecycleTasks[rowIndex] = Task { [weak self] in
            var prepared: [Int: StagedSlotPlayback] = [:]
            var skippedIDs: [String] = []

            await withTaskGroup(of: (Int, StagedSlotPlayback?, [String]).self) { group in
                for itemIdx in 0..<(endSlot - startSlot) {
                    let slotIndex = startSlot + itemIdx
                    let primary = candidates[itemIdx % candidates.count]
                    var list = [primary]
                    if candidates.count > stripSize {
                        for extra in stride(from: stripSize + itemIdx, to: candidates.count, by: stripSize) {
                            list.append(candidates[extra])
                        }
                    }

                    group.addTask {
                        var skipped: [String] = []
                        for item in list {
                            if Task.isCancelled { return (slotIndex, nil, skipped) }
                            if let staged = await VideoSlotController.prepareStaged(
                                item: item,
                                totalInstances: 1,
                                instanceIndex: 0,
                                isMuted: muted,
                                photoService: service,
                                driveService: drive
                            ) {
                                return (slotIndex, staged, skipped)
                            }
                            skipped.append(item.id)
                        }
                        return (slotIndex, nil, skipped)
                    }
                }

                for await (slotIndex, staged, skipped) in group {
                    skippedIDs.append(contentsOf: skipped)
                    if let staged {
                        prepared[slotIndex] = staged
                    }
                }
            }

            guard let self, !Task.isCancelled, self.playbackGeneration == generation else {
                for staged in prepared.values {
                    staged.discard()
                }
                return
            }

            for badID in skippedIDs where !badID.hasPrefix("gdrive:") {
                self.library.removeItem(id: badID)
            }
            self.videoCount = self.library.count
            self.scrollRowRecycleTasks[rowIndex] = nil

            for (slotIndex, staged) in prepared where slotIndex < self.slots.count {
                self.slots[slotIndex].commit(staged, isMuted: self.isMuted, rate: self.playbackRate, shouldPlay: self.isPlaying)
            }
            if self.preloadedScrollStrip == nil && self.scrollStripPreloadTask == nil {
                self.beginPreloadingNextScrollStrip()
            }
        }
    }

    // MARK: - Preloaded Single-Tile Swapping Loop

    private func cancelBackgroundTasks() {
        startupTask?.cancel()
        startupTask = nil
        swapLoopTask?.cancel()
        swapLoopTask = nil
        stopDisplayLink()
        manualSwapTasks.values.forEach { $0.cancel() }
        manualSwapTasks.removeAll()
        scrollRowRecycleTasks.values.forEach { $0.cancel() }
        scrollRowRecycleTasks.removeAll()
        clearScrollStripPreload()
        clearStackOverlays()
        clearStackOverlays()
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
        guard swapIntervalSeconds > 0, !library.isEmpty else { return }

        let targetIndex = swapQueue.nextSlotIndex()
        guard targetIndex < slots.count else { return }

        let activeIDs = Set(slots.compactMap { $0.currentItem?.id })
        let candidates = library.pickRandomItems(count: min(library.count, 5), excluding: activeIDs)
        guard !candidates.isEmpty else { return }

        preloadedTargetSlot = targetIndex
        let generation = playbackGeneration
        let muted = isMuted
        let service = photoService
        let drive = driveService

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
                    photoService: service,
                    driveService: drive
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
            for badID in skippedIDs where !badID.hasPrefix("gdrive:") {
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
            slots[targetIndex].commit(staged, isMuted: isMuted, rate: playbackRate, shouldPlay: true)
            swapsCompletedInCycle += 1

            // If Auto Grid Swap is enabled and every tile in the current grid has been replaced,
            // switch between 2x2 and 3x3 now
            if swapsCompletedInCycle >= gridLayout.slotCount {
                swapsCompletedInCycle = 0
                if isAutoGridSwapEnabled {
                    setGridLayout(gridLayout.next)
                    return
                }
            }
        }

        // Immediately start preloading the next quadrant so it's ready for the next tick
        beginPreloadingNextSwap()
    }

    private func restartSwapTimer() {
        swapLoopTask?.cancel()
        swapLoopTask = nil
        let interval = swapIntervalSeconds
        guard interval > 0 else { return }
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

    // MARK: - Stackable 4-Corner Overlay Mode

    private func clearStackOverlays(keepLoopRunning: Bool = false) {
        if !keepLoopRunning {
            stackGeneration &+= 1
            stackLoopTask?.cancel()
            stackLoopTask = nil
        }
        stackQuadrantStep = 0
        slots.forEach { $0.clearStackPlayers() }

        let oldEntries = stackOwnedPlaybacks
        stackOwnedPlaybacks.removeAll()
        for entry in oldEntries {
            if let obs = entry.observer {
                NotificationCenter.default.removeObserver(obs)
            }
            entry.player.pause()
            entry.player.replaceCurrentItem(with: nil)
        }
    }

    private func startStackLoop(resetCycle: Bool = true) {
        stackLoopTask?.cancel()
        stackLoopTask = nil
        if resetCycle {
            clearStackOverlays()
        }
        guard isStackModeEnabled, isPlaying, !library.isEmpty else { return }

        stackGeneration &+= 1
        let stackGen = stackGeneration
        let generation = playbackGeneration

        stackLoopTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                guard let self else { break }
                let delay = max(0.5, self.stackDelaySeconds)
                try? await clock.sleep(for: .seconds(delay))
                guard !Task.isCancelled,
                      self.isStackModeEnabled,
                      self.isPlaying,
                      self.playbackGeneration == generation,
                      self.stackGeneration == stackGen else {
                    break
                }
                await self.performStackTick(generation: generation, stackGen: stackGen)
            }
        }
    }

    private func performStackTick(generation: UInt64, stackGen: UInt64) async {
        guard isStackModeEnabled, isPlaying, playbackGeneration == generation, stackGeneration == stackGen else { return }
        guard !library.isEmpty, !slots.isEmpty else { return }

        if stackQuadrantStep < 4 {
            // Clockwise corners: 0 = Top-Left, 1 = Top-Right, 2 = Bottom-Right, 3 = Bottom-Left
            let quadIndex = stackQuadrantStep
            stackQuadrantStep += 1

            let slotCount = slots.count
            // Every tile gets its own distinct random video for this quadrant
            let uniqueCount = slotCount

            var excludedIDs = Set(slots.compactMap { $0.currentItem?.id })
            for entry in stackOwnedPlaybacks {
                excludedIDs.insert(entry.itemID)
            }

            let candidates = library.pickRandomItems(
                count: max(uniqueCount * 3, min(library.count, uniqueCount * 3)),
                excluding: excludedIDs
            )
            guard !candidates.isEmpty else { return }

            let muted = isMuted
            let service = photoService
            let drive = driveService
            let lowRes = CGSize(width: 480, height: 480)

            var preparedBySlot: [Int: StagedSlotPlayback] = [:]
            await withTaskGroup(of: (Int, StagedSlotPlayback?).self) { group in
                for slotIndex in 0..<uniqueCount {
                    var list = [candidates[slotIndex % candidates.count]]
                    if candidates.count > uniqueCount {
                        for extra in stride(from: uniqueCount + slotIndex, to: candidates.count, by: uniqueCount) {
                            list.append(candidates[extra])
                        }
                    }
                    group.addTask {
                        for item in list {
                            if Task.isCancelled { return (slotIndex, nil) }
                            if let staged = await VideoSlotController.prepareStaged(
                                item: item,
                                totalInstances: 1,
                                instanceIndex: 0,
                                isMuted: muted,
                                photoService: service,
                                driveService: drive,
                                maxResolution: lowRes
                            ) {
                                return (slotIndex, staged)
                            }
                        }
                        return (slotIndex, nil)
                    }
                }

                for await (slotIndex, staged) in group {
                    if let staged {
                        preparedBySlot[slotIndex] = staged
                    }
                }
            }

            guard !Task.isCancelled,
                  isStackModeEnabled,
                  isPlaying,
                  playbackGeneration == generation,
                  stackGeneration == stackGen else {
                preparedBySlot.values.forEach { $0.discard() }
                return
            }

            guard !preparedBySlot.isEmpty else { return }

            let rate = playbackRate
            for (slotIndex, staged) in preparedBySlot where slotIndex < slots.count {
                let obs = staged.takeEndObserver()
                staged.player.isMuted = isMuted
                staged.player.defaultRate = rate
                stackOwnedPlaybacks.append((player: staged.player, observer: obs, itemID: staged.item.id))
                slots[slotIndex].setStackPlayer(staged.player, forQuadrant: quadIndex)
                staged.player.playImmediately(atRate: rate)
            }

            // Once all 4 corners cover 100% of each base tile in 2x2 grid mode, pause hidden base tiles
            if quadIndex == 3 && !isScrollModeEnabled && slotCount <= 4 {
                slots.forEach { $0.pause() }
            }
        } else {
            // All 4 corners have been stacked: refresh base videos (in Grid mode), then clear stack overlays
            stackQuadrantStep = 0

            if !isScrollModeEnabled {
                await refreshBaseSlotsUnderStack(generation: generation, stackGen: stackGen)
            }

            guard !Task.isCancelled,
                  isStackModeEnabled,
                  isPlaying,
                  playbackGeneration == generation,
                  stackGeneration == stackGen else {
                return
            }

            clearStackOverlays(keepLoopRunning: true)
            slots.forEach { $0.play() }
        }
    }

    private func refreshBaseSlotsUnderStack(generation: UInt64, stackGen: UInt64) async {
        let slotCount = slots.count
        guard slotCount > 0, !library.isEmpty else { return }

        var excludedIDs = Set(slots.compactMap { $0.currentItem?.id })
        for entry in stackOwnedPlaybacks {
            excludedIDs.insert(entry.itemID)
        }
        let candidates = library.pickRandomItems(
            count: max(slotCount * 3, min(library.count, slotCount * 3)),
            excluding: excludedIDs
        )
        guard !candidates.isEmpty else { return }

        let muted = isMuted
        let service = photoService
        let drive = driveService

        var prepared: [Int: StagedSlotPlayback] = [:]
        await withTaskGroup(of: (Int, StagedSlotPlayback?).self) { group in
            for slotIndex in 0..<slotCount {
                var list = [candidates[slotIndex % candidates.count]]
                if candidates.count > slotCount {
                    for extra in stride(from: slotCount + slotIndex, to: candidates.count, by: slotCount) {
                        list.append(candidates[extra])
                    }
                }
                group.addTask {
                    for item in list {
                        if Task.isCancelled { return (slotIndex, nil) }
                        if let staged = await VideoSlotController.prepareStaged(
                            item: item,
                            totalInstances: 1,
                            instanceIndex: 0,
                            isMuted: muted,
                            photoService: service,
                            driveService: drive
                        ) {
                            return (slotIndex, staged)
                        }
                    }
                    return (slotIndex, nil)
                }
            }
            for await (slotIndex, staged) in group {
                if let staged {
                    prepared[slotIndex] = staged
                }
            }
        }

        guard !Task.isCancelled,
              isStackModeEnabled,
              isPlaying,
              playbackGeneration == generation,
              stackGeneration == stackGen else {
            prepared.values.forEach { $0.discard() }
            return
        }

        for (slotIndex, staged) in prepared where slotIndex < slots.count {
            slots[slotIndex].commit(staged, isMuted: isMuted, rate: playbackRate, shouldPlay: true)
        }

        // Brief buffer delay so refreshed base videos render their first frame before clearing overlays
        try? await Task.sleep(for: .milliseconds(450))
    }
}
