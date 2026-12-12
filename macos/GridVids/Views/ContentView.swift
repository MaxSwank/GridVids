import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine: GridPlaybackEngine
    @Environment(\.scenePhase) private var scenePhase

    @State private var showControls = true
    @State private var showFolderImporter = false
    @State private var showPhotoAlbumPicker = false
    @State private var showGoogleDrivePicker = false
    @State private var showSMBPicker = false
    @State private var showSettings = false
    @State private var autoHideTask: Task<Void, Never>?

    @State private var dragStartValue: Double?
    @State private var activeSwipeMode: VerticalSwipeGestureMode?
    @State private var scrubSlotID: Int?
    @State private var scrubQuadrant: Int?
    @State private var scrubStartTime: Double = 0
    @State private var scrubDuration: Double = 0
    @State private var scrubLastTargetTime: Double = 0
    @State private var lastScrubSeekTimestamp: CFTimeInterval = 0
    @State private var viewportWidth: CGFloat = 900
    @State private var isPanningZoom = false
    @State private var focusedVideo: FocusedVideoState?
    @State private var isFocusedVideoExpanded = false
    @State private var focusDismissTask: Task<Void, Never>?
    @State private var zoomScale: CGFloat = 1.0
    @State private var zoomBaseScale: CGFloat = 1.0
    @State private var zoomOffset: CGSize = .zero
    @State private var panBaseOffset: CGSize = .zero
    @State private var gestureHUDIcon: String?
    @State private var gestureHUDLabel: String?
    @State private var gestureHUDProgress: Double?
    @State private var hudHideTask: Task<Void, Never>?

    private let autoHideDelaySeconds: Double = 4.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Adaptive edge-to-edge Grid or Scrolling Wall (iPhone, iPad, iPhone Duo, portrait & landscape)
            GeometryReader { geo in
                let rows = engine.gridLayout.rows
                let cols = engine.gridLayout.columns
                let tileWidth = geo.size.width / CGFloat(cols)
                let tileHeight = geo.size.height / CGFloat(rows)

                ZStack {
                    Group {
                        if engine.isScrollModeEnabled {
                            ScrollingWallGridView(
                                engine: engine,
                                scrollState: engine.scrollState,
                                cols: cols,
                                tileWidth: tileWidth,
                                tileHeight: tileHeight,
                                totalWidth: geo.size.width,
                                totalHeight: geo.size.height,
                                onSingleTap: { toggleControls() },
                                onScrubChanged: { slot, quadrant, translation in
                                    handleTileScrubChanged(slot: slot, quadrant: quadrant, translation: translation)
                                },
                                onScrubEnded: { slot, quadrant in
                                    handleTileScrubEnded(slot: slot, quadrant: quadrant)
                                },
                                onLongPressStart: { slot, quadrant, rect in
                                    handleTileLongPressStart(slot: slot, quadrant: quadrant, originRect: rect)
                                },
                                onLongPressEnd: {
                                    dismissFocusedVideo()
                                }
                            )
                        } else if engine.isFitModeEnabled {
                            // Seamless native-aspect-ratio Fit grid: zero black bars or gaps,
                            // centered on screen and extending off-edge as needed
                            VStack(spacing: 0) {
                                ForEach(0..<rows, id: \.self) { row in
                                    fitRowView(
                                        startSlot: row * cols,
                                        count: cols,
                                        rowHeight: tileHeight,
                                        viewportWidth: geo.size.width
                                    )
                                }
                            }
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                            .clipped()
                        } else {
                            VStack(spacing: 0) {
                                ForEach(0..<rows, id: \.self) { row in
                                    HStack(spacing: 0) {
                                        ForEach(0..<cols, id: \.self) { col in
                                            let index = row * cols + col
                                            if index < engine.slots.count {
                                                tileCell(index: index, width: tileWidth, height: tileHeight)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .scaleEffect(zoomScale)
                    .offset(zoomOffset)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .onAppear {
                        viewportWidth = geo.size.width
                        engine.updateViewportCellSize(width: tileWidth, height: tileHeight)
                    }
                    .onChange(of: geo.size) { _, newSize in
                        viewportWidth = newSize.width
                        engine.updateViewportCellSize(
                            width: newSize.width / CGFloat(cols),
                            height: newSize.height / CGFloat(rows)
                        )
                        zoomOffset = clampedZoomOffset(zoomOffset, scale: zoomScale, in: newSize)
                        panBaseOffset = zoomOffset
                    }
                    .simultaneousGesture(pinchToZoomGesture(in: geo.size))
                    .simultaneousGesture(leftSideVerticalDragGesture(in: geo.size))

                    // Full-screen long-press zoom overlay
                    if let focused = focusedVideo,
                       let player = focused.slot.player(forQuadrant: focused.quadrant) {
                        ZStack {
                            Color.black
                                .opacity(isFocusedVideoExpanded ? 1.0 : 0.0)
                                .ignoresSafeArea()

                            VideoTileView(player: player)
                                .frame(
                                    width: isFocusedVideoExpanded ? geo.size.width : max(focused.originRect.width, 1),
                                    height: isFocusedVideoExpanded ? geo.size.height : max(focused.originRect.height, 1)
                                )
                                .clipped()
                                .position(
                                    x: isFocusedVideoExpanded ? geo.size.width / 2 : focused.originRect.midX,
                                    y: isFocusedVideoExpanded ? geo.size.height / 2 : focused.originRect.midY
                                )
                        }
                        .allowsHitTesting(false)
                        .zIndex(10)
                    }
                }
                .coordinateSpace(name: "gridCanvas")
            }
            .ignoresSafeArea()

            // Empty / Loading / Error state
            if engine.isScanning || engine.isPreparingGrid {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                    Text(engine.isScanning ? "Scanning videos…" : "Loading videos…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .environment(\.colorScheme, .dark)
            } else if engine.videoCount == 0 || (!engine.hasActivePlayback && !engine.isPlaying) {
                emptyStateView
            }

            // Auto-hiding floating controls
            if showControls && engine.videoCount > 0 && engine.hasActivePlayback {
                ControlOverlayView(
                    engine: engine,
                    onPickFolder: { showFolderImporter = true },
                    onPickPhotoAlbum: { showPhotoAlbumPicker = true },
                    onPickGoogleDrive: { showGoogleDrivePicker = true },
                    onPickSMB: { showSMBPicker = true },
                    onOpenSettings: { showSettings = true },
                    onUserInteraction: { scheduleAutoHide() }
                )
                .transition(.opacity)
            }

            // Floating HUD pill for left-side vertical drag gesture
            if let icon = gestureHUDIcon,
               let label = gestureHUDLabel,
               let progress = gestureHUDProgress {
                gestureHUDView(icon: icon, label: label, progress: progress)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .allowsHitTesting(false)
            }
        }
        .onContinuousHover { phase in
            if case .active = phase, engine.videoCount > 0 {
                if !showControls {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls = true
                    }
                }
                scheduleAutoHide()
            }
        }
        .fileImporter(
            isPresented: $showFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let folderURL = urls.first {
                    Task {
                        await engine.selectFolder(url: folderURL)
                        scheduleAutoHide()
                    }
                }
            case .failure:
                break
            }
        }
        .sheet(isPresented: $showPhotoAlbumPicker) {
            PhotoAlbumPickerView(photoService: engine.photoService) { album in
                Task {
                    await engine.selectPhotoAlbum(id: album.id, name: album.title)
                    scheduleAutoHide()
                }
            }
        }
        .sheet(isPresented: $showGoogleDrivePicker) {
            GoogleDrivePickerView(driveService: engine.driveService) { folder in
                Task {
                    await engine.selectGoogleDriveFolder(id: folder.id, name: folder.name)
                    scheduleAutoHide()
                }
            }
        }
        .sheet(isPresented: $showSMBPicker) {
            SMBDrivePickerView(smbService: engine.smbService) { connection, password, share, folderPath, displayName in
                Task {
                    await engine.selectSMBFolder(
                        connection: connection,
                        password: password,
                        share: share,
                        folderPath: folderPath,
                        displayName: displayName
                    )
                    scheduleAutoHide()
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(engine: engine)
        }
        .onChange(of: scenePhase) { _, newPhase in
            engine.handleScenePhase(newPhase)
        }
        .onChange(of: engine.isPinchToZoomEnabled) { _, enabled in
            if !enabled {
                resetZoom()
            }
        }
        .onChange(of: engine.isPlaying) { _, playing in
            if playing {
                scheduleAutoHide()
            } else {
                autoHideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) {
                    showControls = true
                }
            }
        }
    }

    private func fitRowView(startSlot: Int, count: Int, rowHeight: CGFloat, viewportWidth: CGFloat) -> some View {
        let ratios: [CGFloat] = (0..<count).map { offset in
            let idx = startSlot + offset
            return idx < engine.slots.count ? engine.slots[idx].aspectRatio : (16.0 / 9.0)
        }
        let naturalWidths = ratios.map { rowHeight * $0 }
        let totalNaturalWidth = naturalWidths.reduce(0, +)
        // If all tiles in this row are narrow (e.g. portrait clips on wide screen), scale up so no black bars appear on left/right
        let scale = (totalNaturalWidth > 0 && totalNaturalWidth < viewportWidth) ? (viewportWidth / totalNaturalWidth) : 1.0
        let finalHeight = rowHeight * scale

        return HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { offset in
                let idx = startSlot + offset
                if idx < engine.slots.count {
                    tileCell(index: idx, width: naturalWidths[offset] * scale, height: finalHeight)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .frame(width: viewportWidth, height: finalHeight, alignment: .center)
        .clipped()
    }

    private func tileCell(index: Int, width: CGFloat, height: CGFloat) -> some View {
        let slot = engine.slots[index]
        return StackableTileView(
            slot: slot,
            width: width,
            height: height,
            onSingleTap: { toggleControls() },
            onDoubleTap: { engine.swapSlotImmediately(at: index) },
            onScrubChanged: { quadrant, translation in
                handleTileScrubChanged(slot: slot, quadrant: quadrant, translation: translation)
            },
            onScrubEnded: { quadrant in
                handleTileScrubEnded(slot: slot, quadrant: quadrant)
            },
            onLongPressStart: { quadrant, rect in
                handleTileLongPressStart(slot: slot, quadrant: quadrant, originRect: rect)
            },
            onLongPressEnd: {
                dismissFocusedVideo()
            }
        )
    }

    private var emptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 48))
                .foregroundStyle(.white.opacity(0.9))

            Text("GridVids")
                .font(.title.bold())
                .foregroundStyle(.white)

            if let message = engine.statusMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            } else {
                Text("Select a folder from Files/USB, Photos, Google Drive, or an SMB network drive.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            VStack(spacing: 12) {
                if engine.videoCount > 0 && !engine.hasActivePlayback {
                    Button {
                        engine.startGridPlayback()
                    } label: {
                        Label("Retry Playback", systemImage: "arrow.clockwise")
                            .frame(maxWidth: 260)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                Button {
                    showFolderImporter = true
                } label: {
                    Label("Select Files / USB Folder", systemImage: "folder.fill")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    showPhotoAlbumPicker = true
                } label: {
                    Label("Select Photos Album", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .controlSize(.large)

                Button {
                    showGoogleDrivePicker = true
                } label: {
                    Label("Select Google Drive Folder", systemImage: "icloud.and.arrow.down")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .controlSize(.large)

                Button {
                    showSMBPicker = true
                } label: {
                    Label("Select SMB Network Drive", systemImage: "externaldrive.connected.to.line.below")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .controlSize(.large)

                Button {
                    showSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape.fill")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.8))
                .controlSize(.large)
            }
        }
        .padding(28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
        .padding(24)
    }

    private func toggleControls() {
        guard engine.videoCount > 0 else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHide()
        } else {
            autoHideTask?.cancel()
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard engine.isPlaying else { return }
        let delay = autoHideDelaySeconds
        autoHideTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                showControls = false
            }
        }
    }

    private func pinchToZoomGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard engine.videoCount > 0,
                      engine.hasActivePlayback,
                      engine.isPinchToZoomEnabled else {
                    return
                }
                let nextScale = min(max(zoomBaseScale * value.magnification, 1.0), 4.0)
                zoomScale = nextScale
                zoomOffset = clampedZoomOffset(zoomOffset, scale: nextScale, in: size)
                showGestureHUD(
                    icon: "magnifyingglass",
                    label: String(format: "Zoom %.1fx", nextScale),
                    progress: Double((nextScale - 1.0) / 3.0)
                )
            }
            .onEnded { _ in
                guard engine.isPinchToZoomEnabled else { return }
                if zoomScale <= 1.02 {
                    resetZoom()
                } else {
                    zoomBaseScale = zoomScale
                    panBaseOffset = zoomOffset
                }
                scheduleGestureHUDHide()
            }
    }

    private func resetZoom() {
        withAnimation(.easeOut(duration: 0.2)) {
            zoomScale = 1.0
            zoomOffset = .zero
        }
        zoomBaseScale = 1.0
        panBaseOffset = .zero
    }

    private func clampedZoomOffset(_ proposed: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let maxX = (size.width * (scale - 1.0)) / 2.0
        let maxY = (size.height * (scale - 1.0)) / 2.0
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func leftSideVerticalDragGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard engine.videoCount > 0, engine.hasActivePlayback, scrubSlotID == nil, focusedVideo == nil else {
                    return
                }

                // Determine whether drag started in the left or right vertical-drag zone
                let zoneMode: VerticalSwipeGestureMode
                if let activeSwipeMode {
                    zoneMode = activeSwipeMode
                } else if value.startLocation.x <= size.width * 0.35 {
                    zoneMode = engine.leftSwipeGestureMode
                } else if value.startLocation.x >= size.width * 0.65 {
                    zoneMode = engine.rightSwipeGestureMode
                } else {
                    zoneMode = .off
                }

                // Handle left/right vertical drag (Scroll Speed / Volume) if enabled and not panning zoom
                let isMostlyVertical = abs(value.translation.height) > abs(value.translation.width)
                if !isPanningZoom,
                   zoneMode != .off,
                   (activeSwipeMode != nil || isMostlyVertical) {
                    if activeSwipeMode == nil {
                        activeSwipeMode = zoneMode
                    }
                    let dragSpan = max(size.height * 0.55, 160)
                    let deltaFraction = Double(-value.translation.height / dragSpan)

                    switch zoneMode {
                    case .off:
                        break
                    case .scrollSpeed:
                        if dragStartValue == nil {
                            dragStartValue = engine.scrollSpeed
                        }
                        let base = dragStartValue ?? engine.scrollSpeed
                        let clamped = min(max(base + deltaFraction * 280.0, 20.0), 300.0)
                        engine.setScrollSpeed(clamped)
                        showGestureHUD(
                            icon: "gauge.medium",
                            label: "Speed \(Int(clamped.rounded()))",
                            progress: (clamped - 20.0) / 280.0
                        )
                    case .volume:
                        if dragStartValue == nil {
                            dragStartValue = engine.isMuted ? 0.0 : Double(engine.volume)
                        }
                        let base = dragStartValue ?? Double(engine.volume)
                        let clamped = min(max(base + deltaFraction, 0.0), 1.0)
                        engine.setVolume(Float(clamped))
                        let percent = Int((clamped * 100.0).rounded())
                        let icon = percent == 0 ? "speaker.slash.fill" : (percent < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        let label = percent == 0 ? "Muted" : "Volume \(percent)%"
                        showGestureHUD(icon: icon, label: label, progress: clamped)
                    }
                    return
                }

                // Pan around the window while zoomed in
                if engine.isPinchToZoomEnabled && zoomScale > 1.01 {
                    isPanningZoom = true
                    let proposed = CGSize(
                        width: panBaseOffset.width + value.translation.width,
                        height: panBaseOffset.height + value.translation.height
                    )
                    zoomOffset = clampedZoomOffset(proposed, scale: zoomScale, in: size)
                }
            }
            .onEnded { _ in
                if dragStartValue != nil || activeSwipeMode != nil {
                    dragStartValue = nil
                    activeSwipeMode = nil
                    scheduleGestureHUDHide()
                }
                if isPanningZoom {
                    isPanningZoom = false
                    panBaseOffset = zoomOffset
                }
            }
    }

    private func handleTileScrubChanged(slot: VideoSlotController, quadrant: Int?, translation: CGSize) {
        guard engine.videoCount > 0,
              engine.hasActivePlayback,
              engine.horizontalSwipeGestureMode == .scrub,
              zoomScale <= 1.01,
              activeSwipeMode == nil,
              !isPanningZoom else {
            return
        }

        if scrubSlotID == nil {
            guard abs(translation.width) > abs(translation.height) * 1.15 else { return }
            let duration = slot.durationSeconds(forQuadrant: quadrant)
            guard duration > 0.5 else { return }
            scrubSlotID = slot.id
            scrubQuadrant = quadrant
            scrubStartTime = slot.currentTimeSeconds(forQuadrant: quadrant)
            scrubDuration = duration
            scrubLastTargetTime = scrubStartTime
            lastScrubSeekTimestamp = 0
        }

        guard scrubSlotID == slot.id, scrubQuadrant == quadrant else { return }

        let duration = max(scrubDuration, 1.0)
        let fullWidthSpan = duration <= 60.0 ? duration : min(max(duration * 0.25, 60.0), 180.0)
        let deltaSeconds = Double(translation.width / max(viewportWidth, 300)) * fullWidthSpan
        let targetTime = min(max(scrubStartTime + deltaSeconds, 0), max(duration - 0.1, 0))
        scrubLastTargetTime = targetTime

        let now = CACurrentMediaTime()
        if now - lastScrubSeekTimestamp >= 0.07 {
            lastScrubSeekTimestamp = now
            slot.seek(toSeconds: targetTime, exact: false, forQuadrant: quadrant)
        }
    }

    private func handleTileScrubEnded(slot: VideoSlotController, quadrant: Int?) {
        guard scrubSlotID == slot.id, scrubQuadrant == quadrant else { return }
        slot.seek(toSeconds: scrubLastTargetTime, exact: true, forQuadrant: quadrant)
        scrubSlotID = nil
        scrubQuadrant = nil
    }

    private func handleTileLongPressStart(slot: VideoSlotController, quadrant: Int?, originRect: CGRect) {
        guard engine.videoCount > 0,
              engine.hasActivePlayback,
              engine.longPressGestureMode == .zoomFullScreen,
              focusedVideo == nil,
              slot.player(forQuadrant: quadrant) != nil else {
            return
        }
        focusDismissTask?.cancel()
        autoHideTask?.cancel()
        dragStartValue = nil
        activeSwipeMode = nil
        hudHideTask?.cancel()
        gestureHUDIcon = nil
        gestureHUDLabel = nil
        gestureHUDProgress = nil
        showControls = false
        focusedVideo = FocusedVideoState(slot: slot, quadrant: quadrant, originRect: originRect)
        isFocusedVideoExpanded = false
        DispatchQueue.main.async {
            guard focusedVideo != nil else { return }
            withAnimation(.easeInOut(duration: 0.4)) {
                isFocusedVideoExpanded = true
            }
        }
    }

    private func dismissFocusedVideo() {
        guard focusedVideo != nil else { return }
        focusDismissTask?.cancel()
        focusDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) {
                isFocusedVideoExpanded = false
            }
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            focusedVideo = nil
        }
    }

    private func showGestureHUD(icon: String, label: String, progress: Double) {
        hudHideTask?.cancel()
        gestureHUDIcon = icon
        gestureHUDLabel = label
        gestureHUDProgress = min(max(progress, 0), 1)
    }

    private func scheduleGestureHUDHide() {
        hudHideTask?.cancel()
        hudHideTask = Task {
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                gestureHUDIcon = nil
                gestureHUDLabel = nil
                gestureHUDProgress = nil
            }
        }
    }

    private func gestureHUDView(icon: String, label: String, progress: Double) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(.white)

            GeometryReader { barGeo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(barGeo.size.width * progress, 4))
                }
            }
            .frame(width: 140, height: 6)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

private struct ScrollingWallGridView: View {
    let engine: GridPlaybackEngine
    let scrollState: ScrollOffsetState
    let cols: Int
    let tileWidth: CGFloat
    let tileHeight: CGFloat
    let totalWidth: CGFloat
    let totalHeight: CGFloat
    let onSingleTap: () -> Void
    let onScrubChanged: (VideoSlotController, Int?, CGSize) -> Void
    let onScrubEnded: (VideoSlotController, Int?) -> Void
    let onLongPressStart: (VideoSlotController, Int?, CGRect) -> Void
    let onLongPressEnd: () -> Void

    var body: some View {
        let stripCount = engine.activeStripCount
        let perStrip = engine.itemsPerStrip

        let avgRatio: CGFloat = {
            guard engine.isFitModeEnabled, !engine.slots.isEmpty else {
                return tileWidth / max(tileHeight, 1)
            }
            let sum = engine.slots.reduce(CGFloat(0)) { $0 + $1.aspectRatio }
            return max(sum / CGFloat(engine.slots.count), 0.35)
        }()

        ZStack(alignment: .topLeading) {
            if engine.scrollDirection.isHorizontal {
                // In Fit mode, size column width and tile height together to maintain exact native aspect ratio
                let effectiveColWidth = engine.isFitModeEnabled ? max(tileWidth, tileHeight * avgRatio) : tileWidth
                let effectiveTileHeight = engine.isFitModeEnabled ? (effectiveColWidth / avgRatio) : tileHeight

                ForEach(0..<stripCount, id: \.self) { strip in
                    let stripOffset = strip < scrollState.rowOffsets.count ? scrollState.rowOffsets[strip] : Double(strip)
                    VStack(spacing: 0) {
                        ForEach(0..<perStrip, id: \.self) { itemIdx in
                            let index = strip * perStrip + itemIdx
                            if index < engine.slots.count {
                                let slot = engine.slots[index]
                                StackableTileView(
                                    slot: slot,
                                    width: effectiveColWidth,
                                    height: effectiveTileHeight,
                                    onSingleTap: { onSingleTap() },
                                    onDoubleTap: { engine.swapSlotImmediately(at: index) },
                                    onScrubChanged: { onScrubChanged(slot, $0, $1) },
                                    onScrubEnded: { onScrubEnded(slot, $0) },
                                    onLongPressStart: { onLongPressStart(slot, $0, $1) },
                                    onLongPressEnd: { onLongPressEnd() }
                                )
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(width: effectiveColWidth, height: totalHeight, alignment: .center)
                    .clipped()
                    .offset(x: CGFloat(stripOffset) * effectiveColWidth)
                }
            } else {
                // In Fit mode, compute uniform row height so rows never overlap and always preserve native ratio
                let minHeightForFullWidth = (totalWidth / CGFloat(max(perStrip, 1))) / avgRatio
                let effectiveRowHeight = engine.isFitModeEnabled ? max(tileHeight, minHeightForFullWidth) : tileHeight

                ForEach(0..<stripCount, id: \.self) { row in
                    let rowOffset = row < scrollState.rowOffsets.count ? scrollState.rowOffsets[row] : Double(row)
                    Group {
                        if engine.isFitModeEnabled {
                            let ratios: [CGFloat] = (0..<perStrip).map { col in
                                let idx = row * perStrip + col
                                return idx < engine.slots.count ? engine.slots[idx].aspectRatio : avgRatio
                            }
                            let naturalWidths = ratios.map { effectiveRowHeight * $0 }
                            let totalNatural = naturalWidths.reduce(0, +)
                            let scale = (totalNatural > 0 && totalNatural < totalWidth) ? (totalWidth / totalNatural) : 1.0

                            HStack(spacing: 0) {
                                ForEach(0..<perStrip, id: \.self) { col in
                                    let index = row * perStrip + col
                                    if index < engine.slots.count {
                                        let slot = engine.slots[index]
                                        StackableTileView(
                                            slot: slot,
                                            width: naturalWidths[col] * scale,
                                            height: effectiveRowHeight * scale,
                                            onSingleTap: { onSingleTap() },
                                            onDoubleTap: { engine.swapSlotImmediately(at: index) },
                                            onScrubChanged: { onScrubChanged(slot, $0, $1) },
                                            onScrubEnded: { onScrubEnded(slot, $0) },
                                            onLongPressStart: { onLongPressStart(slot, $0, $1) },
                                            onLongPressEnd: { onLongPressEnd() }
                                        )
                                    }
                                }
                            }
                            .fixedSize(horizontal: true, vertical: true)
                            .frame(width: totalWidth, height: effectiveRowHeight, alignment: .center)
                            .clipped()
                        } else {
                            HStack(spacing: 0) {
                                ForEach(0..<perStrip, id: \.self) { col in
                                    let index = row * perStrip + col
                                    if index < engine.slots.count {
                                        let slot = engine.slots[index]
                                        StackableTileView(
                                            slot: slot,
                                            width: tileWidth,
                                            height: tileHeight,
                                            onSingleTap: { onSingleTap() },
                                            onDoubleTap: { engine.swapSlotImmediately(at: index) },
                                            onScrubChanged: { onScrubChanged(slot, $0, $1) },
                                            onScrubEnded: { onScrubEnded(slot, $0) },
                                            onLongPressStart: { onLongPressStart(slot, $0, $1) },
                                            onLongPressEnd: { onLongPressEnd() }
                                        )
                                    }
                                }
                            }
                            .frame(width: totalWidth, height: tileHeight)
                        }
                    }
                    .offset(y: CGFloat(rowOffset) * effectiveRowHeight)
                }
            }
        }
        .frame(width: totalWidth, height: totalHeight, alignment: .topLeading)
        .clipped()
    }
}

private struct FocusedVideoState {
    let slot: VideoSlotController
    let quadrant: Int?
    let originRect: CGRect
}

private struct StackableTileView: View {
    let slot: VideoSlotController
    let width: CGFloat
    let height: CGFloat
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onScrubChanged: (Int?, CGSize) -> Void
    let onScrubEnded: (Int?) -> Void
    let onLongPressStart: (Int?, CGRect) -> Void
    let onLongPressEnd: () -> Void

    @State private var isPressing = false
    @State private var didStartDrag = false
    @State private var didTriggerLongPress = false
    @State private var longPressTask: Task<Void, Never>?
    @State private var singleTapTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .topLeading) {
            GeometryReader { proxy in
                VideoTileView(
                    player: slot.activePlayer
                )
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .simultaneousGesture(tileInteractionGesture(forQuadrant: nil, proxy: proxy))
            }
            .frame(width: width, height: height)

            if !slot.stackPlayers.isEmpty {
                let quadW = width / 2.0
                let quadH = height / 2.0

                if let tl = slot.stackPlayers[0] {
                    quadrantTile(player: tl, quadrant: 0, width: quadW, height: quadH, x: 0, y: 0)
                }
                if let tr = slot.stackPlayers[1] {
                    quadrantTile(player: tr, quadrant: 1, width: quadW, height: quadH, x: quadW, y: 0)
                }
                if let br = slot.stackPlayers[2] {
                    quadrantTile(player: br, quadrant: 2, width: quadW, height: quadH, x: quadW, y: quadH)
                }
                if let bl = slot.stackPlayers[3] {
                    quadrantTile(player: bl, quadrant: 3, width: quadW, height: quadH, x: 0, y: quadH)
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private func quadrantTile(player: MPVPlayerInstance, quadrant: Int, width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        GeometryReader { proxy in
            VideoTileView(player: player, hideUntilReady: true)
                .frame(width: width, height: height)
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(tileInteractionGesture(forQuadrant: quadrant, proxy: proxy))
        }
        .frame(width: width, height: height)
        .offset(x: x, y: y)
    }

    private func tileInteractionGesture(forQuadrant quadrant: Int?, proxy: GeometryProxy) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if !isPressing {
                    isPressing = true
                    didStartDrag = false
                    didTriggerLongPress = false
                    let originRect = proxy.frame(in: .named("gridCanvas"))
                    longPressTask?.cancel()
                    longPressTask = Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled, isPressing, !didStartDrag else { return }
                        didTriggerLongPress = true
                        onLongPressStart(quadrant, originRect)
                    }
                }

                let distance = hypot(value.translation.width, value.translation.height)
                if distance >= 12 {
                    if !didStartDrag {
                        didStartDrag = true
                        longPressTask?.cancel()
                        longPressTask = nil
                    }
                    if !didTriggerLongPress {
                        onScrubChanged(quadrant, value.translation)
                    }
                }
            }
            .onEnded { value in
                longPressTask?.cancel()
                longPressTask = nil

                let wasLongPress = didTriggerLongPress
                let wasDrag = didStartDrag
                let distance = hypot(value.translation.width, value.translation.height)

                isPressing = false
                didStartDrag = false
                didTriggerLongPress = false

                if wasLongPress {
                    onLongPressEnd()
                } else if wasDrag {
                    onScrubEnded(quadrant)
                } else if distance < 10 {
                    if let pending = singleTapTask {
                        pending.cancel()
                        singleTapTask = nil
                        onDoubleTap()
                    } else {
                        singleTapTask = Task {
                            try? await Task.sleep(for: .milliseconds(240))
                            guard !Task.isCancelled else { return }
                            singleTapTask = nil
                            onSingleTap()
                        }
                    }
                }
            }
    }
}
