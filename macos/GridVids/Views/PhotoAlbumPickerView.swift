import Photos
import SwiftUI

struct PhotoAlbumPickerView: View {
    let photoService: PhotoLibraryService
    let onSelectAlbum: (PhotoAlbumOption) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var albums: [PhotoAlbumOption] = []
    @State private var isLoading = true
    @State private var authStatus: PHAuthorizationStatus = .notDetermined

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading Photos Albums…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if authStatus == .denied || authStatus == .restricted {
                    ContentUnavailableView {
                        Label("Photos Access Needed", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Allow GridVids to access your Photos library in Settings to play videos from your albums.")
                    } actions: {
                        if let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                            Link("Open System Settings", destination: settingsURL)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else if albums.allSatisfy({ $0.videoCount == 0 }) {
                    ContentUnavailableView(
                        "No Videos Found",
                        systemImage: "video.slash",
                        description: Text("There are no videos in your Photos library.")
                    )
                } else {
                    List(albums) { album in
                        Button {
                            onSelectAlbum(album)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: album.id == VideoSource.allVideosAlbumID ? "film.stack" : "rectangle.stack")
                                    .foregroundStyle(.secondary)
                                Text(album.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(album.videoCount)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(album.videoCount == 0)
                    }
                }
            }
            .navigationTitle("Photos Albums")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                authStatus = await photoService.requestAuthorization()
                if authStatus == .authorized || authStatus == .limited {
                    albums = await photoService.fetchAlbums()
                }
                isLoading = false
            }
        }
        .frame(minWidth: 460, minHeight: 460)
    }
}
