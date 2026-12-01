import GoogleSignInSwift
import SwiftUI

struct DriveView: View {
    @ObservedObject var connection: GoogleDriveConnection
    let player: PlaybackController
    @State private var path: [DriveFile] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let account = connection.account {
                    DriveFolderView(id: "root", name: "My Drive", account: account, connection: connection, player: player)
                        .id(account.id)
                } else {
                    connectionScreen
                        .navigationTitle("Drive")
                }
            }
            .navigationDestination(for: DriveFile.self) { folder in
                if let account = connection.account {
                    DriveFolderView(id: folder.id, name: folder.name, account: account, connection: connection, player: player)
                }
            }
            .toolbar {
                if let account = connection.account {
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
        .onChange(of: connection.account?.id) { _, _ in path.removeAll() }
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
                Text(connection.connectionIssue ?? "Sign in to browse and play audio files from My Drive.")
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
    let player: PlaybackController

    @State private var files: [DriveFile]?
    @State private var isLoading = false
    @State private var issue: String?

    var body: some View {
        let folders = (files ?? []).filter(\.isFolder)
        let songs = (files ?? []).filter { !$0.isFolder }
        List {
            if let issue, files != nil {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !folders.isEmpty {
                Section("Folders") {
                    ForEach(folders) { folder in
                        NavigationLink(value: folder) { Label(folder.name, systemImage: "folder") }
                    }
                }
            }
            if !songs.isEmpty {
                Section("Music") {
                    ForEach(songs) { song in
                        Button { play(song, in: songs) } label: {
                            Label(song.name, systemImage: "music.note")
                        }
                        .disabled(!song.canStream)
                        .accessibilityHint(song.canStream ? "Streams this song from Drive" : "Drive does not allow playback of this file")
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
            } else if files?.isEmpty == true && issue == nil {
                ContentUnavailableView("No music or folders", systemImage: "folder")
            }
        }
        .navigationTitle(name)
        .task { if files == nil { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        issue = nil
        defer { isLoading = false }
        do {
            let token = try await connection.accessToken(for: account.id)
            let contents = try await GoogleDriveAPI.contents(of: id, token: token)
            try Task.checkCancellation()
            guard connection.account?.id == account.id else { return }
            files = contents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            guard !Task.isCancelled, connection.account?.id == account.id else { return }
            issue = (error as? DriveError)?.localizedDescription ?? "Drive couldn’t load this folder. Check your connection."
        }
    }

    private func play(_ song: DriveFile, in songs: [DriveFile]) {
        let tracks = songs.filter(\.canStream).map { entry in
            Track(id: UUID(), fileName: entry.name, title: (entry.name as NSString).deletingPathExtension,
                  artist: nil, album: nil, duration: 0,
                  driveSource: DriveSource(accountID: account.id, fileID: entry.id, mimeType: entry.mimeType))
        }
        guard let selected = tracks.first(where: { $0.driveSource?.fileID == song.id }) else { return }
        player.play(selected, in: tracks)
    }
}
