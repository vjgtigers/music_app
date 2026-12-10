import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct TrackArtwork: View {
    let key: TrackArtworkKey?
    @EnvironmentObject private var artwork: TrackArtworkStore
    @State private var loadedKey: TrackArtworkKey?
    @State private var image: UIImage?

    init(key: TrackArtworkKey?) {
        self.key = key
    }

    init(track: Track?) {
        self.init(key: track.map { TrackArtworkKey(track: $0) })
    }

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                if loadedKey == key, let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(Color.teal.gradient)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.20))
        }
        .task(id: key) {
            guard let key else { return }
            let saved = await artwork.image(for: key)
            guard !Task.isCancelled else { return }
            loadedKey = key
            image = artwork.cachedImage(for: key) ?? saved
        }
        .onReceive(artwork.updates) { updated in
            guard updated == key else { return }
            loadedKey = updated
            image = artwork.cachedImage(for: updated)
        }
        .accessibilityHidden(true)
    }
}

struct TrackThumbnail: View {
    let key: TrackArtworkKey?

    init(key: TrackArtworkKey?) {
        self.key = key
    }

    init(track: Track?) {
        self.init(key: track.map { TrackArtworkKey(track: $0) })
    }

    var body: some View {
        TrackArtwork(key: key).frame(width: 44, height: 44)
    }
}

struct SongListLabel: View {
    static let rowInsets = EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16)
    static let minimumHeight: CGFloat = 51
    static let artworkSpacing: CGFloat = 14
    static let titlePointSize: CGFloat = 15
    static let detailPointSize: CGFloat = 14

    let key: TrackArtworkKey?
    let title: String
    let detail: String?
    /// Shows a small heart after the title.
    let isFavorite: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = SongListLabel.titlePointSize
    @ScaledMetric(relativeTo: .caption) private var detailSize = SongListLabel.detailPointSize

    init(key: TrackArtworkKey?, title: String, detail: String? = nil, isFavorite: Bool = false) {
        self.key = key
        self.title = title
        self.detail = detail
        self.isFavorite = isFavorite
    }

    init(track: Track, detail: String? = nil, isFavorite: Bool = false) {
        self.init(key: TrackArtworkKey(track: track), title: track.title, detail: detail ?? track.songListDetail,
                  isFavorite: isFavorite)
    }

    var body: some View {
        HStack(spacing: Self.artworkSpacing) {
            TrackThumbnail(key: key)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: titleSize))
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: detailSize * 0.8))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Favorite")
                    }
                }
                if let detail {
                    Text(detail)
                        .font(.system(size: detailSize).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension Track {
    var songListDetail: String? {
        if duration.isFinite, duration > 0, duration < Double(Int.max) {
            return playbackTime(duration)
        }
        return artist ?? (driveSource == nil ? nil : "Google Drive")
    }
}

/// Small gray text under a song list, such as "12 songs".
struct SongCountFooter: View {
    let count: Int
    /// The songs' total length, shown after the count when given.
    var duration: TimeInterval? = nil
    /// Shown last, such as when the songs will finish.
    var note: String? = nil

    static func text(for count: Int) -> String {
        count == 1 ? "1 song" : "\(count.formatted()) songs"
    }

    var body: some View {
        let length = duration.flatMap { $0 >= 60 ? Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) : nil }
        Text([Self.text(for: count), length, note].compactMap { $0 }.joined(separator: " · "))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

/// A note under a List or Form's last section. Use it there instead of a footer: the space every list keeps clear of
/// the mini-player is placed between the last section and its footer, which pushes a footer far below its rows.
struct ListEndNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Section {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        }
        .listSectionSpacing(0)
    }
}

/// One line of text that scrolls sideways when it's too long to fit, pausing at the start of each pass.
/// With Reduce Motion on, a long line is cut short instead.
struct MarqueeText: View {
    let text: String
    let font: Font

    private static let gap: CGFloat = 40
    private static let pointsPerSecond: CGFloat = 30
    private static let pause: Duration = .seconds(2)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var scrolls: Bool { !reduceMotion && availableWidth > 0 && textWidth > availableWidth }

    private struct ScrollSettings: Equatable {
        let text: String
        let distance: CGFloat
        let scrolls: Bool
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The still line shows when the text fits; it also sets the height and the width available.
            .opacity(scrolls ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .background(alignment: .leading) {
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if scrolls {
                    // A second copy follows the first, so each pass ends where it began.
                    HStack(spacing: Self.gap) {
                        Text(text)
                        Text(text)
                    }
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: offset)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: ScrollSettings(text: text, distance: textWidth + Self.gap, scrolls: scrolls)) {
                await scroll(by: textWidth + Self.gap)
            }
    }

    private func scroll(by distance: CGFloat) async {
        resetOffset()
        guard scrolls else { return }
        let duration = Double(distance / Self.pointsPerSecond)
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: duration)) { offset = -distance }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            resetOffset()
        }
    }

    private func resetOffset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { offset = 0 }
    }
}

