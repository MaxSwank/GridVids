import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine: GridPlaybackEngine
    @Environment(\.scenePhase) private var scenePhase

    @State private var showControls = true
    @State private var showFolderImporter = false
    @State private var showPhotoAlbumPicker = false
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
            } else if engine.videoCount == 0 {
                emptyStateView
            }

            // Auto-hiding floating controls
            if showControls && engine.videoCount > 0 {
                ControlOverlayView(
                    engine: engine,
                    onPickFolder: { showFolderImporter = true },
                    onPickPhotoAlbum: { showPhotoAlbumPicker = true },
                    onUserInteraction: { scheduleAutoHide() }
                )
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showControls && engine.videoCount > 0)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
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
        .task {
            await engine.restoreLastSource()
            if engine.isPlaying {
                scheduleAutoHide()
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

    private func tileCell(index: Int, width: CGFloat, height: CGFloat) -> some View {
        VideoTileView(player: engine.slots[index].activePlayer)
            .frame(width: width, height: height)
            .clipped()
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
                Text("Select a folder from Files/USB or a Photos album to play 4 videos simultaneously.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            VStack(spacing: 12) {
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

        ZStack(alignment: .topLeading) {
            if engine.scrollDirection.isHorizontal {
                ForEach(0..<stripCount, id: \.self) { strip in
                    let stripOffset = strip < scrollState.rowOffsets.count ? scrollState.rowOffsets[strip] : Double(strip)
                    VStack(spacing: 0) {
                        ForEach(0..<perStrip, id: \.self) { itemIdx in
                            let index = strip * perStrip + itemIdx
                            if index < engine.slots.count {
                                VideoTileView(player: engine.slots[index].activePlayer)
                                    .frame(width: tileWidth, height: tileHeight)
                                    .clipped()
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
                    .frame(width: tileWidth, height: totalHeight)
                    .offset(x: CGFloat(stripOffset) * tileWidth)
                }
            } else {
                ForEach(0..<stripCount, id: \.self) { row in
                    let rowOffset = row < scrollState.rowOffsets.count ? scrollState.rowOffsets[row] : Double(row)
                    HStack(spacing: 0) {
                        ForEach(0..<perStrip, id: \.self) { col in
                            let index = row * perStrip + col
                            if index < engine.slots.count {
                                VideoTileView(player: engine.slots[index].activePlayer)
                                    .frame(width: tileWidth, height: tileHeight)
                                    .clipped()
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
                    .offset(y: CGFloat(rowOffset) * tileHeight)
                }
            }
        }
        .frame(width: totalWidth, height: totalHeight, alignment: .topLeading)
        .clipped()
    }
}
