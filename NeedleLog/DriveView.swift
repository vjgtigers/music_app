import GoogleSignInSwift
import SwiftUI

struct ConnectionsView: View {
    private enum Provider: Hashable {
        case googleDrive
    }

    @ObservedObject var connection: GoogleDriveConnection
    let library: MusicLibrary
    let player: PlaybackController
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            List {
                NavigationLink(value: Provider.googleDrive) {
                    Label("Google Drive", systemImage: "externaldrive")
                }
            }
            .navigationTitle("Connections")
            .popsToRoot()
            .navigationDestination(for: Provider.self) { provider in
                switch provider {
                case .googleDrive:
                    DriveBrowser(connection: connection, library: library, player: player)
                }
            }
        }
        .onChange(of: connection.account?.id) { _, _ in
            if path.count > 1 {
                path.removeLast(path.count - 1)
            }
        }
    }
}

struct DrivePlaylistDestination {
    let id: UUID
    let selection: Binding<[DriveFile]>
    let finish: () -> Void
}

struct DriveBrowser: View {
    @ObservedObject var connection: GoogleDriveConnection
    let library: MusicLibrary
    let player: PlaybackController
    var playlist: DrivePlaylistDestination? = nil

    var body: some View {
        Group {
            if let account = connection.account {
                folder(id: "root", name: "My Drive", account: account)
                    .id(account.id)
            } else {
                connectionScreen
                    .navigationTitle("Google Drive")
            }
        }
        .navigationDestination(for: DriveFile.self) { entry in
            if let account = connection.account {
                folder(id: entry.id, name: entry.name, account: account)
            }
        }
        .toolbar {
            if playlist == nil, let account = connection.account {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let email = account.email { Text(email) }
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") {
                            player.stopDrivePlayback()
                            connection.signOut()
                        }
                    } label: {
                        Label("Google account", systemImage: "person.crop.circle")
                    }
                }
            }
        }
    }

    private func folder(id: String, name: String, account: DriveAccount) -> some View {
        DriveFolderView(id: id, name: name, account: account, connection: connection,
                        library: library, player: player, playlist: playlist,
                        selection: playlist?.selection ?? .constant([]))
    }

    @ViewBuilder
    private var connectionScreen: some View {
        if !connection.isConfigured {
            ContentUnavailableView("Google Drive unavailable", systemImage: "externaldrive.badge.exclamationmark", description:
                Text("Google sign-in needs to be configured for this build."))
        } else if connection.isConnecting {
            ProgressView("Connecting to Google Drive…")
        } else {
            ContentUnavailableView {
                Label("Connect Google Drive", systemImage: "externaldrive")
            } description: {
                Text(connection.connectionIssue ?? (playlist == nil
                    ? "Sign in to browse and play audio files from My Drive."
                    : "Sign in to choose songs from My Drive."))
            } actions: {
                GoogleSignInButton {
                    Task { await connection.signIn() }
                }
                .frame(maxWidth: 240)
            }
        }
    }
}

private struct DriveFolderView: View {
    let id: String
    let name: String
    let account: DriveAccount
    let connection: GoogleDriveConnection
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController
    let playlist: DrivePlaylistDestination?
    @Binding var selection: [DriveFile]

    @State private var files: [DriveFile]?
    @State private var isLoading = false
    @State private var issue: String?
    @State private var search = ""
    @AppStorage(PinnedDriveFolder.storageKey) private var pinnedData = Data()

    private var isComputers: Bool { id == DriveFile.computers.id }

    /// This account's pinned folders, shown at the top of My Drive.
    private var pinnedFolders: [PinnedDriveFolder] {
        PinnedDriveFolder.decode(pinnedData).filter { $0.accountID == account.id }
    }

    private func isPinned(_ folder: DriveFile) -> Bool {
        pinnedFolders.contains { $0.id == folder.id }
    }

    private func setPinned(_ folder: DriveFile, _ pinned: Bool) {
        var all = PinnedDriveFolder.decode(pinnedData).filter { !($0.accountID == account.id && $0.id == folder.id) }
        if pinned { all.append(PinnedDriveFolder(accountID: account.id, id: folder.id, name: folder.name)) }
        pinnedData = PinnedDriveFolder.encode(all)
    }

    private func pinButton(_ folder: DriveFile) -> some View {
        let pinned = isPinned(folder)
        return Button(pinned ? "Unpin" : "Pin to My Drive", systemImage: pinned ? "pin.slash" : "pin") {
            setPinned(folder, !pinned)
        }
    }

    /// My Drive opens Drive's Computers section from the top of its folder list, once My Drive has loaded.
    private var showsComputers: Bool { id == "root" && files != nil }

