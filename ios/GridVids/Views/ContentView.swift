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

            // Adaptive edge-to-edge 2x2 grid (iPhone, iPad, iPhone Duo, portrait & landscape)
            GeometryReader { geo in
                let tileWidth = geo.size.width / 2.0
                let tileHeight = geo.size.height / 2.0

                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tileCell(index: 0, width: tileWidth, height: tileHeight)
                        tileCell(index: 1, width: tileWidth, height: tileHeight)
                    }
                    HStack(spacing: 0) {
                        tileCell(index: 2, width: tileWidth, height: tileHeight)
                        tileCell(index: 3, width: tileWidth, height: tileHeight)
                    }
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                toggleControls()
            }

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
