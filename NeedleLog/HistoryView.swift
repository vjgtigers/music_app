import SwiftUI
import UniformTypeIdentifiers

struct HistoryView: View {
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController

    @State private var exportDocument: HistoryDocument?
    @State private var presentsExporter = false
    @State private var exportFailed = false

    var body: some View {
        NavigationStack {
            let snapshot = library.snapshot
            let tracks = Dictionary(uniqueKeysWithValues: snapshot.tracks.map { ($0.id, $0) })
            List {
                if let issue = library.storageIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if !snapshot.plays.isEmpty {
                    Section("Listening totals") {
                        LabeledContent("Plays", value: snapshot.plays.count.formatted())
                        let seconds = snapshot.plays.reduce(0.0) { $0 + $1.secondsListened }
                        LabeledContent("Time played", value: playbackTime(seconds))
                    }
                    Section("Recent plays") {
                        ForEach(snapshot.plays.reversed()) { play in
                            historyRow(play, track: tracks[play.trackID])
                        }
                    }
                }
            }
            .overlay {
                if snapshot.plays.isEmpty && library.storageIssue == nil {
                    ContentUnavailableView(
                        "No listening history", systemImage: "clock",
                        description: Text("Songs you play will appear here.")
                    )
                }
            }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        player.checkpoint()
                        exportDocument = HistoryDocument(data: library.snapshot.historyCSV())
                        presentsExporter = true
                    } label: {
                        Label("Export history as CSV", systemImage: "square.and.arrow.up")
                    }
                    .disabled(snapshot.plays.isEmpty)
                }
            }
        }
        .fileExporter(
            isPresented: $presentsExporter, document: exportDocument,
            contentType: .commaSeparatedText, defaultFilename: "Needle Log History"
        ) { result in
            if case .failure = result { exportFailed = true }
        }
        .alert("History export failed", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try saving the CSV to a different location in Files.")
        }
    }

    private func historyRow(_ play: ListeningPlay, track: Track?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(track?.title ?? "Unknown track").font(.headline)
            Text(track?.artist ?? "Unknown artist").foregroundStyle(.secondary)
            Text(play.startedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            Text("\(playbackTime(play.secondsListened)) played")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if track?.driveSource != nil {
                Label("Google Drive", systemImage: "externaldrive")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