    var body: some View {
        let shownFiles = (files ?? []).filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        let folders = shownFiles.filter(\.isFolder)
        let songs = shownFiles.filter { !$0.isFolder }
        let addedFileIDs = playlistFileIDs
        let selectedFileIDs = Set(selection.map(\.id))
        let selectableSongs = songs.filter { $0.canStream && !addedFileIDs.contains($0.id) }
        let allSelected = !selectableSongs.isEmpty && selectableSongs.allSatisfy { selectedFileIDs.contains($0.id) }
        List {
            if let issue = library.storageIssue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let issue, files != nil {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if id == "root" && search.isEmpty && !pinnedFolders.isEmpty {
                Section("Pinned") {
                    ForEach(pinnedFolders) { pinned in
                        let folder = pinned.file
                        NavigationLink(value: folder) {
                            Label(pinned.name, systemImage: "pin")
                        }
                        .contextMenu { pinButton(folder) }
                        .swipeActions { pinButton(folder).tint(.orange) }
                    }
                }
            }
            if !folders.isEmpty || (showsComputers && search.isEmpty) {
                Section("Folders") {
                    if showsComputers && search.isEmpty {
                        NavigationLink(value: DriveFile.computers) {
                            Label(DriveFile.computers.name, systemImage: "laptopcomputer")
                        }
                    }
                    ForEach(folders) { folder in
                        NavigationLink(value: folder) {
                            Label(folder.name, systemImage: isComputers ? "laptopcomputer" : "folder")
                        }
                        .contextMenu { pinButton(folder) }
                        .swipeActions(edge: .leading) { pinButton(folder).tint(.orange) }
                    }
                }
            }
            if !songs.isEmpty {
                Section("Music") {
                    let savedDetails = savedSongDetails
                    ForEach(songs) { song in
                        songRow(song, in: songs, detail: savedDetails[song.id], alreadyAdded: addedFileIDs.contains(song.id),
                                isSelected: selectedFileIDs.contains(song.id))
                            .listRowInsets(SongListLabel.rowInsets)
                    }
                }
            }
        }
        .overlay {
            if files == nil, let issue {
                ContentUnavailableView {
                    Label("Couldn’t open folder", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else if files == nil {
                ProgressView("Loading folder…")
            } else if files?.isEmpty == true && issue == nil && !showsComputers {
                if isComputers {
                    ContentUnavailableView("No computers", systemImage: "laptopcomputer", description:
                        Text("Folders that Google Drive for desktop backs up from a computer appear here."))
                } else {
                    ContentUnavailableView("No music or folders", systemImage: "folder")
                }
            } else if !search.isEmpty && shownFiles.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(name)
        .searchable(text: $search, prompt: isComputers ? "Computers" : "Folders and songs")
        .toolbar {
            if let playlist {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(allSelected ? "Deselect All" : "Select All") {
                        toggleFolderSelection(selectableSongs)
                    }
                    .disabled(selectableSongs.isEmpty)

                    Button(selection.isEmpty ? "Add" : "Add (\(selection.count))") {
                        guard !selection.isEmpty, connection.account?.id == account.id else { return }
                        if library.addTracks(selection.map { track(for: $0) }, toPlaylist: playlist.id) {
                            playlist.finish()
                        }
                    }
                    .disabled(selection.isEmpty)
                }
            } else if songs.contains(where: \.canStream) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Play", systemImage: "play.fill") { playFolder(songs, shuffled: false) }
                        Button("Shuffle", systemImage: "shuffle") { playFolder(songs, shuffled: true) }
                        Button("Play Next", systemImage: "text.insert") { player.playAfterCurrent(streamableTracks(songs)) }
                        Button("Add to Queue", systemImage: "text.append") { player.addToQueue(streamableTracks(songs)) }
                    } label: {
                        Label("Play folder", systemImage: "play.circle")
                    }
                    .menuOrder(.fixed)
                }
            }
        }
        .task { if files == nil { await load() } }
        .refreshable { await load() }
    }

    private var playlistFileIDs: Set<String> {
        guard let playlist, let saved = library.snapshot.playlists.first(where: { $0.id == playlist.id }) else {
            return []
        }
        let trackIDs = Set(saved.trackIDs)
        return Set(library.snapshot.tracks.compactMap { track in
            guard trackIDs.contains(track.id), let source = track.driveSource, source.accountID == account.id else {
                return nil
            }
            return source.fileID
        })
    }

    private var savedSongDetails: [String: String] {
        var details: [String: String] = [:]
        for track in library.snapshot.tracks {
            guard let source = track.driveSource, source.accountID == account.id else { continue }
            details[source.fileID] = track.songListDetail
        }
        return details
    }

    @ViewBuilder
    private func songRow(_ song: DriveFile, in songs: [DriveFile], detail: String?,
                         alreadyAdded: Bool, isSelected: Bool) -> some View {
        let artworkKey = TrackArtworkKey(driveAccountID: account.id, fileID: song.id)
        if playlist != nil {
            Button {
                if let index = selection.firstIndex(where: { $0.id == song.id }) {
                    selection.remove(at: index)
                } else {
                    selection.append(song)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelected || alreadyAdded ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isSelected && !alreadyAdded ? Color.teal : Color.secondary)
                        .accessibilityHidden(true)
                    SongListLabel(key: artworkKey, title: song.name, detail: detail)
                    if alreadyAdded {
                        Text("Added").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(alreadyAdded || !song.canStream)
            .accessibilityValue(alreadyAdded ? "Already in playlist" : (isSelected ? "Selected" : "Not selected"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            let track = track(for: song)
            HStack(spacing: 4) {
                Button { play(song, in: songs) } label: {
                    SongListLabel(key: artworkKey, title: song.name, detail: detail)
                }
                .buttonStyle(.plain)
                .accessibilityHint(song.canStream ? "Streams this song from Drive" : "Drive does not allow playback of this file")
                .contextMenu {
                    if song.canStream {
                        AddToPlaylistMenu(library: library, track: track)
                    }
                }

                SongOptionsMenu(library: library, track: track, player: player)
            }
            .disabled(!song.canStream)
        }
    }

    private func toggleFolderSelection(_ songs: [DriveFile]) {
        let folderIDs = Set(songs.map(\.id))
        let selectedIDs = Set(selection.map(\.id))
        if folderIDs.isSubset(of: selectedIDs) {
            selection.removeAll { folderIDs.contains($0.id) }
        } else {
            selection.append(contentsOf: songs.filter { !selectedIDs.contains($0.id) })
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        issue = nil
        defer { isLoading = false }
        do {
            let token = try await connection.accessToken(for: account.id)
            let contents: [DriveFile]
            if isComputers {
                contents = try await GoogleDriveAPI.computers(token: token)
            } else {
                contents = try await GoogleDriveAPI.contents(of: id, token: token)
            }
            try Task.checkCancellation()
            guard connection.account?.id == account.id else { return }
            files = contents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            guard !Task.isCancelled, connection.account?.id == account.id else { return }
            issue = (error as? DriveError)?.localizedDescription ?? "Drive couldn’t load this folder. Check your connection."
        }
    }

    private func play(_ song: DriveFile, in songs: [DriveFile]) {
        let tracks = streamableTracks(songs)
        guard let selected = tracks.first(where: { $0.driveSource?.fileID == song.id }) else { return }
        player.play(selected, in: tracks)
    }

    /// Plays the folder's songs from the first, in order or shuffled.
    private func playFolder(_ songs: [DriveFile], shuffled: Bool) {
        let tracks = shuffled ? streamableTracks(songs).shuffled() : streamableTracks(songs)
        guard let first = tracks.first else { return }
        player.play(first, in: tracks)
    }

    /// The songs Drive allows to be played, as tracks.
    private func streamableTracks(_ songs: [DriveFile]) -> [Track] {
        songs.filter(\.canStream).map { track(for: $0) }
    }

    private func track(for file: DriveFile) -> Track {
        Track(id: UUID(), fileName: file.name, title: (file.name as NSString).deletingPathExtension,
              artist: nil, album: nil, duration: 0,
              driveSource: DriveSource(accountID: account.id, fileID: file.id, mimeType: file.mimeType))
    }
}

private extension DriveFile {
    /// Opens Drive's Computers section, which has no folder ID of its own. The ID can't match a real Drive ID.
    static let computers = DriveFile(id: "needlelog:computers", name: "Computers",
                                     mimeType: DriveFile.folderMimeType, capabilities: nil)
}

/// A Drive folder pinned to the top of My Drive, so a favorite folder is a tap away.
private struct PinnedDriveFolder: Codable, Identifiable {
    static let storageKey = "pinnedDriveFolders"

    let accountID: String
    let id: String
    /// The folder's name when it was pinned.
    let name: String

    var file: DriveFile { DriveFile(id: id, name: name, mimeType: DriveFile.folderMimeType, capabilities: nil) }

    static func decode(_ data: Data) -> [PinnedDriveFolder] {
        (try? JSONDecoder().decode([PinnedDriveFolder].self, from: data)) ?? []
    }

    static func encode(_ folders: [PinnedDriveFolder]) -> Data {
        (try? JSONEncoder().encode(folders)) ?? Data()
    }
}
