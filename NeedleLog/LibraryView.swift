import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController

    @State private var presentsImporter = false
    @State private var importIssue: String?
    @State private var search = ""

    private var visibleTracks: [Track] {
        library.snapshot.tracks.filter { track in
            guard track.driveSource == nil else { return false }
            return search.isEmpty || [track.title, track.artist, track.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            let tracks = visibleTracks
            List {
                if let issue = library.storageIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                ForEach(tracks) { track in
                    Button {
                        player.play(track, in: tracks)
                    } label: {
                        HStack(spacing: 12) {
                            TrackArtwork()
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title)
                                    .foregroundStyle(.primary)
                                Text(track.artist ?? "Unknown artist")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays this song")
                    .contextMenu { AddToPlaylistMenu(library: library, track: track) }
                }
            }
            .listStyle(.plain)
            .overlay {
                if !library.snapshot.tracks.contains(where: { $0.driveSource == nil }) && library.storageIssue == nil {
                    ContentUnavailableView {
                        Label("Your library is empty", systemImage: "music.note.list")
                    } description: {
                        Text("Choose audio files from Files to listen offline.")
                    } actions: {
                        Button("Import music") { presentsImporter = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(!library.canImport)
                    }
                } else if !search.isEmpty && tracks.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .navigationTitle("Library")
            .searchable(text: $search, prompt: "Songs, artists, albums")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if library.isImporting {
                        ProgressView().accessibilityLabel("Importing music")
                    } else {
                        Button { presentsImporter = true } label: {
                            Label("Import music", systemImage: "plus")
                        }
                        .disabled(!library.canImport)
                    }
                }
            }
        }
        .fileImporter(isPresented: $presentsImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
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
