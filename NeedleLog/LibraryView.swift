import SwiftUI
import UniformTypeIdentifiers

private enum LibraryFolder: String, CaseIterable, Identifiable {
    case allSongs = "All Songs"
    case artists = "Artists"
    case albums = "Albums"
    case favorites = "Favorites"
    case recentlyPlayed = "Recently Played"
    case mostPlayed = "Most Played"
    case mostSkipped = "Most Skipped"
    case neverPlayed = "Never Played"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .allSongs: "music.note"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .favorites: "heart"
        case .recentlyPlayed: "clock"
        case .mostPlayed: "chart.bar"
        case .mostSkipped: "forward.end"
        case .neverPlayed: "sparkles"
        }
    }
}

/// One artist's or one album's songs.
private struct SongGroup: Hashable {
    enum Kind: Hashable {
        case artist, album

        /// The song's artist or album, or nil when it has none.
        func name(of track: Track) -> String? {
            let name = (self == .artist ? track.artist : track.album)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return name?.isEmpty == false ? name : nil
        }
    }

    let kind: Kind
    let name: String
}

/// How All Songs, Favorites and Never Played are ordered.
private enum LibrarySort: String, CaseIterable, Identifiable {
    case title = "Title"
    case artist = "Artist"
    case album = "Album"
    case recentlyAdded = "Recently Added"

    static let storageKey = "librarySort"

    var id: String { rawValue }
}

struct LibraryView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    /// How many songs, artists, albums, favorites and unplayed songs there are. The ranked folders show none.
    private var folderCounts: [LibraryFolder: Int] {
        let tracks = library.snapshot.tracks
        let trackIDs = Set(tracks.map(\.id))
        return [
            .allSongs: tracks.count,
            .artists: Set(tracks.compactMap { SongGroup.Kind.artist.name(of: $0) }).count,
            .albums: Set(tracks.compactMap { SongGroup.Kind.album.name(of: $0) }).count,
            .favorites: library.snapshot.favoriteTrackIDs.filter(trackIDs.contains).count,
            .neverPlayed: trackIDs.subtracting(library.snapshot.plays.lazy.filter { $0.secondsListened > 0 }.map(\.trackID)).count,
        ]
    }

    var body: some View {
        NavigationStack {
            let counts = folderCounts
            List(LibraryFolder.allCases) { folder in
                NavigationLink(value: folder) {
                    LabeledContent {
                        if let count = counts[folder] { Text(count.formatted()) }
                    } label: {
                        Label(folder.rawValue, systemImage: folder.icon)
                    }
                }
            }
            .navigationTitle("Library")
            .popsToRoot()
            .navigationDestination(for: LibraryFolder.self) { folder in
                switch folder {
                case .artists: SongGroupsView(kind: .artist, library: library)
                case .albums: SongGroupsView(kind: .album, library: library)
                default: SongsFolderView(folder: folder, library: library, drive: drive, player: player)
                }
            }
            .navigationDestination(for: SongGroup.self) { group in
                SongsFolderView(folder: .allSongs, group: group, library: library, drive: drive, player: player)
            }
        }
    }
}

/// Every artist or album in the library, each leading to its songs.
private struct SongGroupsView: View {
    let kind: SongGroup.Kind
    @ObservedObject var library: MusicLibrary
    @State private var search = ""

    private struct Entry {
        let name: String
        let songCount: Int
        /// For an album, its artist, or "Various artists" when its songs have more than one.
        let detail: String?
        /// The song whose artwork stands for the group.
        let cover: Track
    }