struct PlayerBar: View {
    @ObservedObject var player: PlaybackController
    let showNowPlaying: () -> Void

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 8) {
                Button(action: showNowPlaying) {
                    HStack(spacing: 10) {
                        TrackArtwork(track: track)
                            .frame(width: 38, height: 38)
                            .overlay {
                                // Stands in for the "Buffering…" line the title used to have under it.
                                if player.showsBuffering {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 38 * 0.2))
                                }
                            }
                        MarqueeText(text: track.title, font: .body.weight(.semibold))
                        if player.sleepTimerEnd != nil || player.sleepsAtEndOfSong {
                            Image(systemName: "moon.zzz.fill")
                                .font(.caption)
                                .foregroundStyle(.teal)
                                .accessibilityLabel("Sleep timer on")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityValue(player.showsBuffering ? "Buffering" : "")
                .accessibilityHint("Opens the play queue")

                Button(action: { player.togglePlayback() }) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                Button(action: { player.playNext() }) {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 44, height: 44)
                }
                .disabled(!player.canPlayNext)
                .opacity(player.canPlayNext ? 1 : 0.35)
                .accessibilityLabel("Next track")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .buttonStyle(.plain)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
            .overlay(alignment: .topLeading) {
                // How far into the song playback is, along the top edge.
                let progress = player.duration > 0 ? min(max(player.position / player.duration, 0), 1) : 0
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: proxy.size.width * progress, height: 2)
                }
                .frame(height: 2)
                .accessibilityHidden(true)
            }
        }
    }
}

struct NowPlayingView: View {
    @ObservedObject var player: PlaybackController
    @ObservedObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var draggedPosition: TimeInterval?
    @State private var visibleQueueIndex: Int?
    @State private var centeredTrackID: UUID?
    @State private var draggedQueueIndex: Int?

