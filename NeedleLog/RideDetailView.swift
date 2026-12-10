import MapKit
import SwiftUI

/// Compared so the page isn't rebuilt each time the ride list updates, about once a second while a ride records,
/// when nothing it shows has changed. Unchanged arrays compare quickly because they share storage.
extension RideDetailView: Equatable {
    static func == (lhs: RideDetailView, rhs: RideDetailView) -> Bool {
        lhs.ride == rhs.ride && lhs.isDemo == rhs.isDemo && lhs.history == rhs.history
            && lhs.rides.map(\.id) == rhs.rides.map(\.id)
    }
}

struct RideDetailView: View {
    @Environment(\.distanceUnit) private var unit
    let ride: MotorcycleRide
    let rides: [MotorcycleRide]
    let history: LibrarySnapshot
    var isDemo = false
    /// Saves a new name for the ride; nil where rides can't be renamed, such as the demo.
    var rename: ((String) -> Void)? = nil
    /// Plays songs as a new queue; nil where the songs aren't in the library, such as the demo.
    var play: (([Track]) -> Void)? = nil
    /// Deletes the ride; nil where rides can't be deleted, such as the demo.
    var delete: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false
    @AppStorage(MoreRideGraphs.unlockedKey) private var moreGraphsUnlocked = false
    @State private var showsSubscribePrompt = false
    @State private var showsRename = false
    @State private var showsMap = false
    @State private var draftName = ""
    /// The name just saved here, shown until the ride passed in catches up. The outer nil means none was saved.
    @State private var savedName: String??

