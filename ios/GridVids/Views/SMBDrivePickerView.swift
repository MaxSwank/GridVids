import SwiftUI

struct SMBDrivePickerView: View {
    let smbService: SMBDriveService
    let onSelectFolder: (
        _ connection: SMBServerConnection,
        _ password: String,
        _ share: String,
        _ folderPath: String,
        _ displayName: String
    ) -> Void

    @Environment(\.dismiss) private var dismiss

    private enum Step {
        case serverSelect
        case shareSelect
        case folderBrowse
    }

    @State private var step: Step = .serverSelect
    @State private var hostInput: String = ""
    @State private var usernameInput: String = ""
    @State private var passwordInput: String = ""
    @State private var activeDisplayName: String = ""

    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var shares: [SMBShare] = []
    @State private var selectedShare: String = ""
    @State private var folderStack: [SMBFolder] = []
    @State private var subfolders: [SMBFolder] = []

    private var currentFolder: SMBFolder {
        folderStack.last ?? SMBFolder(name: selectedShare, path: "")
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .serverSelect:
                    serverSelectionView
                case .shareSelect:
                    shareSelectionView
                case .folderBrowse:
                    folderBrowserView
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        smbService.stopNetworkScan()
                        dismiss()
                    }
                }
                if step != .serverSelect {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Servers") {
                            errorMessage = nil
                            step = .serverSelect
                        }
                    }
                }
            }
            .onDisappear {
                smbService.stopNetworkScan()
            }
        }
    }

    private var navigationTitle: String {
        switch step {
        case .serverSelect:
            return "SMB Network Drive"
        case .shareSelect:
            return activeDisplayName.isEmpty ? hostInput : activeDisplayName
        case .folderBrowse:
            return currentFolder.name
        }
    }

    // MARK: - Stage 1: Scan Network & Manual Entry

    private var serverSelectionView: some View {
        Form {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    if smbService.isScanningNetwork {
                        smbService.stopNetworkScan()
                    } else {
                        smbService.startNetworkScan()
                    }
                } label: {
                    HStack {
                        Label(
                            smbService.isScanningNetwork ? "Scanning Network…" : "Scan Network",
                            systemImage: "dot.radiowaves.left.and.right"
                        )
                        Spacer()
                        if smbService.isScanningNetwork {
                            ProgressView()
                        }
                    }
                }

                if smbService.discoveredServers.isEmpty && !smbService.isScanningNetwork {
                    Text("Tap Scan Network to find SMB drives on your Wi-Fi, or enter an IP below.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(smbService.discoveredServers) { server in
                        Button {
                            hostInput = server.host
                            activeDisplayName = server.name
                            errorMessage = nil
                        } label: {
                            HStack {
                                Image(systemName: "externaldrive.connected.to.line.below")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .foregroundStyle(.primary)
                                    Text(server.host)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if hostInput == server.host {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Network Discovery")
            }

            Section {
                TextField("Server IP or Hostname (e.g. 192.168.1.50)", text: $hostInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Username (leave blank for Guest)", text: $usernameInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Password", text: $passwordInput)

                Button {
                    Task { await connectToServer() }
                } label: {
                    HStack {
                        Spacer()
                        if isLoading {
                            ProgressView()
                                .padding(.trailing, 6)
                            Text("Connecting…")
                        } else {
                            Text("Connect")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(hostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
            } header: {
                Text("Manual SMB Connection")
            }

            if !smbService.savedServers.isEmpty {
                Section("Saved Servers") {
                    ForEach(smbService.savedServers) { saved in
                        Button {
                            hostInput = saved.host
                            usernameInput = saved.username
                            passwordInput = smbService.savedPassword(for: saved)
                            activeDisplayName = saved.displayName
                            Task { await connectToServer() }
                        } label: {
                            HStack {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.displayName)
                                        .foregroundStyle(.primary)
                                    Text(saved.isGuest ? "\(saved.host) • Guest" : "\(saved.host) • \(saved.username)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .disabled(isLoading)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            smbService.removeSavedServer(smbService.savedServers[index])
                        }
                    }
                }
            }
        }
    }

    // MARK: - Stage 2: Share Picker

    private var shareSelectionView: some View {
        Group {
            if isLoading {
                ProgressView("Loading shares…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Section("Shared Folders") {
                        if shares.isEmpty {
                            Text("No shared folders found on this server.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(shares) { share in
                                Button {
                                    selectedShare = share.name
                                    folderStack = [SMBFolder(name: share.name, path: "")]
                                    step = .folderBrowse
                                    Task { await loadCurrentFolder() }
                                } label: {
                                    HStack {
                                        Image(systemName: "folder.badge.person.crop")
                                            .foregroundStyle(.blue)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(share.name)
                                                .foregroundStyle(.primary)
                                            if !share.comment.isEmpty {
                                                Text(share.comment)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Stage 3: Folder Browser

    private var folderBrowserView: some View {
        Group {
            if isLoading {
                ProgressView("Loading folders…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button {
                        if folderStack.count > 1 {
                            folderStack.removeLast()
                            Task { await loadCurrentFolder() }
                        } else {
                            errorMessage = nil
                            step = .shareSelect
                        }
                    } label: {
                        Label(
                            folderStack.count > 1
                                ? "Back to \(folderStack[folderStack.count - 2].name)"
                                : "Back to Shares",
                            systemImage: "chevron.left"
                        )
                    }

                    Section {
                        Button {
                            let cleanHost = hostInput
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .replacingOccurrences(of: "smb://", with: "", options: .caseInsensitive)
                                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let cleanUser = usernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            let name = activeDisplayName.isEmpty ? cleanHost : activeDisplayName
                            let connection = SMBServerConnection(host: cleanHost, username: cleanUser, displayName: name)
                            smbService.stopNetworkScan()
                            onSelectFolder(connection, passwordInput, selectedShare, currentFolder.path, currentFolder.name)
                            dismiss()
                        } label: {
                            Label("Play videos in “\(currentFolder.name)”", systemImage: "play.circle.fill")
                                .fontWeight(.semibold)
                        }
                    }

                    Section("Subfolders") {
                        if subfolders.isEmpty {
                            Text("No subfolders")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(subfolders) { folder in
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
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func connectToServer() async {
        let cleanHost = hostInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "smb://", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanHost.isEmpty else { return }

        let cleanUser = usernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = activeDisplayName.isEmpty ? cleanHost : activeDisplayName

        isLoading = true
        errorMessage = nil
        smbService.stopNetworkScan()

        do {
            let foundShares = try await smbService.listShares(
                host: cleanHost,
                username: cleanUser,
                password: passwordInput
            )
            let connection = SMBServerConnection(host: cleanHost, username: cleanUser, displayName: displayName)
            smbService.saveServer(connection, password: passwordInput)
            shares = foundShares
            step = .shareSelect
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadCurrentFolder() async {
        isLoading = true
        errorMessage = nil
        do {
            subfolders = try await smbService.listSubfolders(
                host: hostInput,
                username: usernameInput,
                password: passwordInput,
                share: selectedShare,
                path: currentFolder.path
            )
        } catch {
            errorMessage = error.localizedDescription
            subfolders = []
        }
        isLoading = false
    }
}
