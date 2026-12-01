import Combine
import SwiftUI

@main
@MainActor
struct NeedleLogApp: App {
    @StateObject private var library: MusicLibrary
    @StateObject private var drive: GoogleDriveConnection
    @StateObject private var player: PlaybackController
    @StateObject private var rides = RideRecorder()

    init() {
        let library = MusicLibrary()
        let drive = GoogleDriveConnection()
        _library = StateObject(wrappedValue: library)
        _drive = StateObject(wrappedValue: drive)
        _player = StateObject(wrappedValue: PlaybackController(library: library, drive: drive))
    }

    var body: some Scene {
        WindowGroup {
            MusicTabs(library: library, player: player, drive: drive, rides: rides)
                .tint(.teal)
                .task { await drive.restore() }
                .onOpenURL { drive.openCallback($0) }
        }
    }
}

private struct MusicTabs: View {
    let library: MusicLibrary
    let player: PlaybackController
    let drive: GoogleDriveConnection
    let rides: RideRecorder

    @Environment(\.scenePhase) private var scenePhase
    @State private var showsNowPlaying = false
    @State private var playbackIssue: String?

    var body: some View {
        TabView {
            LibraryView(library: library, player: player)
                .safeAreaInset(edge: .bottom, spacing: 0) { playerBar }
                .tabItem { Label("Library", systemImage: "music.note.list") }

            DriveView(connection: drive, player: player)
                .safeAreaInset(edge: .bottom, spacing: 0) { playerBar }
                .tabItem { Label("Drive", systemImage: "externaldrive") }

            HistoryView(library: library, player: player)
                .safeAreaInset(edge: .bottom, spacing: 0) { playerBar }
                .tabItem { Label("History", systemImage: "clock") }

            RidesView(recorder: rides, library: library, player: player)
                .safeAreaInset(edge: .bottom, spacing: 0) { playerBar }
                .tabItem { Label("Rides", systemImage: "location.circle") }
        }
        .sheet(isPresented: $showsNowPlaying) {
            NowPlayingView(player: player)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                rides.becameActive()
            } else {
                player.checkpoint()
                rides.checkpoint()
            }
        }
        .onReceive(player.$playbackIssue.compactMap { $0 }) { issue in
            playbackIssue = issue
        }
        .alert("Playback issue", isPresented: Binding(
            get: { playbackIssue != nil },
            set: { presented in
                if !presented {
                    playbackIssue = nil
                    player.playbackIssue = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playbackIssue ?? "")
        }
    }

    private var playerBar: some View {
        PlayerBar(player: player) { showsNowPlaying = true }
    }
}