    var body: some View {
        let music = ride.musicTracks(from: history.plays, through: ride.lastRecordedAt)
        let tracks = Dictionary(uniqueKeysWithValues: history.tracks.map { ($0.id, $0) })
        let acceleration = RideAcceleration(ride: ride).summary()
        let replay = RideReplay(ride: ride, history: history)
        let topSpeedTime = ride.points.max { ($0.usableSpeed ?? -1) < ($1.usableSpeed ?? -1) }?.time
        List {
            Section {
                NavigationLink {
                    RideReplayView(timeline: replay, isDemo: isDemo)
                } label: {
                    Label("Replay ride", systemImage: "play.circle")
                }
                ShareLink(item: summary(songCount: music.count)) {
                    Label("Share summary", systemImage: "text.quote")
                }
                if !ride.points.isEmpty {
                    ShareLink(item: RideGPXFile(ride: ride),
                              preview: SharePreview("Ride route (GPX)", image: Image(systemName: "map"))) {
                        Label("Export route (GPX)", systemImage: "square.and.arrow.up")
                    }
                }
            }
            if ride.points.count > 1 {
                Section("Route") {
                    RideTrace(points: ride.points).frame(height: 180)
                    Button {
                        showsMap = true
                    } label: {
                        Label("View on Map", systemImage: "map")
                    }
                    if moreGraphsUnlocked {
                        NavigationLink {
                            RideGraphsView(ride: ride, history: history, isDemo: isDemo)
                        } label: {
                            Label("More graphs", systemImage: "chart.xyaxis.line")
                        }
                    } else {
                        Button {
                            showsSubscribePrompt = true
                        } label: {
                            Label("Unlock more graphs", systemImage: "lock")
                        }
                    }
                }
            }
            Section("Ride statistics") {
                LabeledContent("Distance", value: rideDistance(ride.distance, unit))
                LabeledContent("Elapsed time", value: playbackTime(ride.elapsed(through: ride.lastRecordedAt)))
                LabeledContent("Moving time", value: playbackTime(ride.movingTime))
                let stopped = ride.elapsed(through: ride.lastRecordedAt) - ride.movingTime
                if stopped >= 60 { LabeledContent("Stopped", value: playbackTime(stopped)) }
                LabeledContent("Average moving speed", value: rideSpeed(ride.averageMovingSpeed, unit))
                // The climb is one of the More Graphs figures, so it shows here only once those are unlocked.
                if moreGraphsUnlocked, let climb = ride.climb() {
                    LabeledContent("Climbed", value: rideHeight(climb, unit))
                }
                LabeledContent {
                    Text(rideSpeed(ride.topSpeed, unit))
                } label: {
                    Text("Top GPS speed")
                    if ride.topSpeed != nil, let song = topSpeedTime.flatMap({ song(at: $0, in: replay) }) {
                        Text("Playing \(song)")
                    }
                }
                LabeledContent("GPS fixes", value: ride.points.count.formatted())
                if ride.endedAt == nil { Text("Incomplete · through last GPS fix").foregroundStyle(.secondary) }
            }
            Section {
                if acceleration.readingCount == 0 {
                    Text("Not enough GPS speed readings to measure acceleration on this ride.")
                        .foregroundStyle(.secondary)
                } else {
                    accelerationPeak("Hardest braking", acceleration.hardestBraking, replay: replay)
                    accelerationPeak("Hardest acceleration", acceleration.hardestAcceleration, replay: replay)
                    LabeledContent("Hard braking", value: rideTimes(acceleration.hardBrakingCount))
                    LabeledContent("Hard acceleration", value: rideTimes(acceleration.hardAccelerationCount))
                }
            } header: {
                Text("Acceleration and braking")
            } footer: {
                Text(rideAccelerationNote)
            }
            Section("Music during the ride") {
                let total = music.reduce(0.0) { $0 + $1.seconds }
                LabeledContent("Time played", value: playbackTime(total))
                if music.isEmpty { Text("No recorded listening during this ride.").foregroundStyle(.secondary) }
                // The ride's songs in the order they first played, skipping any no longer in the library.
                let soundtrack = music
                    .sorted { ($0.windows.first?.start ?? .distantFuture) < ($1.windows.first?.start ?? .distantFuture) }
                    .compactMap { tracks[$0.id] }
                if let play, !soundtrack.isEmpty {
                    Button("Play These Songs", systemImage: "play.fill") { play(soundtrack) }
                }
                ForEach(music) { song in
                    let track = tracks[song.id]
                    let title = track?.title ?? "Unknown track"
                    NavigationLink {
                        RideSongView(ride: ride, song: song, title: title, rides: rides, plays: history.plays, isDemo: isDemo)
                    } label: {
                        SongListLabel(key: track.map { TrackArtworkKey(track: $0) },
                                      title: title, detail: playbackTime(song.seconds))
                    }
                    .listRowInsets(SongListLabel.rowInsets)
                }
            }
        }
        .navigationTitle(isDemo ? "Demo ride" : (name ?? ride.startedAt.formatted(date: .abbreviated, time: .omitted)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if rename != nil {
                Button("Rename", systemImage: "pencil") {
                    draftName = name ?? ""
                    showsRename = true
                }
            }
            if delete != nil {
                Button("Delete", systemImage: "trash") { confirmsDelete = true }
            }
        }
        .confirmationDialog("Delete this ride?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Ride", role: .destructive) {
                delete?()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The route and statistics will be deleted. Your songs and listening history stay. This can’t be undone.")
        }
        .sheet(isPresented: $showsMap) {
            RideMapSheet(ride: ride, title: isDemo ? "Demo ride" : (name ?? ride.startedAt.formatted(date: .abbreviated, time: .omitted)))
        }
        .alert("Rename Ride", isPresented: $showsRename) {
            TextField("Ride name", text: $draftName)
            Button("Save") {
                rename?(draftName)
                let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                savedName = .some(trimmed.isEmpty ? nil : String(trimmed.prefix(80)))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it blank to show the ride by its date.")
        }
        // A placeholder until there's a real subscription to offer.
        .alert("Subscribe to Unlock", isPresented: $showsSubscribePrompt) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("More graphs, like speed with your songs, lean angle and g-force, come with a Needle Log subscription.")
        }
    }

    private var name: String? { savedName ?? ride.name }

    /// A hardest value, with when it happened so it can be found in the replay.
    private func accelerationPeak(_ title: String, _ sample: RideAccelerationSample?, replay: RideReplay) -> some View {
        LabeledContent {
            Text(sample.map { rideAcceleration($0.acceleration) } ?? "None")
        } label: {
            Text(title)
            if let sample {
                let playing = song(at: sample.time, in: replay).map { " · playing \($0)" } ?? ""
                Text("\(playbackTime(sample.time.timeIntervalSince(ride.startedAt))) into the ride" + playing)
            }
        }
    }

    /// A few lines about the ride to send in a message or post.
    private func summary(songCount: Int) -> String {
        var lines = [
            (name ?? "Ride") + " · " + ride.startedAt.formatted(date: .abbreviated, time: .shortened),
            "Distance: " + rideDistance(ride.distance, unit),
            "Moving time: " + playbackTime(ride.movingTime),
            "Average moving speed: " + rideSpeed(ride.averageMovingSpeed, unit),
            "Top GPS speed: " + rideSpeed(ride.topSpeed, unit),
        ]
        // Like the Climbed row, the climb is shared only once More Graphs is unlocked.
        if moreGraphsUnlocked, let climb = ride.climb() { lines.append("Climbed: " + rideHeight(climb, unit)) }
        if songCount > 0 { lines.append("Songs played: " + songCount.formatted()) }
        return lines.joined(separator: "\n")
    }

    /// The title of the song that was playing at `time`, if one was.
    private func song(at time: Date, in replay: RideReplay) -> String? {
        replay.song(at: time.timeIntervalSince(ride.startedAt)).map { replay.tracks[$0.trackID]?.title ?? "Unknown track" }
    }
}

private struct RideSongView: View {
    @Environment(\.distanceUnit) private var unit
    let ride: MotorcycleRide
    let song: RideSong
    let title: String
    let rides: [MotorcycleRide]
    let plays: [ListeningPlay]
    let isDemo: Bool

