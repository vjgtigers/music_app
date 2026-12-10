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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = SongListLabel.titlePointSize
    @ScaledMetric(relativeTo: .caption) private var detailSize = SongListLabel.detailPointSize

    init(key: TrackArtworkKey?, title: String, detail: String? = nil) {
        self.key = key
        self.title = title
        self.detail = detail
    }

    init(track: Track, detail: String? = nil) {
        self.init(key: TrackArtworkKey(track: track), title: track.title, detail: detail ?? track.songListDetail)
    }

    var body: some View {
        HStack(spacing: Self.artworkSpacing) {
            TrackThumbnail(key: key)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: titleSize))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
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

    static func text(for count: Int) -> String {
        count == 1 ? "1 song" : "\(count.formatted()) songs"
    }

    var body: some View {
        Text(Self.text(for: count))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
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
                        TrackArtwork(track: track).frame(width: 38, height: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.subheadline.weight(.semibold))
                            Text(player.showsBuffering ? "Buffering…" : (track.artist ?? "Unknown artist"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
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
                .disabled(!player.hasNext)
                .opacity(player.hasNext ? 1 : 0.35)
                .accessibilityLabel("Next track")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .buttonStyle(.plain)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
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
                            queueRow(tracks[index], at: index)
                                .id(index)
                                // Touch and hold a song, then drag it to a new place in the queue.
                                .onDrag {
                                    draggedQueueIndex = index
                                    return NSItemProvider(object: tracks[index].title as NSString)
                                }
                                .onDrop(of: [.text], delegate: QueueReorderDropDelegate(
                                    targetIndex: index, draggedIndex: $draggedQueueIndex, player: player
                                ))
                        }
                    }
                    .scrollTargetLayout()

                    // Kept outside the rows above so the queue's scroll position only tracks songs.
                    if !tracks.isEmpty {
                        SongCountFooter(count: tracks.count)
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
                        Button("Collapse queue") { dismiss() }
                    }
                }
            }
            .navigationTitle("Queue")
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

    private func queueRow(_ track: Track, at index: Int) -> some View {
        let isCurrent = index == player.currentQueueIndex

        return Button {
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
            .padding(SongListLabel.rowInsets)
            .background(isCurrent ? Color.teal.opacity(0.12) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 16 + SongListLabel.artworkSpacing + 44)
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityValue(isCurrent ? "Current track" : "")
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
                MediaVolumeSlider()
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)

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
            .disabled(!player.hasNext)
            .opacity(player.hasNext ? 1 : 0.35)
            .accessibilityLabel("Next track")
        }
        .buttonStyle(.plain)
        .font(.title2)
        .frame(maxWidth: .infinity)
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

func playbackTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let total = Int(seconds)
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}
