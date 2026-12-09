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
                SongsFolderView(folder: folder, library: library, drive: drive, player: player)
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

    private static let rankedFolderLimit = 100
    /// A play counts toward Most Played after this long, or once it reaches the end of the song.
    private static let minimumPlaySeconds: TimeInterval = 30

    /// Songs from the listening history, most recently played first.
    private var recentTrackIDs: [UUID] {
        var seen: Set<UUID> = []
        var ids: [UUID] = []
        for play in library.snapshot.plays.reversed() where play.secondsListened > 0 {
            if seen.insert(play.trackID).inserted { ids.append(play.trackID) }
        }
        return ids
    }

    private var playCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for play in library.snapshot.plays where play.reachedEnd || play.secondsListened >= Self.minimumPlaySeconds {
            counts[play.trackID, default: 0] += 1
        }
        return counts
    }

    private var folderTracks: [Track] {
        let tracks = library.snapshot.tracks
        switch folder {
        case .allSongs:
            return tracks
        case .favorites:
            let favorites = Set(library.snapshot.favoriteTrackIDs)
            return tracks.filter { favorites.contains($0.id) }
        case .recentlyPlayed:
            let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return Array(recentTrackIDs.compactMap { byID[$0] }.prefix(Self.rankedFolderLimit))
        case .mostPlayed:
            let counts = playCounts
            let recency = Dictionary(uniqueKeysWithValues: recentTrackIDs.enumerated().map { ($1, $0) })
            let ranked = tracks.filter { counts[$0.id] != nil }.sorted { first, second in
                let (firstCount, secondCount) = (counts[first.id] ?? 0, counts[second.id] ?? 0)
                if firstCount != secondCount { return firstCount > secondCount }
                return (recency[first.id] ?? .max) < (recency[second.id] ?? .max)
            }
            return Array(ranked.prefix(Self.rankedFolderLimit))
        }
    }

    private var visibleTracks: [Track] {
        let matching = folderTracks.filter { track in
            search.isEmpty || [track.title, track.artist, track.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }
        // Recently Played and Most Played keep their ranking, so only the other folders sort by title.
        guard folder == .allSongs || folder == .favorites else { return matching }
        return matching.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func playsDetail(for track: Track, counts: [UUID: Int]) -> String? {
        guard let count = counts[track.id] else { return nil }
        let plays = "\(count) \(count == 1 ? "play" : "plays")"
        return [plays, track.songListDetail].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var emptyFolderView: some View {
        switch folder {
        case .allSongs:
            ContentUnavailableView {
                Label("Your library is empty", systemImage: "music.note.list")
            } description: {
                Text("Choose music files from Files to listen offline.")
            } actions: {
                Button("Import music") { presentsImporter = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!library.canImport)
            }
        case .favorites:
            ContentUnavailableView("No favorites yet", systemImage: "heart",
                                   description: Text("Tap the heart in the queue to add a song."))
        case .recentlyPlayed:
            ContentUnavailableView("Nothing played yet", systemImage: "clock",
                                   description: Text("Songs you listen to will show up here."))
        case .mostPlayed:
            ContentUnavailableView("No plays yet", systemImage: "chart.bar",
                                   description: Text("Songs you play for 30 seconds or more will be ranked here."))
        }
    }

    var body: some View {
        let tracks = visibleTracks
        let counts = folder == .mostPlayed ? playCounts : [:]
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
                        SongListLabel(track: track, detail: canPlay ? playsDetail(for: track, counts: counts) : "Sign in to this song’s Google account")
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
                emptyFolderView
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
