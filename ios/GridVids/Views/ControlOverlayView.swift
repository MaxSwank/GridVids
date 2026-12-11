import SwiftUI

struct ControlOverlayView: View {
    let engine: GridPlaybackEngine
    let onPickFolder: () -> Void
    let onPickPhotoAlbum: () -> Void
    let onPickGoogleDrive: () -> Void
    let onPickSMB: () -> Void
    let onOpenSettings: () -> Void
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

                    Button {
                        onUserInteraction()
                        onPickGoogleDrive()
                    } label: {
                        Label("Google Drive Folder…", systemImage: "icloud.and.arrow.down")
                    }

                    Button {
                        onUserInteraction()
                        onPickSMB()
                    } label: {
                        Label("SMB Network Drive…", systemImage: "externaldrive.connected.to.line.below")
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

                Button {
                    onUserInteraction()
                    engine.toggleStackMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.up")
                        Text("Stack")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(engine.isStackModeEnabled ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        engine.isStackModeEnabled ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial),
                        in: Capsule()
                    )
                }

                Button {
                    onUserInteraction()
                    engine.toggleFitMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                        Text("Fit")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(engine.isFitModeEnabled ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        engine.isFitModeEnabled ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial),
                        in: Capsule()
                    )
                }

                Button {
                    onUserInteraction()
                    engine.toggleSloMo()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "tortoise.fill")
                        Text("Slo-mo")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(engine.isSloMoEnabled ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        engine.isSloMoEnabled ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial),
                        in: Capsule()
                    )
                }

                Button {
                    onUserInteraction()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if engine.isStackModeEnabled {
                HStack {
                    Spacer()
                    Menu {
                        ForEach(SettingsStore.stackDelayOptions, id: \.self) { seconds in
                            Button {
                                onUserInteraction()
                                engine.setStackDelay(seconds)
                            } label: {
                                HStack {
                                    Text("\(Int(seconds))s")
                                    if Int(engine.stackDelaySeconds) == Int(seconds) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.stack.3d.up.fill")
                            Text("Stack: \(Int(engine.stackDelaySeconds))s")
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
            }

            Spacer()

            if engine.isScrollModeEnabled {
                HStack(spacing: 10) {
                    Image(systemName: "tortoise.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))

                    Slider(
                        value: Binding(
                            get: { engine.scrollSpeed },
                            set: { newSpeed in
                                onUserInteraction()
                                engine.setScrollSpeed(newSpeed)
                            }
                        ),
                        in: 20...300,
                        step: 1
                    )
                    .tint(.white)

                    Image(systemName: "hare.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))

                    Text("\(Int(engine.scrollSpeed))")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: 28, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: 320)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            // Bottom bar: playback controls
            HStack(spacing: 8) {
                Button {
                    onUserInteraction()
                    engine.togglePlayPause()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(.white)
                }
                .disabled(engine.videoCount == 0)

                Divider()
                    .frame(height: 22)
                    .overlay(.white.opacity(0.25))

                Menu {
                    ForEach(GridLayout.allCases, id: \.self) { layout in
                        Button {
                            onUserInteraction()
                            engine.setGridLayout(layout)
                        } label: {
                            HStack {
                                Text(layout.label)
                                if engine.gridLayout == layout {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: engine.gridLayout.systemImage)
                        Text(engine.gridLayout.label)
                            .monospacedDigit()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }

                Divider()
                    .frame(height: 22)
                    .overlay(.white.opacity(0.25))

                Button {
                    onUserInteraction()
                    engine.toggleScrollMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.and.down.square")
                        Text("Scroll")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(engine.isScrollModeEnabled ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        engine.isScrollModeEnabled ? Color.white : Color.clear,
                        in: Capsule()
                    )
                }

                Divider()
                    .frame(height: 22)
                    .overlay(.white.opacity(0.25))

                if engine.isScrollModeEnabled {
                    Menu {
                        ForEach(ScrollDirection.allCases, id: \.self) { direction in
                            Button {
                                onUserInteraction()
                                engine.setScrollDirection(direction)
                            } label: {
                                HStack {
                                    Label(direction.label, systemImage: direction.systemImage)
                                    if engine.scrollDirection == direction {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: engine.scrollDirection.systemImage)
                            Text(engine.scrollDirection.label)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                } else {
                    Menu {
                        ForEach(SettingsStore.swapIntervalOptions, id: \.self) { seconds in
                            Button {
                                onUserInteraction()
                                engine.setSwapInterval(seconds)
                            } label: {
                                HStack {
                                    Text(seconds <= 0 ? "Off" : "\(Int(seconds))s")
                                    if Int(engine.swapIntervalSeconds) == Int(seconds) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                            Text(engine.swapIntervalSeconds <= 0 ? "Off" : "\(Int(engine.swapIntervalSeconds))s")
                                .monospacedDigit()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }

                    Divider()
                        .frame(height: 22)
                        .overlay(.white.opacity(0.25))

                    Button {
                        onUserInteraction()
                        engine.toggleAutoGridSwap()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Swap")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(engine.isAutoGridSwapEnabled ? .black : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            engine.isAutoGridSwapEnabled ? Color.white : Color.clear,
                            in: Capsule()
                        )
                    }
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
                        .frame(width: 36, height: 36)
                        .foregroundStyle(engine.isMuted ? .white.opacity(0.75) : .white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .padding(.bottom, 20)
        }
    }
}
