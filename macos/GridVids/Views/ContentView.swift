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
    @State private var autoHideTask: Task<Void, Never>?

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
                            onSingleTap: { toggleControls() }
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
                .onAppear {
                    engine.updateViewportCellSize(width: tileWidth, height: tileHeight)
                }
                .onChange(of: geo.size) { _, newSize in
                    engine.updateViewportCellSize(
                        width: newSize.width / CGFloat(cols),
                        height: newSize.height / CGFloat(rows)
                    )
                }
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
                    onUserInteraction: { scheduleAutoHide() }
                )
                .transition(.opacity)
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
        .onChange(of: scenePhase) { _, newPhase in
            engine.handleScenePhase(newPhase)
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
        StackableTileView(
            slot: engine.slots[index],
            width: width,
            height: height
        )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                engine.swapSlotImmediately(at: index)
            }
            .onTapGesture(count: 1) {
                toggleControls()
            }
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
                                StackableTileView(slot: engine.slots[index], width: effectiveColWidth, height: effectiveTileHeight)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        engine.swapSlotImmediately(at: index)
                                    }
                                    .onTapGesture(count: 1) {
                                        onSingleTap()
                                    }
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
                                        StackableTileView(slot: engine.slots[index], width: naturalWidths[col] * scale, height: effectiveRowHeight * scale)
                                            .contentShape(Rectangle())
                                            .onTapGesture(count: 2) {
                                                engine.swapSlotImmediately(at: index)
                                            }
                                            .onTapGesture(count: 1) {
                                                onSingleTap()
                                            }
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
                                        StackableTileView(slot: engine.slots[index], width: tileWidth, height: tileHeight)
                                            .contentShape(Rectangle())
                                            .onTapGesture(count: 2) {
                                                engine.swapSlotImmediately(at: index)
                                            }
                                            .onTapGesture(count: 1) {
                                                onSingleTap()
                                            }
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

private struct StackableTileView: View {
    let slot: VideoSlotController
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            VideoTileView(
                player: slot.activePlayer
            )
            .frame(width: width, height: height)

            if !slot.stackPlayers.isEmpty {
                let quadW = width / 2.0
                let quadH = height / 2.0

                if let tl = slot.stackPlayers[0] {
                    VideoTileView(player: tl, hideUntilReady: true)
                        .frame(width: quadW, height: quadH)
                        .clipped()
                        .offset(x: 0, y: 0)
                }
                if let tr = slot.stackPlayers[1] {
                    VideoTileView(player: tr, hideUntilReady: true)
                        .frame(width: quadW, height: quadH)
                        .clipped()
                        .offset(x: quadW, y: 0)
                }
                if let br = slot.stackPlayers[2] {
                    VideoTileView(player: br, hideUntilReady: true)
                        .frame(width: quadW, height: quadH)
                        .clipped()
                        .offset(x: quadW, y: quadH)
                }
                if let bl = slot.stackPlayers[3] {
                    VideoTileView(player: bl, hideUntilReady: true)
                        .frame(width: quadW, height: quadH)
                        .clipped()
                        .offset(x: 0, y: quadH)
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }
}
