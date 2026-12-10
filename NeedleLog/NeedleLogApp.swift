import AppIntents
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
    @AppStorage(DistanceUnit.storageKey) private var distanceUnit = DistanceUnit.regionDefault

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
                .environment(\.distanceUnit, distanceUnit)
                .task { await drive.restore() }
                .onOpenURL { url in
                    if url == RideActivityAttributes.rideURL {
                        rides.showRidesTab()
                    } else {
                        drive.openCallback(url)
                    }
                }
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

/// How the Playlists tab shows its playlists.
enum PlaylistLayout: String, CaseIterable {
    case list = "List"
    case tiles = "Tiles"

    static let storageKey = "playlistLayout"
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
    @AppStorage("resumeLastSession") private var resumesLastSession = true
    @State private var selectedTab = MusicTab.playlists
    @State private var visitedTabs: Set<MusicTab> = [.playlists]
    // Tapping the current tab again bumps its value, and the screen pops back to its main page.
    @State private var tabResets: [MusicTab: Int] = [:]
    @State private var showsNowPlaying = false
    @State private var playbackIssue: String?
    @State private var bottomBarHeight: CGFloat = 0
    @State private var shownRidesTabRequests = 0
    @State private var isRecordingRide = false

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
        // A ride started, or Ride Controls opened, from Siri or the Shortcuts app opens on the Rides tab,
        // so you can see the ride recording.
        .onReceive(rides.$ridesTabRequests) { requests in
            guard requests > shownRidesTabRequests else { return }
            shownRidesTabRequests = requests
            showRidesPage()
        }
        // Only whether a ride is recording, not each GPS fix, so the tabs aren't redrawn every second.
        .onReceive(rides.$activeRide.map { $0 != nil }.removeDuplicates()) { isRecordingRide = $0 }
        .onChange(of: playlistPreloadCount, initial: true) { _, count in
            player.setPlaylistPreloadCount(count)
        }
        .onChange(of: gaplessPlayback, initial: true) { _, enabled in
            player.setGaplessPlayback(enabled)
        }
        .onChange(of: skipsSilence, initial: true) { _, enabled in
            player.setSkipSilence(enabled)
        }
        .onChange(of: resumesLastSession, initial: true) { _, enabled in
            player.setResumeLastSession(enabled)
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

    /// Brings up the Rides tab's first page, where the ride being recorded shows, unless the tab is hidden in Settings.
    private func showRidesPage() {
        guard showsRidesTab else { return }
        showsNowPlaying = false
        visitedTabs.insert(.rides)
        tabResets[.rides, default: 0] += 1
        selectedTab = .rides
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
                                        gaplessPlayback: $gaplessPlayback, skipsSilence: $skipsSilence,
                                        resumesLastSession: $resumesLastSession,
                                        library: library, rides: rides, player: player)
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
                            .overlay(alignment: .topTrailing) {
                                // Shows from any tab that a ride is recording.
                                if tab == .rides && isRecordingRide {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 8, height: 8)
                                        .offset(x: 4, y: -2)
                                }
                            }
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
                .accessibilityLabel(tab == .rides && isRecordingRide ? "Rides, recording" : tab.rawValue)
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
    @Binding var resumesLastSession: Bool
    let library: MusicLibrary
    let rides: RideRecorder
    let player: PlaybackController
    @AppStorage(MoreRideGraphs.unlockedKey) private var moreGraphsUnlocked = false
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.dark
    @AppStorage(PlaylistLayout.storageKey) private var playlistLayout = PlaylistLayout.list
    @AppStorage(DistanceUnit.storageKey) private var distanceUnit = DistanceUnit.regionDefault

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

                    NavigationLink {
                        siriSettings
                    } label: {
                        Label("Siri & Shortcuts", systemImage: "mic")
                    }

