import SwiftUI

struct GoogleDrivePickerView: View {
    let driveService: GoogleDriveService
    let onSelectFolder: (GoogleDriveFolder) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isSignedIn = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var folderStack: [GoogleDriveFolder] = [
        GoogleDriveFolder(id: "root", name: "My Drive")
    ]
    @State private var subfolders: [GoogleDriveFolder] = []
    @State private var favoriteFolders: [GoogleDriveFolder] = []

    private var currentFolder: GoogleDriveFolder {
        folderStack.last ?? GoogleDriveFolder(id: "root", name: "My Drive")
    }

    var body: some View {
        NavigationStack {
            Group {
                if !driveService.isConfigured {
                    ContentUnavailableView(
                        "Google Drive Setup Needed",
                        systemImage: "key.fill",
                        description: Text("Add your Google iOS OAuth Client ID to Info.plist (GIDClientID and CFBundleURLTypes) in Xcode before signing in.")
                    )
                } else if !isSignedIn {
                    ContentUnavailableView {
                        Label("Connect Google Drive", systemImage: "icloud.and.arrow.down")
                    } description: {
                        Text("Sign in with your Google account to browse folders and stream .mp4/.mov/.m4v videos.")
                    } actions: {
                        VStack(spacing: 12) {
                            Button {
                                Task { await performSignIn() }
                            } label: {
                                Text("Sign in with Google")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isLoading)

                            if let errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal)
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView("Loading folders…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }

                        if !favoriteFolders.isEmpty && folderStack.count == 1 {
                            Section("Favorites") {
                                ForEach(favoriteFolders) { fav in
                                    HStack {
                                        Button {
                                            onSelectFolder(fav)
                                            dismiss()
                                        } label: {
                                            HStack {
                                                Image(systemName: "folder.fill")
                                                    .foregroundStyle(.yellow)
                                                Text(fav.name)
                                                    .foregroundStyle(.primary)
                                                    .fontWeight(.medium)
                                                Spacer()
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            favoriteFolders = driveService.removeFavoriteFolder(fav)
                                        } label: {
                                            Image(systemName: "star.fill")
                                                .foregroundStyle(.yellow)
                                                .padding(.leading, 8)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .onDelete { offsets in
                                    for index in offsets {
                                        favoriteFolders = driveService.removeFavoriteFolder(favoriteFolders[index])
                                    }
                                }
                            }
                        }

                        if folderStack.count > 1 {
                            Button {
                                folderStack.removeLast()
                                Task { await loadCurrentFolder() }
                            } label: {
                                Label("Back to \(folderStack[folderStack.count - 2].name)", systemImage: "chevron.left")
                            }
                        }

                        Section {
                            let currentIsFav = favoriteFolders.contains { $0.id == currentFolder.id }
                            HStack {
                                Button {
                                    onSelectFolder(currentFolder)
                                    dismiss()
                                } label: {
                                    Label("Play videos in “\(currentFolder.name)”", systemImage: "play.circle.fill")
                                        .fontWeight(.semibold)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.blue)

                                Spacer()

                                Button {
                                    favoriteFolders = driveService.toggleFavoriteFolder(currentFolder)
                                } label: {
                                    Image(systemName: currentIsFav ? "star.fill" : "star")
                                        .foregroundStyle(currentIsFav ? .yellow : .secondary)
                                        .padding(.leading, 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Section("Subfolders") {
                            if subfolders.isEmpty {
                                Text("No subfolders")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(subfolders) { folder in
                                    let isFav = favoriteFolders.contains { $0.id == folder.id }
                                    HStack {
                                        Button {
                                            folderStack.append(folder)
                                            Task { await loadCurrentFolder() }
                                        } label: {
                                            HStack {
                                                Image(systemName: "folder.fill")
                                                    .foregroundStyle(.blue)
                                                Text(folder.name)
                                                    .foregroundStyle(.primary)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption)
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            favoriteFolders = driveService.toggleFavoriteFolder(folder)
                                        } label: {
                                            Image(systemName: isFav ? "star.fill" : "star")
                                                .foregroundStyle(isFav ? .yellow : .secondary)
                                                .padding(.leading, 8)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(currentFolder.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if isSignedIn {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Sign Out") {
                            driveService.signOut()
                            isSignedIn = false
                            folderStack = [GoogleDriveFolder(id: "root", name: "My Drive")]
                            subfolders = []
                        }
                    }
                }
            }
            .task {
                favoriteFolders = driveService.loadFavoriteFolders()
                isSignedIn = driveService.isSignedIn
                if isSignedIn && driveService.isConfigured {
                    await loadCurrentFolder()
                }
            }
        }
    }

    private func performSignIn() async {
        isLoading = true
        errorMessage = nil
        do {
            try await driveService.signIn()
            isSignedIn = true
            await loadCurrentFolder()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadCurrentFolder() async {
        isLoading = true
        errorMessage = nil
        do {
            subfolders = try await driveService.listFolders(parentId: currentFolder.id)
        } catch {
            errorMessage = error.localizedDescription
            subfolders = []
        }
        isLoading = false
    }
}