    private var entries: [Entry] {
        var counts: [String: Int] = [:]
        var artists: [String: Set<String>] = [:]
        var covers: [String: Track] = [:]
        for track in library.snapshot.tracks {
            guard let name = kind.name(of: track) else { continue }
            counts[name, default: 0] += 1
            if covers[name] == nil { covers[name] = track }
            if kind == .album, let artist = SongGroup.Kind.artist.name(of: track) {
                artists[name, default: []].insert(artist)
            }
        }
        return counts.compactMap { name, count in
            guard let cover = covers[name] else { return nil }
            let albumArtists = artists[name] ?? []
            let detail = albumArtists.count > 1 ? "Various artists" : albumArtists.first
            return Entry(name: name, songCount: count, detail: detail, cover: cover)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let all = entries
        let shown = search.isEmpty ? all : all.filter { $0.name.localizedStandardContains(search) }
        List(shown, id: \.name) { entry in
            NavigationLink(value: SongGroup(kind: kind, name: entry.name)) {
                HStack(spacing: SongListLabel.artworkSpacing) {
                    TrackThumbnail(key: TrackArtworkKey(track: entry.cover))
                    LabeledContent {
                        Text(SongCountFooter.text(for: entry.songCount))
                    } label: {
                        Text(entry.name)
                        if let detail = entry.detail { Text(detail) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if all.isEmpty {
                ContentUnavailableView(
                    kind == .artist ? "No artists" : "No albums",
                    systemImage: kind == .artist ? "music.mic" : "square.stack",
                    description: Text(kind == .artist
                                      ? "Songs with an artist in their details will be grouped here."
                                      : "Songs with an album in their details will be grouped here.")
                )
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(kind == .artist ? "Artists" : "Albums")
        .searchable(text: $search, prompt: kind == .artist ? "Artists" : "Albums")
    }
}

private struct SongsFolderView: View {
    let folder: LibraryFolder
    /// Narrows All Songs to one artist or album.
    var group: SongGroup? = nil
    @ObservedObject var library: MusicLibrary
    @ObservedObject var drive: GoogleDriveConnection
    let player: PlaybackController

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var presentsImporter = false
    @State private var importIssue: String?
    @State private var search = ""
    @AppStorage(LibrarySort.storageKey) private var sort = LibrarySort.title

    private static let rankedFolderLimit = 100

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
        for play in library.snapshot.plays where play.countsAsPlay {
            counts[play.trackID, default: 0] += 1
        }
        return counts
    }

    private var skipCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for play in library.snapshot.plays where play.countsAsSkip {
            counts[play.trackID, default: 0] += 1
        }
        return counts
    }

    /// Songs with a count, highest first, with ties going to the song played most recently.
    private func rankedTracks(by counts: [UUID: Int]) -> [Track] {
        let recency = Dictionary(uniqueKeysWithValues: recentTrackIDs.enumerated().map { ($1, $0) })
        let ranked = library.snapshot.tracks.filter { counts[$0.id] != nil }.sorted { first, second in
            let (firstCount, secondCount) = (counts[first.id] ?? 0, counts[second.id] ?? 0)
            if firstCount != secondCount { return firstCount > secondCount }
            return (recency[first.id] ?? .max) < (recency[second.id] ?? .max)
        }
        return Array(ranked.prefix(Self.rankedFolderLimit))
    }

    private var folderTracks: [Track] {
        let tracks = library.snapshot.tracks
        switch folder {
        case .allSongs:
            guard let group else { return tracks }
            return tracks.filter { group.kind.name(of: $0) == group.name }
        case .artists, .albums:
            return tracks
        case .neverPlayed:
            let played = Set(library.snapshot.plays.lazy.filter { $0.secondsListened > 0 }.map(\.trackID))
            return tracks.filter { !played.contains($0.id) }
        case .favorites:
            let favorites = Set(library.snapshot.favoriteTrackIDs)
            return tracks.filter { favorites.contains($0.id) }
        case .recentlyPlayed:
            let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return Array(recentTrackIDs.compactMap { byID[$0] }.prefix(Self.rankedFolderLimit))
        case .mostPlayed:
            return rankedTracks(by: playCounts)
        case .mostSkipped:
            return rankedTracks(by: skipCounts)
        }
    }

    private var visibleTracks: [Track] {
        let matching = folderTracks.filter { track in
            search.isEmpty || [track.title, track.artist, track.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }
        if let group {
            // File names usually start with the track number, so they put an album in order.
            let fields: [(Track) -> String?] = group.kind == .album
                ? [{ $0.fileName }]
                : [{ SongGroup.Kind.album.name(of: $0) }, { $0.fileName }]
            return matching.sorted { Self.order($0, $1, by: fields) }
        }
        // Recently Played and the ranked folders keep their order, so only the other folders can be sorted.
        guard isSortable else { return matching }
        let fields: [(Track) -> String?]
        switch sort {
        case .title: fields = [{ $0.title }]
        case .artist: fields = [{ $0.artist }, { $0.album }, { $0.title }]
        case .album: fields = [{ $0.album }, { $0.title }]
        case .recentlyAdded:
            // Imports are added to the end of the library.
            let added = Dictionary(library.snapshot.tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            return matching.sorted { (added[$0.id] ?? 0) > (added[$1.id] ?? 0) }
        }
        return matching.sorted { Self.order($0, $1, by: fields) }
    }

    private var isSortable: Bool { group == nil && [.allSongs, .favorites, .neverPlayed].contains(folder) }

    /// Compares two songs field by field. A song missing a field, such as an artist, goes after those that have it.
    private static func order(_ first: Track, _ second: Track, by fields: [(Track) -> String?]) -> Bool {
        for field in fields {
            switch (field(first), field(second)) {
            case let (firstValue?, secondValue?):
                let result = firstValue.localizedStandardCompare(secondValue)
                if result != .orderedSame { return result == .orderedAscending }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                continue
            }
        }
        return false
    }

    /// The counts shown on each row of the ranked folders.
    private var rankCounts: [UUID: Int] {
        switch folder {
        case .mostPlayed: playCounts
        case .mostSkipped: skipCounts
        default: [:]
        }
    }

    private func countDetail(for track: Track, counts: [UUID: Int]) -> String? {
        guard let count = counts[track.id] else { return nil }
        let noun = folder == .mostSkipped ? "skip" : "play"
        return ["\(count) \(noun)\(count == 1 ? "" : "s")", track.songListDetail].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var emptyFolderView: some View {
        if group != nil {
            ContentUnavailableView("No songs", systemImage: "music.note")
        } else {
            folderEmptyView
        }
    }

    @ViewBuilder
    private var folderEmptyView: some View {
        switch folder {
        case .artists, .albums:
            ContentUnavailableView("No songs", systemImage: "music.note")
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
                                   description: Text("Tap the heart in the queue, or choose Add to Favorites from a song’s ⋯ menu."))
        case .recentlyPlayed:
            ContentUnavailableView("Nothing played yet", systemImage: "clock",
                                   description: Text("Songs you listen to will show up here."))
        case .mostPlayed:
            ContentUnavailableView("No plays yet", systemImage: "chart.bar",
                                   description: Text("Songs you play for 30 seconds or more will be ranked here."))
        case .neverPlayed:
            ContentUnavailableView(library.snapshot.tracks.isEmpty ? "No songs yet" : "Every song has been played",
                                   systemImage: "sparkles",
                                   description: Text("Songs you haven’t listened to yet will show up here."))
        case .mostSkipped:
            ContentUnavailableView("No skips yet", systemImage: "forward.end",
                                   description: Text("Songs you skip with Next before they’re mostly over will be ranked here."))
        }
    }

    private func songRow(_ track: Track, queue: [Track], counts: [UUID: Int], isFavorite: Bool) -> some View {
        let canPlay = track.canPlay(inDriveAccount: drive.account?.id)
        return HStack(spacing: 4) {
            Button {
                player.play(track, in: queue)
            } label: {
                SongListLabel(track: track,
                              detail: canPlay ? countDetail(for: track, counts: counts) : "Sign in to this song’s Google account",
                              isFavorite: isFavorite)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Plays this song")
            .contextMenu { AddToPlaylistMenu(library: library, track: track) }

            SongOptionsMenu(library: library, track: track, player: player)
        }
        .disabled(!canPlay)
        .listRowInsets(SongListLabel.rowInsets)
        .swipeActions(edge: .leading) {
            Button("Play Next", systemImage: "text.insert") { player.playAfterCurrent([track]) }
                .tint(.indigo)
        }
        .swipeActions(edge: .trailing) {
            Button("Add to Queue", systemImage: "text.append") { player.addToQueue([track]) }
                .tint(.teal)
        }
    }

    /// Splits songs into runs that share an album, keeping their order. Songs without an album form their own runs.
    private static func albumRuns(_ tracks: [Track]) -> [[Track]] {
        var runs: [[Track]] = []
        for track in tracks {
            if let last = runs.last?.last, SongGroup.Kind.album.name(of: last) == SongGroup.Kind.album.name(of: track) {
                runs[runs.count - 1].append(track)
            } else {
                runs.append([track])
            }
        }
        return runs
    }

    /// Play and Shuffle for the songs listed, like the ones on a playlist.
    private func playbackControls(for queue: [Track]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button {
                if let first = queue.first { player.play(first, in: queue) }
            } label: {
                Label("Play", systemImage: "play.fill")
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button {
                let shuffled = queue.shuffled()
                if let first = shuffled.first { player.play(first, in: shuffled) }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }

    var body: some View {
        let tracks = visibleTracks
        let counts = rankCounts
        // Drive songs from an account that isn't signed in stay listed but can't be played.
        let queue = tracks.filter { $0.canPlay(inDriveAccount: drive.account?.id) }
        // Every song in Favorites is one, so the heart is left off there.
        let favorites = folder == .favorites ? [] : Set(library.snapshot.favoriteTrackIDs)
        List {
            if let issue = library.storageIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if !queue.isEmpty {
                playbackControls(for: queue)
                    .listRowSeparator(.hidden)
            }
            if group?.kind == .artist {
                // An artist's songs, already in album order, under a heading for each album.
                ForEach(Self.albumRuns(tracks), id: \.first?.id) { albumTracks in
                    Section(SongGroup.Kind.album.name(of: albumTracks[0]) ?? "Other songs") {
                        ForEach(albumTracks) { track in
                            songRow(track, queue: queue, counts: counts, isFavorite: favorites.contains(track.id))
                        }
                    }
                }
            } else {
                ForEach(tracks) { track in
                    songRow(track, queue: queue, counts: counts, isFavorite: favorites.contains(track.id))
                }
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
        .navigationTitle(group?.name ?? folder.rawValue)
        .searchable(text: $search, prompt: "Songs, artists, albums")
        .toolbar {
            if isSortable {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(LibrarySort.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if folder != .allSongs || group != nil {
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
