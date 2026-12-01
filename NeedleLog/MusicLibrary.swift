import AVFoundation
import Combine
import Foundation

@MainActor
final class MusicLibrary: ObservableObject {
    @Published private(set) var snapshot = LibrarySnapshot()
    @Published private(set) var isImporting = false
    @Published private(set) var storageIssue: String?
    @Published var importIssue: String?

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
        guard let source = track.driveSource else { return track }
        let saved = snapshot.tracks.first {
            $0.driveSource?.accountID == source.accountID && $0.driveSource?.fileID == source.fileID
        }
        guard let saved else { return track }
        return Track(id: saved.id, fileName: track.fileName, title: saved.title, artist: saved.artist,
                     album: saved.album, duration: saved.duration, driveSource: source)
    }

    func importFiles(_ sources: [URL]) async {
        guard canImport, let storage, !sources.isEmpty else { return }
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
            do {
                try storage.save(updated)
                snapshot = updated
                hasUnsavedPlays = false
                storageIssue = nil
            } catch {
                await importer.removeCopies(imported, from: storage.audioFolder)
                importIssue = "The imported songs couldn’t be saved. Check your available storage and try again."
                return
            }
        }

        if let firstFailure = failed.first {
            if failed.count == 1 {
                importIssue = "Couldn’t import \(firstFailure). Check that it’s a playable audio file and available in Files."
            } else {
                importIssue = "Imported \(imported.count) of \(sources.count) files. Check that the remaining files are playable and available in Files."
            }
        }
    }

    func record(_ play: ListeningPlay, for track: Track) {
        guard play.secondsListened > 0 else { return }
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
