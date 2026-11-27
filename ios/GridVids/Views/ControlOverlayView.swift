import SwiftUI

struct ControlOverlayView: View {
    let engine: GridPlaybackEngine
    let onPickFolder: () -> Void
    let onPickPhotoAlbum: () -> Void
    let onUserInteraction: () -> Void

    var body: some View {
        VStack {
            // Top bar: source info
            HStack(spacing: 12) {
                Menu {
                    Button {
                        onUserInteraction()
                        onPickFolder()
                    } label: {
                        Label("Files / USB Folder…", systemImage: "folder")
                    }

                    Button {
                        onUserInteraction()
                        onPickPhotoAlbum()
                    } label: {
                        Label("Photos Album…", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                        Text(engine.currentSourceName ?? "Select Source")
                            .lineLimit(1)
                        if engine.videoCount > 0 {
                            Text("(\(engine.videoCount))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            Spacer()

            // Bottom bar: playback controls
            HStack(spacing: 16) {
                Button {
                    onUserInteraction()
                    engine.togglePlayPause()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .foregroundStyle(.white)
                }
                .disabled(engine.videoCount == 0)

                Divider()
                    .frame(height: 22)
                    .overlay(.white.opacity(0.25))

                Menu {
                    ForEach(SettingsStore.swapIntervalOptions, id: \.self) { seconds in
                        Button {
                            onUserInteraction()
                            engine.setSwapInterval(seconds)
                        } label: {
                            HStack {
                                Text("\(Int(seconds))s")
                                if Int(engine.swapIntervalSeconds) == Int(seconds) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "timer")
                        Text("\(Int(engine.swapIntervalSeconds))s")
                            .monospacedDigit()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }

                Divider()
                    .frame(height: 22)
                    .overlay(.white.opacity(0.25))

                Button {
                    onUserInteraction()
                    engine.toggleMute()
                } label: {
                    Image(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .foregroundStyle(engine.isMuted ? .white.opacity(0.75) : .white)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .padding(.bottom, 20)
        }
    }
}