                    NavigationLink {
                        StorageSettingsView(library: library, rides: rides, player: player)
                    } label: {
                        Label("Storage", systemImage: "internaldrive")
                    }
                }

                // Not the last section: the space kept clear of the mini-player is placed between the last
                // section and its footer, which would push this footer far below its switch.
                Section {
                    Toggle("Assume More Graphs Unlocked", isOn: $moreGraphsUnlocked)
                } header: {
                    Text("Testing")
                } footer: {
                    Text("Treats the subscription for more ride graphs as active, so More graphs opens on ride screens. There’s no real subscription yet.")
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
            Picker("Playlist Layout", selection: $playlistLayout) {
                ForEach(PlaylistLayout.allCases, id: \.self) { layout in
                    Text(layout.rawValue).tag(layout)
                }
            }
            Toggle("Show Rides Tab", isOn: $showsRidesTab)
            Picker(selection: $distanceUnit) {
                ForEach(DistanceUnit.allCases, id: \.self) { unit in
                    Text(unit.rawValue).tag(unit)
                }
            } label: {
                Text("Distance Units")
                Text(distanceUnit == .miles ? "Rides show miles, mph and feet." : "Rides show kilometers, km/h and meters.")
            }
        }
        .navigationTitle("Appearance")
    }

    /// What to say to Siri for each shortcut, and a link to Needle Log's page in the Shortcuts app.
    private var siriSettings: some View {
        Form {
            Section("Rides") { phraseRows(NeedleLogShortcuts.rideExamples) }
            Section("Music") { phraseRows(NeedleLogShortcuts.musicExamples) }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            ListEndNote("Say a phrase to Siri, or run the shortcuts from the Shortcuts app or the Action Button. Siri understands other wordings too, such as “Shuffle my favorite songs in Needle Log.” An automation in the Shortcuts app can also run Start Ride by itself, such as when your helmet headset connects over Bluetooth.")
        }
        .navigationTitle("Siri & Shortcuts")
    }

    private func phraseRows(_ examples: [ShortcutPhraseExample]) -> some View {
        ForEach(examples) { example in
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(example.title)
                    Text("“\(example.phrase)”")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: example.systemImage)
            }
        }
    }

    private var playbackSettings: some View {
        Form {
            Section {
                Toggle("Resume Where You Left Off", isOn: $resumesLastSession)
            } footer: {
                Text("When you open Needle Log, your last queue and song come back, paused where you stopped. Press play to carry on. Google Drive songs play once you’re signed in.")
            }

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
            }
            ListEndNote("Buffer the start of Google Drive songs before and after the current track, in playback order.")
        }
        .navigationTitle("Playback")
    }
}

private enum StorageCategory: CaseIterable, Identifiable {
    case importedSongs, driveDownloads, artwork, history, rides, scans

    var id: Self { self }

    var title: String {
        switch self {
        case .importedSongs: "Imported Songs"
        case .driveDownloads: "Downloaded Drive Songs"
        case .artwork: "Artwork Cache"
        case .history: "Library Data and Listening History"
        case .rides: "Rides"
        case .scans: "Silence Scans"
        }
    }

    var countTitle: String {
        switch self {
        case .importedSongs, .driveDownloads: "Songs"
        case .artwork: "Images"
        case .history: "Listening sessions"
        case .rides: "Rides"
        case .scans: "Songs scanned"
        }
    }

    var deleteTitle: String {
        switch self {
        case .importedSongs: "Delete All Imported Songs"
        case .driveDownloads: "Delete All Downloaded Songs"
        case .artwork: "Clear Artwork Cache"
        case .history: "Clear Listening History"
        case .rides: "Delete All Rides"
        case .scans: "Clear Silence Scans"
        }
    }

    var footer: String {
        switch self {
        case .importedSongs: "Songs you imported from Files, and their audio files. Deleting them also removes them from playlists and favorites. Google Drive songs aren’t affected."
        case .driveDownloads: "Google Drive songs saved on this device for offline listening. Downloading songs isn’t available yet, so nothing is stored here."
        case .artwork: "Small thumbnails saved for song lists and the Lock Screen. They’re saved again as songs play."
        case .history: "The song list, playlists, favorites and every recorded listening session. Clearing the history keeps your songs and playlists."
        case .rides: "Recorded routes and their speed data. A ride that’s being recorded is kept."
        case .scans: "Where each song’s silence starts and ends, used by Skip Silence. Songs are scanned again when they next play."
        }
    }

    var confirmationTitle: String {
        switch self {
        case .importedSongs: "Delete all imported songs?"
        case .driveDownloads: "Delete all downloaded songs?"
        case .artwork: "Clear the artwork cache?"
        case .history: "Clear your listening history?"
        case .rides: "Delete all rides?"
        case .scans: "Clear silence scans?"
        }
    }

