import Combine
import SwiftUI
import UIKit

@main
@MainActor
struct NeedleLogApp: App {
    @StateObject private var library: MusicLibrary
    @StateObject private var drive: GoogleDriveConnection
    @StateObject private var artwork: TrackArtworkStore
    @StateObject private var player: PlaybackController
    @StateObject private var rides = RideRecorder()
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.dark

    init() {
        let library = MusicLibrary()
        let drive = GoogleDriveConnection()
        let artwork = TrackArtworkStore()
        _library = StateObject(wrappedValue: library)
        _drive = StateObject(wrappedValue: drive)
        _artwork = StateObject(wrappedValue: artwork)
        _player = StateObject(wrappedValue: PlaybackController(library: library, drive: drive, artwork: artwork))
    }

    var body: some Scene {
        WindowGroup {
            MusicTabs(library: library, player: player, drive: drive, rides: rides)
                .environmentObject(artwork)
                .tint(.teal)
                .preferredColorScheme(appearanceMode.colorScheme)
                .task { await drive.restore() }
                .onOpenURL { drive.openCallback($0) }
        }
    }
}

enum AppearanceMode: String, CaseIterable {
    case dark = "Dark"
    case light = "Light"
    case system = "System"

    /// `nil` lets the app follow the device's appearance.
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

private struct TabResetTokenKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Changes when the person taps the tab they are already on.
    var tabResetToken: Int {
        get { self[TabResetTokenKey.self] }
        set { self[TabResetTokenKey.self] = newValue }
    }
}

extension View {
    /// Apply to a tab's first page so tapping its tab again slides back to it.
    func popsToRoot() -> some View {
        modifier(PopToRoot())
    }
}

struct PopToRoot: ViewModifier {
    @Environment(\.tabResetToken) private var token

    func body(content: Content) -> some View {
        content.background(NavigationPopper(token: token))
    }
}

/// Reaches the UIKit navigation controller behind a NavigationStack to pop with the native slide.
private struct NavigationPopper: UIViewControllerRepresentable {
    let token: Int

    final class Coordinator {
        var token: Int
        init(token: Int) { self.token = token }
    }

    func makeCoordinator() -> Coordinator { Coordinator(token: token) }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard context.coordinator.token != token else { return }
        context.coordinator.token = token
        DispatchQueue.main.async {
            controller.navigationController?.popToRootViewController(animated: true)
        }
    }
}

private enum MusicTab: String, CaseIterable {
    case playlists = "Playlists"
    case library = "Library"
    case connections = "Connections"
    case history = "History"
    case rides = "Rides"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .playlists: "music.note.list"
        case .library: "music.note"
        case .connections: "link"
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
    @AppStorage("showRidesTab") private var showsRidesTab = true
    @AppStorage("playlistPreloadCount") private var playlistPreloadCount = 0
    @AppStorage("gaplessPlayback") private var gaplessPlayback = false
    @AppStorage("skipSilence") private var skipsSilence = false
    @State private var selectedTab = MusicTab.playlists
    @State private var visitedTabs: Set<MusicTab> = [.playlists]
    // Tapping the current tab again bumps its value, and the screen pops back to its main page.
    @State private var tabResets: [MusicTab: Int] = [:]
    @State private var showsNowPlaying = false
    @State private var playbackIssue: String?
    @State private var bottomBarHeight: CGFloat = 0

