import SwiftUI

/// Very large playback buttons and the ride's speed, for a phone on the bike's mount and gloved hands.
struct RideControlsView: View {
    @Environment(\.distanceUnit) private var unit
    @ObservedObject var player: PlaybackController
    @ObservedObject var recorder: RideRecorder
    @ObservedObject var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// Goes up with each press, for a tap you can feel through gloves.
    @State private var presses = 0
    @State private var confirmsFinish = false

    var body: some View {
        // Phone mounts are often sideways, where the screen is too short to stack everything.
        let isShort = verticalSizeClass == .compact
        VStack(spacing: isShort ? 12 : 20) {
            HStack {
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
                Spacer()
                if recorder.activeRide != nil {
                    Button("Finish Ride", role: .destructive) { confirmsFinish = true }
                        .font(.title3.weight(.semibold))
                        .padding(.trailing, 12)
                        .confirmationDialog("Finish this ride?", isPresented: $confirmsFinish, titleVisibility: .visible) {
                            Button("Finish Ride", role: .destructive) {
                                recorder.finish()
                            }
                            Button("Keep Recording", role: .cancel) {}
                        } message: {
                            Text("Recording stops and the ride is saved. A finished ride can’t be continued.")
                        }
                }
                Button("Done") { dismiss() }
                    .font(.title3.weight(.semibold))
            }

            if isShort {
                HStack(spacing: 24) {
                    rideStatus
                    Spacer(minLength: 0)
                    nowPlaying(isShort: true)
                }
                Spacer(minLength: 0)
            } else {
                rideStatus
                Spacer(minLength: 0)
                nowPlaying(isShort: false)
                Spacer(minLength: 0)
            }

            HStack(spacing: 14) {
                let hasTrack = player.currentTrack != nil
                controlButton("backward.end.fill", label: "Previous track", isEnabled: hasTrack) { player.playPrevious() }
                controlButton(player.isPlaying ? "pause.fill" : "play.fill", label: player.isPlaying ? "Pause" : "Play",
                              isEnabled: hasTrack) { player.togglePlayback() }
                controlButton("forward.end.fill", label: "Next track", isEnabled: player.canPlayNext) { player.playNext() }
            }
            .frame(height: isShort ? 120 : 160)
        }
        .padding()
        .sensoryFeedback(.impact(weight: .medium), trigger: presses)
        // The page is meant to be glanced at on the mount, so the screen stays on while it's open.
        .onAppear { recorder.showsRideControls = true }
        .onDisappear { recorder.showsRideControls = false }
    }

    @ViewBuilder
    private var rideStatus: some View {
        if let ride = recorder.activeRide {
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ride.points.last?.usableSpeed.map { Int(unit.speed($0).rounded()).formatted() } ?? "–")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(unit.speedSymbol).font(.title2.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text("\(rideDistance(ride.distance, unit)) · \(playbackTime(ride.movingTime)) moving")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let last = ride.points.last,
                       context.date.timeIntervalSince(last.time) > MotorcycleRide.maximumSpeedGap {
                        Label("No GPS fix for \(playbackTime(context.date.timeIntervalSince(last.time)))",
                              systemImage: "location.slash")
                            .font(.headline)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        } else if recorder.isStarting {
            ProgressView("Starting…").font(.title3)
        } else {
            VStack(spacing: 8) {
                Button {
                    presses += 1
                    recorder.start()
                } label: {
                    Label("Start Ride", systemImage: "location.fill")
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                // Such as location access being off; the Rides screen links to Settings.
                if let issue = recorder.locationIssue {
                    Text(issue).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
        }
    }

    private func nowPlaying(isShort: Bool) -> some View {
        VStack(spacing: 6) {
            Text(player.currentTrack?.title ?? "Nothing playing")
                .font(.title.weight(.bold))
                .lineLimit(isShort ? 1 : 2)
            if let artist = player.currentTrack?.artist {
                Text(artist).font(.title3).foregroundStyle(.secondary).lineLimit(1)
            }
            if let track = player.currentTrack {
                let isFavorite = library.isFavorite(track)
                Button {
                    presses += 1
                    library.setFavorite(track, to: !isFavorite)
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.system(size: isShort ? 26 : 32, weight: .semibold))
                        .foregroundStyle(isFavorite ? Color.primary : Color.secondary)
                        .frame(width: isShort ? 48 : 64, height: isShort ? 44 : 64)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            }
            if let index = player.currentQueueIndex, player.queue.indices.contains(index + 1) {
                Text("Next: \(player.queue[index + 1].title)")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func controlButton(_ symbol: String, label: String, isEnabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 24))
                .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}