    var confirmationMessage: String {
        switch self {
        case .importedSongs: "The audio files are deleted from this device. This can’t be undone."
        case .driveDownloads: "The downloaded copies are deleted from this device. The songs stay in Google Drive."
        case .artwork: "Artwork is saved again the next time songs play."
        case .history: "History, Recently Played, Most Played and Most Skipped start over. This can’t be undone."
        case .rides: "Every saved ride and its route is deleted. This can’t be undone."
        case .scans: "Skip Silence scans songs again the next time they play."
        }
    }
}

/// How much space Needle Log's saved data uses, measured from its folder in Application Support.
private struct StorageUsage {
    var bytes: [StorageCategory: Int64] = [:]
    var artworkFiles = 0

    var total: Int64 { bytes.values.reduce(0, +) }

    static func measure() -> StorageUsage {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NeedleLog", isDirectory: true) else { return StorageUsage() }

        var usage = StorageUsage()
        usage.bytes[.importedSongs] = size(of: root.appendingPathComponent("Audio", isDirectory: true)).bytes
        let artwork = size(of: root.appendingPathComponent("Artwork", isDirectory: true))
        usage.bytes[.artwork] = artwork.bytes
        usage.artworkFiles = artwork.files
        usage.bytes[.history] = size(of: root.appendingPathComponent("Library.json")).bytes
        usage.bytes[.rides] = size(of: root.appendingPathComponent("Rides", isDirectory: true)).bytes
        return usage
    }

    private static func size(of url: URL) -> (bytes: Int64, files: Int) {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        func fileSize(_ file: URL) -> Int64? {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return Int64(values.totalFileAllocatedSize ?? 0)
        }

        if let single = fileSize(url) { return (single, 1) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return (0, 0) }
        var bytes: Int64 = 0
        var count = 0
        for case let file as URL in files {
            if let size = fileSize(file) {
                bytes += size
                count += 1
            }
        }
        return (bytes, count)
    }
}

private struct StorageSettingsView: View {
    @ObservedObject var library: MusicLibrary
    @ObservedObject var rides: RideRecorder
    let player: PlaybackController
    @EnvironmentObject private var artwork: TrackArtworkStore

    @State private var usage = StorageUsage()
    @State private var pendingDeletion: StorageCategory?

    private var importedSongIDs: Set<UUID> {
        Set(library.snapshot.tracks.filter { $0.driveSource == nil }.map(\.id))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Used by Needle Log", value: format(usage.total))
            } footer: {
                Text("Deleting asks you to confirm first, and Cancel leaves everything as it is.")
            }

            ForEach(StorageCategory.allCases) { category in
                Section {
                    LabeledContent(category.title, value: format(usage.bytes[category] ?? 0))
                    LabeledContent(category.countTitle, value: count(for: category).formatted())
                    Button(category.deleteTitle, role: .destructive) { pendingDeletion = category }
                        .disabled(count(for: category) == 0 || (category == .rides && rides.activeRide != nil))
                } footer: {
                    // The last category's note goes under the list instead, as a footer there would sit too low.
                    if category != StorageCategory.allCases.last {
                        Text(category.footer)
                    }
                }
            }
            if let last = StorageCategory.allCases.last {
                ListEndNote(last.footer)
            }
        }
        .navigationTitle("Storage")
        .task { await refresh() }
        .confirmationDialog(
            pendingDeletion?.confirmationTitle ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { category in
            Button(category.deleteTitle, role: .destructive) {
                Task { await delete(category) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { category in
            Text(category.confirmationMessage)
        }
    }

    private func count(for category: StorageCategory) -> Int {
        switch category {
        case .importedSongs: importedSongIDs.count
        case .driveDownloads: 0
        case .artwork: usage.artworkFiles
        case .history: library.snapshot.plays.count
        case .rides: rides.rides.count
        case .scans: player.silenceScanCount
        }
    }

    private func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    private func refresh() async {
        var measured = await Task.detached(priority: .utility) { StorageUsage.measure() }.value
        measured.bytes[.scans] = Int64(player.silenceScanBytes)
        usage = measured
    }

    private func delete(_ category: StorageCategory) async {
        switch category {
        case .importedSongs: library.deleteTracks(importedSongIDs)
        case .driveDownloads: break // Nothing to delete until Drive songs can be downloaded.
        case .artwork: await artwork.removeAll()
        case .history: library.clearListeningHistory()
        case .rides: rides.deleteFinishedRides()
        case .scans: player.clearSilenceScans()
        }
        await refresh()
    }
}
