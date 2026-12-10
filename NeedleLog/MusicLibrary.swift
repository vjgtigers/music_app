import AVFoundation
import Combine
import Foundation

@MainActor
final class MusicLibrary: ObservableObject {
    @Published private(set) var snapshot = LibrarySnapshot()
    @Published private(set) var isImporting = false
    @Published private(set) var storageIssue: String?

    /// Sent when songs are deleted, before their files go, so playback can let go of them first.
    let trackRemovals = PassthroughSubject<Set<UUID>, Never>()

    private let importer = AudioImporter()
    private var storage: LibraryStorage?
    private var hasUnsavedPlays = false

    var canImport: Bool { storage != nil && !isImporting }

    init() {
        do {
            let storage = try LibraryStorage()
            snapshot = try storage.load()
            self.storage = storage
        } catch {
            storageIssue = "The saved library couldn’t be opened. Close and reopen the app to try again."
        }
    }

    func url(for track: Track) -> URL? {
        guard track.driveSource == nil else { return nil }
        return storage?.audioFolder.appendingPathComponent(track.fileName)
    }

    func resolve(_ track: Track) -> Track {
        resolve(track, in: snapshot.tracks)
    }

    func createPlaylist(named name: String) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        var updated = snapshot
        let playlist = Playlist(id: UUID(), name: name)
        updated.playlists.append(playlist)
        return savePlaylistChanges(updated) ? playlist.id : nil
    }

    func renamePlaylist(_ playlistID: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        editPlaylist(playlistID) { $0.name = name }
    }

    func removeTracks(_ trackIDs: Set<UUID>, fromPlaylist playlistID: UUID) {
        editPlaylist(playlistID) { playlist in
            playlist.trackIDs.removeAll(where: trackIDs.contains)
        }
    }

    func reorderTracks(_ trackIDs: [UUID], inPlaylist playlistID: UUID) {
        let reorderedIDs = Set(trackIDs)
        guard reorderedIDs.count == trackIDs.count else { return }
        editPlaylist(playlistID) { playlist in
            let existingIDs = playlist.trackIDs.filter(reorderedIDs.contains)
            guard existingIDs.count == trackIDs.count, Set(existingIDs) == reorderedIDs else { return }

            // Keep any entries the song list could not display in their existing positions.
            var reordered = trackIDs.makeIterator()
            playlist.trackIDs = playlist.trackIDs.map { id in
                reorderedIDs.contains(id) ? (reordered.next() ?? id) : id
            }
        }
    }

    /// Erases every recorded listening session. Songs, playlists and favorites are kept.
    @discardableResult
    func clearListeningHistory() -> Bool {
        guard !snapshot.plays.isEmpty else { return true }
        guard let storage else { return false }

        var updated = snapshot
        updated.plays.removeAll()
        do {
            try storage.save(updated)
        } catch {
            storageIssue = "Listening history couldn’t be cleared. Check your available storage and try again."
            return false
        }
        snapshot = updated
        hasUnsavedPlays = false
        storageIssue = nil
        return true
    }

    /// Removes songs from the library, every playlist and the favorites. Offline songs lose their audio file too,
    /// while a Google Drive song's file stays in Drive. Listening history is kept.
    @discardableResult
    func deleteTracks(_ trackIDs: Set<UUID>) -> Bool {
        let removed = snapshot.tracks.filter { trackIDs.contains($0.id) }
        guard !removed.isEmpty else { return true }
        guard let storage else { return false }

        var updated = snapshot
        updated.tracks.removeAll { trackIDs.contains($0.id) }
        for index in updated.playlists.indices {
            updated.playlists[index].trackIDs.removeAll(where: trackIDs.contains)
        }
        updated.favoriteTrackIDs.removeAll(where: trackIDs.contains)
        do {
            try storage.save(updated)
        } catch {
            storageIssue = "The song couldn’t be deleted. Check your available storage and try again."
            return false
        }
        snapshot = updated
        hasUnsavedPlays = false
        storageIssue = nil

        trackRemovals.send(trackIDs)
        for track in removed where track.driveSource == nil {
            try? FileManager.default.removeItem(at: storage.audioFolder.appendingPathComponent(track.fileName))
        }
        return true
    }

    func deletePlaylist(_ playlistID: UUID) -> Bool {
        guard let index = snapshot.playlists.firstIndex(where: { $0.id == playlistID }) else { return false }

        var updated = snapshot
        updated.playlists.remove(at: index)
        return savePlaylistChanges(updated)
    }

    @discardableResult
    func addTracks(_ tracks: [Track], toPlaylist playlistID: UUID) -> Bool {
        guard let index = snapshot.playlists.firstIndex(where: { $0.id == playlistID }) else { return false }
        var updated = snapshot
        var included = Set(updated.playlists[index].trackIDs)
        for track in tracks {
            let track = resolve(track, in: updated.tracks)
            guard included.insert(track.id).inserted else { continue }
            if !updated.tracks.contains(where: { $0.id == track.id }) {
                guard track.driveSource != nil else { continue }
                updated.tracks.append(track)
            }
            updated.playlists[index].trackIDs.append(track.id)
        }
        return updated == snapshot || savePlaylistChanges(updated)
    }

    private func resolve(_ track: Track, in tracks: [Track]) -> Track {
        guard let source = track.driveSource else { return track }
        let saved = tracks.first {
            $0.driveSource?.accountID == source.accountID && $0.driveSource?.fileID == source.fileID
        }
        guard let saved else { return track }
        return Track(id: saved.id, fileName: track.fileName, title: saved.title, artist: saved.artist,
                     album: saved.album, duration: saved.duration, driveSource: source)
    }

    private func editPlaylist(_ playlistID: UUID, change: (inout Playlist) -> Void) {
        guard let index = snapshot.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var updated = snapshot
        change(&updated.playlists[index])
        if updated.playlists[index] != snapshot.playlists[index] { _ = savePlaylistChanges(updated) }
    }

    func isFavorite(_ track: Track) -> Bool {
        snapshot.favoriteTrackIDs.contains(resolve(track).id)
    }

    /// Favoriting a Google Drive song also saves it to the library so the Favorites folder can list it.
    @discardableResult
    func setFavorite(_ track: Track, to favorite: Bool) -> Bool {
        var updated = snapshot
        let track = resolve(track, in: updated.tracks)
        if favorite {
            guard !updated.favoriteTrackIDs.contains(track.id) else { return true }
            if !updated.tracks.contains(where: { $0.id == track.id }) {
                guard track.driveSource != nil else { return false }
                updated.tracks.append(track)
            }
            updated.favoriteTrackIDs.append(track.id)
        } else {
            updated.favoriteTrackIDs.removeAll { $0 == track.id }
        }
        return updated == snapshot || savePlaylistChanges(updated)
    }

    private func savePlaylistChanges(_ updated: LibrarySnapshot) -> Bool {
        guard let storage else { return false }
        do {
            try storage.save(updated)
            snapshot = updated
            hasUnsavedPlays = false
            storageIssue = nil
            return true
        } catch {
            storageIssue = "Playlist changes couldn’t be saved. Check your available storage and try again."
            return false
        }
    }

    func importFiles(_ sources: [URL], intoPlaylist playlistID: UUID? = nil) async -> String? {
        guard !sources.isEmpty else { return nil }
        guard canImport, let storage else {
            return storageIssue ?? "Another music import is already in progress."
        }
        isImporting = true
        defer { isImporting = false }

        var imported: [Track] = []
        var failed: [String] = []
        for source in sources {
            do {
                imported.append(try await importer.copyTrack(from: source, into: storage.audioFolder))
            } catch {
                failed.append(source.lastPathComponent)
            }
        }

        if !imported.isEmpty {
            var updated = snapshot
            updated.tracks.append(contentsOf: imported)
            if let playlistID {
                guard let index = updated.playlists.firstIndex(where: { $0.id == playlistID }) else {
                    await importer.removeCopies(imported, from: storage.audioFolder)
                    return "This playlist is no longer available."
                }
                updated.playlists[index].trackIDs.append(contentsOf: imported.map(\.id))
            }
            do {
                try storage.save(updated)
                snapshot = updated
                hasUnsavedPlays = false
                storageIssue = nil
            } catch {
                await importer.removeCopies(imported, from: storage.audioFolder)
                return "The imported songs couldn’t be saved. Check your available storage and try again."
            }
        }

        guard let firstFailure = failed.first else { return nil }
        if failed.count == 1 {
            return "Couldn’t import \(firstFailure). Check that it’s a playable audio file and available in Files."
        }
        return "Imported \(imported.count) of \(sources.count) files. Check that the remaining files are playable and available in Files."
    }

    func record(_ play: ListeningPlay, for track: Track) {
        guard play.isRecordable else { return }
        var updated = snapshot
        if track.driveSource != nil {
            if let index = updated.tracks.firstIndex(where: { $0.id == track.id }) {
                updated.tracks[index] = track
            } else {
                updated.tracks.append(track)
            }
        }
        updated.record(play)
        guard updated != snapshot else { return }
        snapshot = updated
        hasUnsavedPlays = true
    }

    func savePendingPlays() {
        guard hasUnsavedPlays, let storage else { return }

        do {
            try storage.save(snapshot)
            hasUnsavedPlays = false
            storageIssue = nil
        } catch {
            storageIssue = "Listening history couldn’t be saved. Check available space, then play a track or export history to retry."
        }
    }
}

