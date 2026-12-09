import SwiftUI
import UniformTypeIdentifiers

private enum LibraryFolder: String, CaseIterable, Identifiable {
    case allSongs = "All Songs"
    case favorites = "Favorites"
    case recentlyPlayed = "Recently Played"
    case mostPlayed = "Most Played"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .allSongs: "music.note"
        case .favorites: "heart"
        case .recentlyPlayed: "clock"
        case .mostPlayed: "chart.bar"
        }
    }
}

struct LibraryView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    var body: some View {
        NavigationStack {
            List(LibraryFolder.allCases) { folder in
                NavigationLink(value: folder) {
                    Label(folder.rawValue, systemImage: folder.icon)
                }
            }
            .navigationTitle("Library")
            .popsToRoot()
            .navigationDestination(for: LibraryFolder.self) { folder in
                switch folder {
                case .allSongs, .favorites:
                    SongsFolderView(folder: folder, library: library, drive: drive, player: player)
                default:
                    // These folders are placeholders until their songs are added.
                    ContentUnavailableView(folder.rawValue, systemImage: folder.icon, description: Text("Nothing here yet."))
                        .navigationTitle(folder.rawValue)
                }
            }
        }
    }
}

private struct SongsFolderView: View {
    let folder: LibraryFolder
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    @State private var presentsImporter = false
    @State private var importIssue: String?
    @State private var search = ""

    private var folderTracks: [Track] {
        guard folder == .favorites else { return library.snapshot.tracks }
        let favorites = Set(library.snapshot.favoriteTrackIDs)
        return library.snapshot.tracks.filter { favorites.contains($0.id) }
    }

    private var visibleTracks: [Track] {
        folderTracks.filter { track in
            search.isEmpty || [track.title, track.artist, track.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let tracks = visibleTracks
        // Drive songs from an account that isn't signed in stay listed but can't be played.
        let queue = tracks.filter { $0.canPlay(inDriveAccount: drive.account?.id) }
        List {
            if let issue = library.storageIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ForEach(tracks) { track in
                let canPlay = track.canPlay(inDriveAccount: drive.account?.id)
                HStack(spacing: 4) {
                    Button {
                        player.play(track, in: queue)
                    } label: {
                        SongListLabel(track: track, detail: canPlay ? nil : "Sign in to this song’s Google account")
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays this song")
                    .contextMenu { AddToPlaylistMenu(library: library, track: track) }

                    SongOptionsMenu(library: library, track: track)
                }
                .disabled(!canPlay)
                .listRowInsets(SongListLabel.rowInsets)
            }
        }
        .listStyle(.plain)
        .overlay {
            if folderTracks.isEmpty && library.storageIssue == nil {
                if folder == .favorites {
                    ContentUnavailableView("No favorites yet", systemImage: "heart",
                                           description: Text("Tap the heart in the queue to add a song."))
                } else {
                    ContentUnavailableView {
                        Label("Your library is empty", systemImage: "music.note.list")
                    } description: {
                        Text("Choose music files from Files to listen offline.")
                    } actions: {
                        Button("Import music") { presentsImporter = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(!library.canImport)
                    }
                }
            } else if !search.isEmpty && tracks.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(folder.rawValue)
        .searchable(text: $search, prompt: "Songs, artists, albums")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if folder != .allSongs {
                    EmptyView()
                } else if library.isImporting {
                    ProgressView().accessibilityLabel("Importing music")
                } else {
                    Button { presentsImporter = true } label: {
                        Label("Import music", systemImage: "plus")
                    }
                    .disabled(!library.canImport)
                }
            }
        }
        .fileImporter(isPresented: $presentsImporter, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { importIssue = await library.importFiles(urls) }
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
