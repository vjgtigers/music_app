import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    @State private var path: [UUID] = []
    @State private var showsNewPlaylist = false
    @State private var newName = ""
    @State private var renamingPlaylistID: UUID?
    @State private var renameText = ""
    @State private var deletingPlaylist: Playlist?
    @State private var addingSongsPlaylistID: UUID?
    @AppStorage(PlaylistLayout.storageKey) private var layout = PlaylistLayout.list

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch layout {
                case .list: playlistList
                case .tiles: playlistTiles
                }
            }
            .navigationTitle("Playlists")
            .popsToRoot()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Playlist", systemImage: "plus") {
                        newName = ""
                        showsNewPlaylist = true
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                PlaylistDetailView(playlistID: id, library: library, drive: drive, player: player)
            }
            .alert("New Playlist", isPresented: $showsNewPlaylist) {
                TextField("Playlist name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    if let id = library.createPlaylist(named: newName) {
                        path.append(id)
                    }
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Rename Playlist", isPresented: Binding(
                get: { renamingPlaylistID != nil },
                set: { if !$0 { renamingPlaylistID = nil } }
            )) {
                TextField("Playlist name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if let id = renamingPlaylistID { library.renamePlaylist(id, to: renameText) }
                }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Delete “\(deletingPlaylist?.name ?? "")”?", isPresented: Binding(
                get: { deletingPlaylist != nil },
                set: { if !$0 { deletingPlaylist = nil } }
            )) {
                Button("Cancel", role: .cancel) {}
                Button("Delete Playlist", role: .destructive) {
                    if let playlist = deletingPlaylist { _ = library.deletePlaylist(playlist.id) }
                }
            }
            .sheet(isPresented: Binding(
                get: { addingSongsPlaylistID != nil },
                set: { if !$0 { addingSongsPlaylistID = nil } }
            )) {
                if let id = addingSongsPlaylistID {
                    PlaylistSongSourcesView(playlistID: id, library: library, drive: drive, player: player)
                }
            }
        }
    }

    private var playlistList: some View {
        List {
            playlistStorageIssue(library.storageIssue)
            if library.snapshot.playlists.isEmpty && library.storageIssue == nil {
                ContentUnavailableView("No playlists yet", systemImage: "music.note.list")
                    .listRowBackground(Color.clear)
            }
            ForEach(library.snapshot.playlists) { playlist in
                playlistRow(playlist)
                    // The 44-point menu button sets the row height, so drop the default vertical padding.
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 8))
            }
        }
    }

    private var playlistTiles: some View {
        let tracksByID = Dictionary(uniqueKeysWithValues: library.snapshot.tracks.map { ($0.id, $0) })

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                playlistStorageIssue(library.storageIssue)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], alignment: .leading, spacing: 20) {
                    ForEach(library.snapshot.playlists) { playlist in
                        let tracks = playlist.trackIDs.compactMap { tracksByID[$0] }
                        playlistTile(playlist, cover: tracks.first, songCount: tracks.count)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .overlay {
            if library.snapshot.playlists.isEmpty && library.storageIssue == nil {
                ContentUnavailableView("No playlists yet", systemImage: "music.note.list")
            }
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        HStack(spacing: 4) {
            Button {
                path.append(playlist.id)
            } label: {
                Label(playlist.name, systemImage: "music.note.list")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            optionsMenu(for: playlist)
        }
    }

    /// A square cover from the playlist's first song, with its name, song count and options below.
    private func playlistTile(_ playlist: Playlist, cover: Track?, songCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                path.append(playlist.id)
            } label: {
                TrackArtwork(track: cover)
                    .aspectRatio(1, contentMode: .fit)
            }
            .buttonStyle(.plain)
            // The name button below opens the same playlist for VoiceOver.
            .accessibilityHidden(true)

            HStack(spacing: 0) {
                Button {
                    path.append(playlist.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(SongCountFooter.text(for: songCount))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                optionsMenu(for: playlist)
            }
        }
    }

    private func optionsMenu(for playlist: Playlist) -> some View {
        Menu {
            Button("Add Songs", systemImage: "plus") { addingSongsPlaylistID = playlist.id }
            Button("Rename", systemImage: "pencil") {
                renameText = playlist.name
                renamingPlaylistID = playlist.id
            }
            Button(role: .destructive) {
                deletingPlaylist = playlist
            } label: {
                Label("Delete Playlist", systemImage: "trash")
            }
        } label: {
            Label("Options for \(playlist.name)", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }
}

private struct PlaylistDetailView: View {
    let playlistID: UUID
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsAddSongs = false
    @State private var showsDeleteConfirmation = false

    var body: some View {
        if let playlist = library.snapshot.playlists.first(where: { $0.id == playlistID }) {
            let byID = Dictionary(uniqueKeysWithValues: library.snapshot.tracks.map { ($0.id, $0) })
            let tracks = playlist.trackIDs.compactMap { byID[$0] }
            let queue = tracks.filter { $0.canPlay(inDriveAccount: drive.account?.id) }
            List {
                playlistStorageIssue(library.storageIssue)
                Section {
                    playbackControls(for: queue)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }

                if tracks.isEmpty {
                    ContentUnavailableView("No songs yet", systemImage: "music.note",
                                           description: Text("Choose Add Songs from the playlist options menu."))
                        .listRowBackground(Color.clear)
                } else {
                    Section("Songs") {
                        ForEach(tracks) { track in
                            let canPlay = track.canPlay(inDriveAccount: drive.account?.id)
                            HStack(spacing: 4) {
                                Button {
                                    player.play(track, in: queue, fromPlaylist: true)
                                } label: {
                                    SongListLabel(track: track, detail: canPlay ? nil : "Sign in to this song’s Google account")
                                }
                                .buttonStyle(.plain)

                                SongOptionsMenu(library: library, track: track, player: player,
                                                removeFromPlaylist: { library.removeTracks([track.id], fromPlaylist: playlistID) })
                            }
                            .disabled(!canPlay)
                            .listRowInsets(SongListLabel.rowInsets)
                        }
                        // Touch and hold a song, then drag it to a new place in the playlist.
                        .onMove { source, destination in
                            var trackIDs = tracks.map(\.id)
                            trackIDs.move(fromOffsets: source, toOffset: destination)
                            library.reorderTracks(trackIDs, inPlaylist: playlistID)
                        }
                    }

                    // A row in its own section instead of a section footer. The list's bottom margin, which keeps the
                    // last rows clear of the mini-player, is placed before a footer, so a footer ended up behind it.
                    // A spacing of 0 keeps this section right under the songs.
                    Section {
                        SongCountFooter(count: tracks.count)
                            .listRowBackground(Color.clear)
                    }
                    .listSectionSpacing(0)
                }
            }
            .navigationTitle(playlist.name)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section {
                            Button("Play Next", systemImage: "text.insert") { player.playAfterCurrent(queue) }
                            Button("Add to Queue", systemImage: "text.append") { player.addToQueue(queue) }
                        }
                        .disabled(queue.isEmpty)
                        Button("Add Songs", systemImage: "plus") { showsAddSongs = true }
                        Button(role: .destructive) {
                            showsDeleteConfirmation = true
                        } label: {
                            Label("Delete Playlist", systemImage: "trash")
                        }
                    } label: {
                        Label("Playlist Options", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .sheet(isPresented: $showsAddSongs) {
                PlaylistSongSourcesView(playlistID: playlistID, library: library, drive: drive, player: player)
            }
            .alert("Delete “\(playlist.name)”?", isPresented: $showsDeleteConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Delete Playlist", role: .destructive) {
                    if library.deletePlaylist(playlistID) {
                        dismiss()
                    }
                }
            }
        } else {
            ContentUnavailableView("Playlist unavailable", systemImage: "music.note.list")
        }
    }

    private func playbackControls(for queue: [Track]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))

        return layout {
            Button {
                playQueue(queue)
            } label: {
                Label("Play", systemImage: "play.fill")
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Play playlist")

            Button {
                playQueue(queue.shuffled())
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Shuffle playlist")
        }
        .controlSize(.large)
        .disabled(queue.isEmpty)
    }

    private func playQueue(_ queue: [Track]) {
        guard let first = queue.first else { return }
        player.play(first, in: queue, fromPlaylist: true)
    }
}

private struct PlaylistSongSourcesView: View {
    private enum Source: Hashable {
        case drive
        case library
    }

    let playlistID: UUID
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()
    @State private var driveSelection: [DriveFile] = []
    @State private var showsFiles = false
    @State private var importIssue: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                NavigationLink(value: Source.drive) {
                    Label("Google Drive", systemImage: "externaldrive")
                }
                Button {
                    showsFiles = true
                } label: {
                    Label("Files", systemImage: "folder")
                }
                .disabled(!library.canImport)
                .accessibilityHint("Browse On My iPhone, iCloud Drive, and other Files locations")

                NavigationLink(value: Source.library) {
                    Label("Library", systemImage: "music.note.list")
                }

                if library.isImporting {
                    ProgressView("Adding songs…")
                }
            }
            .disabled(library.isImporting)
            .navigationTitle("Add Songs From")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(library.isImporting)
                }
            }
            .navigationDestination(for: Source.self) { source in
                switch source {
                case .drive:
                    DriveBrowser(connection: drive, library: library, player: player,
                                 playlist: DrivePlaylistDestination(id: playlistID, selection: $driveSelection,
                                                                    finish: { dismiss() }))
                case .library:
                    AddLibrarySongsView(playlistID: playlistID, library: library, finish: { dismiss() })
                }
            }
        }
        .interactiveDismissDisabled(library.isImporting)
        .onChange(of: drive.account?.id) { _, _ in
            driveSelection.removeAll()
            if path.count > 1 {
                path.removeLast(path.count - 1)
            }
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task {
                    importIssue = await library.importFiles(urls, intoPlaylist: playlistID)
                    if importIssue == nil { dismiss() }
                }
            case .failure:
                importIssue = "Files couldn’t be opened. Try selecting your music again."
            }
        }
        .alert("Music import", isPresented: Binding(
            get: { importIssue != nil },
            set: { if !$0 { importIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importIssue ?? "")
        }
    }
}