    var body: some View {
        let windows = song.windows
        let comparison = ride.compareSpeed(during: windows)
        let acceleration = RideAcceleration(ride: ride)
        let duringSong = acceleration.summary { sample in windows.contains { $0.contains(sample.time) } }
        let restOfRide = acceleration.summary { sample in !windows.contains { $0.contains(sample.time) } }
        List {
            Section {
                NavigationLink {
                    RoadComparisonView(trackID: song.id, rides: rides, plays: plays, isDemo: isDemo)
                } label: {
                    Label("Compare across rides", systemImage: "road.lanes")
                }
            }
            Section("Route during playback") {
                if comparison.routeSections.isEmpty {
                    Text("No recorded route between GPS fixes overlapped this song.")
                        .foregroundStyle(.secondary)
                } else {
                    RideTrace(points: ride.points, highlights: comparison.routeSections).frame(height: 190)
                    LabeledContent("Matched route time", value: rideSeconds(comparison.matchedRouteSeconds))
                }
                LabeledContent("Time played", value: rideSeconds(song.seconds))
                LabeledContent("Play sessions", value: song.plays.count.formatted())
            }

            Section("Average moving speed") {
                LabeledContent("During this song", value: rideSpeed(comparison.averageDuringSong, unit))
                LabeledContent("Rest of the ride", value: rideSpeed(comparison.averageElsewhere, unit))
                if let songSpeed = comparison.averageDuringSong, let otherSpeed = comparison.averageElsewhere {
                    let difference = songSpeed - otherSpeed
                    LabeledContent("Observed difference", value: (difference > 0 ? "+" : "") + rideSpeed(difference, unit))
                }
                LabeledContent("Moving GPS time during song", value: rideSeconds(comparison.movingSecondsDuringSong))
                LabeledContent("Moving GPS time elsewhere", value: rideSeconds(comparison.movingSecondsElsewhere))
                Text("Roads and traffic can explain speed differences on the same ride.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("Braking") {
                LabeledContent("Hardest during this song", value: rideAccelerationPeak(duringSong.hardestBraking, of: duringSong))
                LabeledContent("Hardest in rest of the ride", value: rideAccelerationPeak(restOfRide.hardestBraking, of: restOfRide))
                LabeledContent("Hard braking during this song",
                               value: duringSong.readingCount == 0 ? "Unavailable" : rideTimes(duringSong.hardBrakingCount))
            }

            Section {
                LabeledContent("Hardest during this song",
                               value: rideAccelerationPeak(duringSong.hardestAcceleration, of: duringSong))
                LabeledContent("Hardest in rest of the ride",
                               value: rideAccelerationPeak(restOfRide.hardestAcceleration, of: restOfRide))
                LabeledContent("Hard acceleration during this song",
                               value: duringSong.readingCount == 0 ? "Unavailable" : rideTimes(duringSong.hardAccelerationCount))
            } header: {
                Text("Acceleration")
            } footer: {
                Text(rideAccelerationNote)
            }

            Section("Playback windows") {
                ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                    LabeledContent(window.start.formatted(date: .omitted, time: .standard),
                                   value: window.end.formatted(date: .omitted, time: .standard))
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RoadComparisonView: View {
    @Environment(\.distanceUnit) private var unit
    let trackID: UUID
    let rides: [MotorcycleRide]
    let plays: [ListeningPlay]
    let isDemo: Bool
    @State private var comparison: RoadSongComparison?

    var body: some View {
        Group {
            if let comparison, !comparison.rides.isEmpty {
                List {
                    Section("Matched roads") {
                        LabeledContent("Typical speed difference", value: signedRideSpeed(comparison.typicalDifference, unit))
                        LabeledContent("Rides with this song", value: comparison.rides.count.formatted())
                        LabeledContent("Reference rides", value: comparison.referenceRideCount.formatted())
                        LabeledContent("Matched moving GPS time", value: rideSeconds(comparison.matchedSeconds))
                        Text("Nearby GPS traces can overlap on parallel roads. Traffic and conditions can also affect the comparison.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(comparison.rides) { match in
                        Section(match.startedAt.formatted(date: .abbreviated, time: .shortened)) {
                            LabeledContent("During this song", value: rideSpeed(match.songSpeed, unit))
                            LabeledContent("Reference speed", value: rideSpeed(match.referenceSpeed, unit))
                            LabeledContent("Difference", value: signedRideSpeed(match.difference, unit))
                            LabeledContent("Matched GPS time", value: rideSeconds(match.matchedSeconds))
                        }
                    }
                }
            } else if comparison != nil {
                ContentUnavailableView("No matched roads yet", systemImage: "road.lanes", description:
                    Text("Record completed rides over the same stretch in the same direction. Each comparison needs at least 15 seconds of usable overlap."))
            } else {
                ProgressView("Comparing rides…")
            }
        }
        .navigationTitle(isDemo ? "Demo comparison" : "Same-road comparison")
        .navigationBarTitleDisplayMode(.inline)
        .task { await calculate() }
    }

    private func calculate() async {
        guard comparison == nil else { return }
        let trackID = self.trackID
        let rides = self.rides
        let plays = self.plays
        let work = Task.detached(priority: .userInitiated) {
            RoadSongComparison.calculate(trackID: trackID, rides: rides, plays: plays)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { comparison = result }
    }
}