    var body: some View {
        NavigationStack {
            let tracks = player.queue
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(tracks.indices, id: \.self) { index in
                            let isCurrent = index == player.currentQueueIndex
                            QueueRow(track: tracks[index], index: index, isCurrent: isCurrent,
                                     canRemove: !isCurrent || player.canRemoveCurrentTrack,
                                     player: player, library: library, draggedIndex: $draggedQueueIndex)
                                .equatable()
                                .id(index)
                        }
                    }
                    .scrollTargetLayout()

                    // Kept outside the rows above so the queue's scroll position only tracks songs.
                    if !tracks.isEmpty {
                        // A song whose length isn't known yet would make the total wrong, so it's left out then.
                        let length = tracks.contains { $0.duration <= 0 } ? nil : tracks.reduce(0) { $0 + $1.duration }
                        SongCountFooter(count: tracks.count, duration: length, note: queueEndTime(tracks))
                            .padding(.vertical, 16)
                    }
                }
            }
            .scrollPosition(id: $visibleQueueIndex, anchor: .center)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let track = player.currentTrack {
                    playbackPanel(for: track)
                }
            }
            .overlay {
                if tracks.isEmpty {
                    ContentUnavailableView {
                        Label("Queue is empty", systemImage: "music.note.list")
                    } actions: {
                        if !library.snapshot.tracks.isEmpty {
                            Button("Shuffle All Songs", systemImage: "shuffle") { player.shuffleLibrary(favoritesOnly: false) }
                                .buttonStyle(.borderedProminent)
                            if !library.snapshot.favoriteTrackIDs.isEmpty {
                                Button("Shuffle Favorites", systemImage: "heart") { player.shuffleLibrary(favoritesOnly: true) }
                                    .buttonStyle(.bordered)
                            }
                        }
                        Button("Collapse queue") { dismiss() }
                    }
                }
            }
            .navigationTitle("Queue")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    repeatButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    QueueOptionsMenu(hasQueue: !tracks.isEmpty, hasNext: player.hasNext,
                                     canShuffle: player.canShuffleUpcoming, player: player, library: library)
                        .equatable()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: player.currentTrack?.id) { _, _ in draggedPosition = nil }
        .onChange(of: player.currentQueueIndex, initial: true) { _, index in
            // Follow playback to a new song, but stay put when the current song only moved in the queue.
            if player.currentTrack?.id != centeredTrackID { visibleQueueIndex = index }
            centeredTrackID = player.currentTrack?.id
            draggedPosition = nil
        }
    }

    /// When the queue will finish if it keeps playing, or nil when that isn't known: while paused, repeating, or
    /// with a song whose length isn't known yet.
    private func queueEndTime(_ tracks: [Track]) -> String? {
        guard player.isPlaying, player.repeatMode == .off, player.duration > 0,
              let index = player.currentQueueIndex else { return nil }
        let upcoming = tracks.dropFirst(index + 1)
        guard !upcoming.contains(where: { $0.duration <= 0 }) else { return nil }
        let remaining = max(0, player.duration - player.position) + upcoming.reduce(0) { $0 + $1.duration }
        return "ends at " + Date.now.addingTimeInterval(remaining).formatted(date: .omitted, time: .shortened)
    }

    private func playbackPanel(for track: Track) -> some View {
        VStack(spacing: verticalSizeClass == .compact ? 4 : 10) {
            HStack(spacing: 12) {
                TrackThumbnail(track: track)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if player.showsBuffering {
                        Text("Buffering…").font(.caption).foregroundStyle(.secondary)
                    } else if let artist = track.artist {
                        Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            progressControls
            transportControls
            VStack(alignment: .trailing, spacing: 0) {
                HStack(spacing: 8) {
                    MediaVolumeSlider()
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                    AudioRoutePicker()
                        .frame(width: 44, height: 44)
                }

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)
                        .frame(width: 30, height: 30)
                        .background(Color.teal.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse queue")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, verticalSizeClass == .compact ? 4 : 12)
        .frame(maxWidth: 500)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var progressControls: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { draggedPosition ?? player.position },
                set: { value in
                    if draggedPosition != nil { draggedPosition = value }
                    else { player.seek(to: value) }
                }
            ), in: 0...max(player.duration, 0.01), onEditingChanged: { editing in
                if editing {
                    draggedPosition = player.position
                } else if let position = draggedPosition {
                    draggedPosition = nil
                    player.seek(to: position)
                }
            })
            .accessibilityLabel("Playback position")
            .accessibilityValue(playbackTime(draggedPosition ?? player.position))
            .disabled(player.duration <= 0)

            HStack {
                Text(playbackTime(draggedPosition ?? player.position))
                Spacer()
                Text(playbackTime(player.duration))
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    /// Steps through repeat off, the whole queue, and the current song.
    private var repeatButton: some View {
        Button {
            player.cycleRepeatMode()
        } label: {
            Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.accentColor)
        }
        .accessibilityLabel("Repeat")
        .accessibilityValue(repeatDescription)
    }

    private var repeatDescription: String {
        switch player.repeatMode {
        case .off: "Off"
        case .all: "Queue"
        case .one: "Current song"
        }
    }

    private var transportControls: some View {
        HStack(spacing: 12) {
            Button(action: { player.playPrevious() }) {
                Image(systemName: "backward.end.fill").frame(width: 48, height: 48)
            }
            .accessibilityLabel("Previous track")

            Button(action: { player.togglePlayback() }) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Circle())
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button(action: { player.playNext() }) {
                Image(systemName: "forward.end.fill").frame(width: 48, height: 48)
            }
            .disabled(!player.canPlayNext)
            .opacity(player.canPlayNext ? 1 : 0.35)
            .accessibilityLabel("Next track")
        }
        .buttonStyle(.plain)
        .font(.title2)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            SleepTimerMenu(end: player.sleepTimerEnd, atEndOfSong: player.sleepsAtEndOfSong, player: player)
                .equatable()
        }
        .overlay(alignment: .trailing) { favoriteButton }
    }

    /// Sits at the row's trailing edge so the transport buttons keep their centered positions.
    private var favoriteButton: some View {
        let track = player.currentTrack
        let isFavorite = track.map(library.isFavorite) ?? false

        return Button {
            guard let track else { return }
            library.setFavorite(track, to: !isFavorite)
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.title2)
                .foregroundStyle(isFavorite ? Color.primary : Color.secondary)
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .disabled(track == nil)
        .accessibilityLabel(isFavorite ? "Remove from favorites" : "Add to favorites")
    }
}