private struct LibraryStorage {
    let audioFolder: URL
    private let indexFile: URL

    init() throws {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = support.appendingPathComponent("NeedleLog", isDirectory: true)
        audioFolder = folder.appendingPathComponent("Audio", isDirectory: true)
        indexFile = folder.appendingPathComponent("Library.json")
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
    }

    func load() throws -> LibrarySnapshot {
        do {
            return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: indexFile))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return LibrarySnapshot()
        }
    }

    func save(_ snapshot: LibrarySnapshot) throws {
        try JSONEncoder().encode(snapshot).write(to: indexFile, options: .atomic)
    }
}

private actor AudioImporter {
    func copyTrack(from source: URL, into folder: URL) async throws -> Track {
        let id = UUID()
        let fileName = source.pathExtension.isEmpty ? id.uuidString : "\(id.uuidString).\(source.pathExtension)"
        let destination = folder.appendingPathComponent(fileName)

        do {
            try copyFromFiles(source, to: destination)

            let asset = AVURLAsset(url: destination)
            let duration = try await asset.load(.duration).seconds
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard duration.isFinite, duration > 0, !audioTracks.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            let title = await audioTag(.commonIdentifierTitle, from: metadata)
            let artist = await audioTag(.commonIdentifierArtist, from: metadata)
            let album = await audioTag(.commonIdentifierAlbumName, from: metadata)

            return Track(
                id: id, fileName: fileName, title: title ?? source.deletingPathExtension().lastPathComponent,
                artist: artist, album: album, duration: duration
            )
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func removeCopies(_ tracks: [Track], from folder: URL) {
        for track in tracks {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(track.fileName))
        }
    }

    private func copyFromFiles(_ source: URL, to destination: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError { throw error }
        if let error = copyError { throw error }
    }

}

func audioTag(_ identifier: AVMetadataIdentifier, from items: [AVMetadataItem]) async -> String? {
    for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
        if let value = try? await item.load(.stringValue) {
            let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty { return tag }
        }
    }
    return nil
}