private struct AddLibrarySongsView: View {
    let playlistID: UUID
    @ObservedObject var library: MusicLibrary
    let finish: () -> Void

    @State private var selection: Set<UUID> = []

    private var availableTracks: [Track] {
        let included = Set(library.snapshot.playlists.first { $0.id == playlistID }?.trackIDs ?? [])
        return library.snapshot.tracks
            .filter { $0.driveSource == nil && !included.contains($0.id) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let tracks = availableTracks
        let tracksToAdd = tracks.filter { selection.contains($0.id) }

        List {
            playlistStorageIssue(library.storageIssue)
            if tracks.isEmpty {
                ContentUnavailableView("No library songs to add", systemImage: "music.note",
                                       description: Text("Choose Files or Google Drive to add music from another source."))
                    .listRowBackground(Color.clear)
            }
            ForEach(tracks) { track in
                Button {
                    if !selection.insert(track.id).inserted {
                        selection.remove(track.id)
                    }
                } label: {
                    HStack(spacing: 8) {
                        SongListLabel(track: track)
                        if selection.contains(track.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.teal)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .listRowInsets(SongListLabel.rowInsets)
                .accessibilityAddTraits(selection.contains(track.id) ? .isSelected : [])
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    if library.addTracks(tracksToAdd, toPlaylist: playlistID) {
                        finish()
                    }
                }
                .disabled(tracksToAdd.isEmpty)
            }
        }
    }
}

struct AddToPlaylistMenu: View {
    @ObservedObject var library: MusicLibrary
    let track: Track

    var body: some View {
        let trackID = library.resolve(track).id

        Menu("Add to Playlist", systemImage: "text.badge.plus") {
            ForEach(library.snapshot.playlists) { playlist in
                Button(playlist.name) {
                    library.addTracks([track], toPlaylist: playlist.id)
                }
                .disabled(playlist.trackIDs.contains(trackID))
            }
        }
        .disabled(library.snapshot.playlists.isEmpty)
    }
}

struct SongOptionsMenu: View {
    @ObservedObject var library: MusicLibrary
    let track: Track
    /// Adds Play Next and Add to Queue when given; left out in the queue itself.
    var player: PlaybackController? = nil
    /// Adds Remove from Queue when given, in the queue.
    var removeFromQueue: (() -> Void)? = nil
    /// Adds Remove from Playlist when given, in a playlist.
    var removeFromPlaylist: (() -> Void)? = nil

    @State private var showsDeleteConfirmation = false
    @State private var showsDetails = false

    var body: some View {
        let savedTrack = library.resolve(track)
        let isInLibrary = library.snapshot.tracks.contains { $0.id == savedTrack.id }

        Menu {
            if let player {
                Button {
                    player.playAfterCurrent([track])
                } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
                Button {
                    player.addToQueue([track])
                } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }
            }
            if let removeFromQueue {
                Button(action: removeFromQueue) {
                    Label("Remove from Queue", systemImage: "minus.circle")
                }
            }
            if let removeFromPlaylist {
                Button(action: removeFromPlaylist) {
                    Label("Remove from Playlist", systemImage: "minus.circle")
                }
            }
            AddToPlaylistMenu(library: library, track: track)
            let isFavorite = library.isFavorite(track)
            Button {
                library.setFavorite(track, to: !isFavorite)
            } label: {
                Label(isFavorite ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: isFavorite ? "heart.slash" : "heart")
            }
            Button {
                showsDetails = true
            } label: {
                Label("Song Details", systemImage: "info.circle")
            }
            if isInLibrary {
                Button(role: .destructive) {
                    showsDeleteConfirmation = true
                } label: {
                    Label("Delete from Library", systemImage: "trash")
                }
            }
        } label: {
            Label("Song options", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: SongListLabel.minimumHeight, height: SongListLabel.minimumHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Options for \(track.title)")
        .sheet(isPresented: $showsDetails) {
            NavigationStack {
                SongDetailsView(library: library, track: savedTrack)
            }
        }
        .alert("Delete “\(track.title)”?", isPresented: $showsDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Song", role: .destructive) { library.deleteTracks([savedTrack.id]) }
        } message: {
            Text(track.driveSource == nil
                 ? "This removes the song and its audio file from your library, playlists and favorites."
                 : "This removes the song from your library, playlists and favorites. The file stays in Google Drive.")
        }
    }
}

@ViewBuilder
private func playlistStorageIssue(_ message: String?) -> some View {
    if let message {
        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
    }
}

extension Track {
    func canPlay(inDriveAccount accountID: String?) -> Bool {
        guard let driveSource else { return true }
        return driveSource.accountID == accountID
    }
}
