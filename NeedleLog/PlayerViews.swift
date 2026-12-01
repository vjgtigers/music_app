import SwiftUI

struct TrackArtwork: View {
    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.20)
                    .fill(Color.teal.gradient)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .accessibilityHidden(true)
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
                        TrackArtwork().frame(width: 38, height: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.subheadline.weight(.semibold))
                            Text(player.isBuffering ? "Buffering…" : (track.artist ?? "Unknown artist"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Opens Now Playing")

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
    @Environment(\.dismiss) private var dismiss
    @State private var draggedPosition: TimeInterval?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let track = player.currentTrack {
                    VStack(alignment: .leading, spacing: 24) {
                        TrackArtwork()
                            .aspectRatio(1, contentMode: .fit)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(track.title).font(.title.bold())
                            Text(track.artist ?? "Unknown artist").foregroundStyle(.secondary)
                            if let album = track.album {
                                Text(album).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }

                        progressControls
                        if player.isBuffering { ProgressView("Buffering…") }
                        transportControls
                    }
                    .frame(maxWidth: 440)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: player.currentTrack?.id) { _, _ in draggedPosition = nil }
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
        HStack(spacing: 24) {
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
    }
}

func playbackTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let total = Int(seconds)
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}
