import Combine
import SwiftUI
import UIKit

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

private enum MusicTab: String, CaseIterable {
    case playlists = "Playlists"
    case library = "Library"
    case drive = "Drive"
    case history = "History"
    case rides = "Rides"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .playlists: "music.note.list"
        case .library: "music.note"
        case .drive: "externaldrive"
        case .history: "clock"
        case .rides: "location.circle"
        case .settings: "gearshape"
        }
    }
}

private struct MusicTabs: View {
    let library: MusicLibrary
    let player: PlaybackController
    let drive: GoogleDriveConnection
    let rides: RideRecorder

    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = MusicTab.playlists
    @State private var visitedTabs: Set<MusicTab> = [.playlists]
    @State private var showsNowPlaying = false
    @State private var playbackIssue: String?

    var body: some View {
        ZStack {
            ForEach(MusicTab.allCases.filter { visitedTabs.contains($0) }, id: \.self) { tab in
                screen(for: tab)
                    .opacity(selectedTab == tab ? 1 : 0)
                    .allowsHitTesting(selectedTab == tab)
                    .accessibilityHidden(selectedTab != tab)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                playerBar
                tabBar
            }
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

    @ViewBuilder
    private func screen(for tab: MusicTab) -> some View {
        switch tab {
        case .playlists: PlaylistsView(library: library, drive: drive, player: player)
        case .library: LibraryView(library: library, player: player)
        case .drive: DriveView(connection: drive, library: library, player: player)
        case .history: HistoryView(library: library, player: player)
        case .rides: RidesView(recorder: rides, library: library, player: player)
        case .settings: SettingsView()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(MusicTab.allCases, id: \.self) { tab in
                Button {
                    visitedTabs.insert(tab)
                    selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 20, weight: .medium))
                        Text(tab.rawValue)
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    .foregroundStyle(selectedTab == tab ? Color.teal : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 49)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var playerBar: some View {
        PlayerBar(player: player) { showsNowPlaying = true }
    }
}

private struct SettingsView: View {
    var body: some View {
        NavigationStack {
            Form {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: url) {
                        Label("App Permissions", systemImage: "hand.raised")
                    }
                    .accessibilityHint("Opens Needle Log’s settings in iOS")
                }
            }
            .navigationTitle("Settings")
        }
    }
}