/// Shuffles, saves or clears the queue. The menu doubles as the confirmation for clearing. Like `QueueRow`, it
/// compares only what it shows, so the open menu isn't rebuilt each time the playing song's time moves.
private struct QueueOptionsMenu: View, Equatable {
    let hasQueue: Bool
    let hasNext: Bool
    let canShuffle: Bool
    let player: PlaybackController
    let library: MusicLibrary

    @State private var savesQueue = false
    @State private var playlistName = ""

    static func == (lhs: QueueOptionsMenu, rhs: QueueOptionsMenu) -> Bool {
        lhs.hasQueue == rhs.hasQueue && lhs.hasNext == rhs.hasNext && lhs.canShuffle == rhs.canShuffle
            && lhs.player === rhs.player && lhs.library === rhs.library
    }

    var body: some View {
        Menu {
            Button("Shuffle Up Next", systemImage: "shuffle") { player.shuffleUpcoming() }
                .disabled(!canShuffle)
            Button("Save Queue as Playlist", systemImage: "text.badge.plus") {
                playlistName = ""
                savesQueue = true
            }
            Button("Clear Up Next", systemImage: "text.badge.minus", role: .destructive) { player.clearUpcoming() }
                .disabled(!hasNext)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuOrder(.fixed)
        .disabled(!hasQueue)
        .accessibilityLabel("Queue options")
        .alert("Save Queue as Playlist", isPresented: $savesQueue) {
            TextField("Playlist name", text: $playlistName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let id = library.createPlaylist(named: playlistName) {
                    _ = library.addTracks(player.queue, toPlaylist: id)
                }
            }
            .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The queue's songs are added in their current order.")
        }
    }
}

/// Pauses playback after a while or at the end of the song. Like `QueueRow`, it compares only what it shows, so the
/// open menu isn't rebuilt, and doesn't flash, each time the playing song's time moves.
private struct SleepTimerMenu: View, Equatable {
    let end: Date?
    let atEndOfSong: Bool
    let player: PlaybackController

    private static let minuteChoices = [15, 30, 45, 60, 90, 120]

    static func == (lhs: SleepTimerMenu, rhs: SleepTimerMenu) -> Bool {
        lhs.end == rhs.end && lhs.atEndOfSong == rhs.atEndOfSong && lhs.player === rhs.player
    }