    var body: some View {
        ZStack {
            ForEach(MusicTab.allCases.filter { visitedTabs.contains($0) }, id: \.self) { tab in
                screen(for: tab)
                    .environment(\.tabResetToken, tabResets[tab, default: 0])
                    .opacity(selectedTab == tab ? 1 : 0)
                    .allowsHitTesting(selectedTab == tab)
                    .accessibilityHidden(selectedTab != tab)
            }
        }
        // Scroll views don't pick up the bottom bars' height from the safe area inset below,
        // so reserve it explicitly to let the last rows scroll clear of the mini-player and tab bar.
        .contentMargins(.bottom, bottomBarHeight, for: .scrollContent)
        .contentMargins(.bottom, bottomBarHeight, for: .scrollIndicators)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                playerBar
                tabBar
            }
            .background(GeometryReader { geometry in
                Color.clear.preference(key: BottomBarHeightKey.self, value: geometry.size.height)
            })
        }
        .onPreferenceChange(BottomBarHeightKey.self) { bottomBarHeight = $0 }
        .fullScreenCover(isPresented: $showsNowPlaying) {
            NowPlayingView(player: player, library: library)
                .alert("Playback issue", isPresented: playbackIssueIsPresented(inQueue: true)) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(playbackIssue ?? "")
                }
        }
        .onChange(of: showsRidesTab) { _, visible in
            if !visible && selectedTab == .rides { selectedTab = .playlists }
        }
        .onChange(of: playlistPreloadCount, initial: true) { _, count in
            player.setPlaylistPreloadCount(count)
        }
        .onChange(of: gaplessPlayback, initial: true) { _, enabled in
            player.setGaplessPlayback(enabled)
        }
        .onChange(of: skipsSilence, initial: true) { _, enabled in
            player.setSkipSilence(enabled)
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
        .alert("Playback issue", isPresented: playbackIssueIsPresented(inQueue: false)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playbackIssue ?? "")
        }
    }

    private func playbackIssueIsPresented(inQueue: Bool) -> Binding<Bool> {
        Binding(
            get: { showsNowPlaying == inQueue && playbackIssue != nil },
            set: { presented in
                if !presented && showsNowPlaying == inQueue {
                    playbackIssue = nil
                    player.playbackIssue = nil
                }
            }
        )
    }

    @ViewBuilder
    private func screen(for tab: MusicTab) -> some View {
        switch tab {
        case .playlists: PlaylistsView(library: library, drive: drive, player: player)
        case .library: LibraryView(library: library, drive: drive, player: player)
        case .connections: ConnectionsView(connection: drive, library: library, player: player)
        case .history: HistoryView(library: library, player: player)
        case .rides: RidesView(recorder: rides, library: library, player: player)
        case .settings: SettingsView(showsRidesTab: $showsRidesTab, playlistPreloadCount: $playlistPreloadCount,
                                        gaplessPlayback: $gaplessPlayback, skipsSilence: $skipsSilence)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(MusicTab.allCases.filter { showsRidesTab || $0 != .rides }, id: \.self) { tab in
                Button {
                    if selectedTab == tab { tabResets[tab, default: 0] += 1 }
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

private struct BottomBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SettingsView: View {
    @Binding var showsRidesTab: Bool
    @Binding var playlistPreloadCount: Int
    @Binding var gaplessPlayback: Bool
    @Binding var skipsSilence: Bool
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.dark

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        appearanceSettings
                    } label: {
                        Label("Appearance", systemImage: "paintbrush")
                    }

                    NavigationLink {
                        playbackSettings
                    } label: {
                        Label("Playback", systemImage: "play.circle")
                    }
                }

                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Section {
                        Link(destination: url) {
                            Label("App Permissions", systemImage: "hand.raised")
                        }
                        .accessibilityHint("Opens Needle Log’s settings in iOS")
                    }
                }
            }
            .navigationTitle("Settings")
            .popsToRoot()
        }
    }

    private var appearanceSettings: some View {
        Form {
            Picker("Theme", selection: $appearanceMode) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            Toggle("Show Rides Tab", isOn: $showsRidesTab)
        }
        .navigationTitle("Appearance")
    }

    private var playbackSettings: some View {
        Form {
            Section {
                Toggle("Gapless Playback", isOn: $gaplessPlayback)
            } footer: {
                Text("Gets the next song ready before the current one ends, so there is no pause between songs. It applies from the next song you start. Turn it off to go back to the original player.")
            }

            Section {
                Toggle("Skip Silence at Song Edges", isOn: $skipsSilence)
            } footer: {
                Text("""
                    Jumps past silence at the start of a song and moves on when the end goes quiet. It scans each song once, the first time it plays. For Google Drive songs that uses a little data, one time only.

                    • The first play of a song that hasn’t been scanned yet can start with a moment of silence.
                    • Quiet intros, fade-outs, live recordings and songs that end in silence on purpose may be cut short.
                    • Skipped silence doesn’t count as time listened, and History may show a position jump where it was skipped.
                    """)
            }

            Section {
                Picker("Playlist Preloading", selection: $playlistPreloadCount) {
                    Text("Off").tag(0)
                    ForEach(1...PlaybackController.maxPlaylistPreloadCount, id: \.self) { count in
                        Text("\(count) \(count == 1 ? "song" : "songs") each way").tag(count)
                    }
                }
            } footer: {
                Text("Buffer the start of Google Drive songs before and after the current track, in playback order.")
            }
        }
        .navigationTitle("Playback")
    }
}