    var body: some View {
        let isOn = end != nil || atEndOfSong
        Menu {
            if isOn {
                Text(status)
                Button("Turn Off Sleep Timer", systemImage: "xmark") { player.cancelSleepTimer() }
            }
            Section("Pause playback") {
                ForEach(Self.minuteChoices, id: \.self) { minutes in
                    Button(minutes == 60 ? "In 1 hour" : minutes == 120 ? "In 2 hours" : "In \(minutes) minutes") {
                        player.setSleepTimer(after: TimeInterval(minutes * 60))
                    }
                }
                Button("When This Song Ends") { player.setSleepTimerToEndOfSong() }
            }
        } label: {
            Image(systemName: isOn ? "moon.zzz.fill" : "moon.zzz")
                .font(.title2)
                .foregroundStyle(isOn ? Color.teal : Color.secondary)
                .frame(width: 48, height: 48)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(isOn ? status : "Off")
    }

    private var status: String {
        if let end { return "Pauses at \(end.formatted(date: .omitted, time: .shortened))" }
        return "Stops when this song ends"
    }
}

/// One song in the queue. The queue screen updates several times a second while a song plays, as its time moves.
/// Comparing rows by their song and place lets SwiftUI skip redrawing rows that haven't changed, which also keeps
/// an open ⋯ menu from being rebuilt, and flashing, on every update.
private struct QueueRow: View, Equatable {
    let track: Track
    let index: Int
    let isCurrent: Bool
    /// False for the playing song when there's no other song to move on to.
    let canRemove: Bool
    let player: PlaybackController
    let library: MusicLibrary
    @Binding var draggedIndex: Int?

    static func == (lhs: QueueRow, rhs: QueueRow) -> Bool {
        lhs.track == rhs.track && lhs.index == rhs.index && lhs.isCurrent == rhs.isCurrent && lhs.canRemove == rhs.canRemove
            && lhs.player === rhs.player && lhs.library === rhs.library
    }

    var body: some View {
        let insets = SongListLabel.rowInsets

        HStack(spacing: 4) {
            Button {
                player.playQueuedTrack(at: index)
            } label: {
                HStack(spacing: 12) {
                    SongListLabel(track: track)
                    if isCurrent {
                        Image(systemName: "waveform")
                            .foregroundStyle(.teal)
                            .accessibilityHidden(true)
                    }
                }
                // The row's leading edge stays part of the button; the menu sits inside the trailing inset.
                .padding(EdgeInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityValue(isCurrent ? "Current track" : "")

            SongOptionsMenu(library: library, track: track,
                            removeFromQueue: canRemove ? { [player, index, isCurrent] in
                                // The playing song makes way for the next one before it's taken out.
                                if isCurrent { player.removeCurrentTrack() } else { player.removeQueuedTrack(at: index) }
                            } : nil)
        }
        .padding(.trailing, insets.trailing)
        .background(isCurrent ? Color.teal.opacity(0.12) : Color.clear)
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 16 + SongListLabel.artworkSpacing + 44)
        }
        // Touch and hold a song, then drag it to a new place in the queue.
        .onDrag {
            draggedIndex = index
            return NSItemProvider(object: track.title as NSString)
        }
        .onDrop(of: [.text], delegate: QueueReorderDropDelegate(
            targetIndex: index, draggedIndex: $draggedIndex, player: player
        ))
    }
}

/// Moves the dragged song into each row it passes over, so the queue shows the new order while dragging.
private struct QueueReorderDropDelegate: DropDelegate {
    let targetIndex: Int
    @Binding var draggedIndex: Int?
    let player: PlaybackController

    func validateDrop(info: DropInfo) -> Bool {
        draggedIndex != nil
    }

    func dropEntered(info: DropInfo) {
        guard let draggedIndex, draggedIndex != targetIndex else { return }
        withAnimation {
            player.moveQueuedTrack(from: draggedIndex, to: targetIndex)
        }
        self.draggedIndex = targetIndex
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedIndex = nil
        return true
    }
}

private struct MediaVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView()
        // MediaPlayer still uses this property to show the volume slider by itself.
        volume.showsRouteButton = false
        volume.tintColor = .systemTeal
        return volume
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

/// Chooses where audio plays, such as the phone, a Bluetooth headset or AirPlay.
private struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .systemTeal
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

func playbackTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let total = Int(seconds)
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}
