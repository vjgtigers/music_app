import Charts
import SwiftUI
import UIKit

/// More ride graphs are meant to come with a subscription, which doesn't exist yet. Until it does, a testing
/// setting stands in for having it.
enum MoreRideGraphs {
    static let unlockedKey = "moreRideGraphsUnlocked"
}

struct RidesView: View {
    @ObservedObject var recorder: RideRecorder
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController

    var body: some View {
        NavigationStack {
            List {
                Section("Ride recording") {
                    if let ride = recorder.activeRide {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            LabeledContent("Elapsed time", value: playbackTime(ride.elapsed(through: context.date)))
                        }
                        LabeledContent("Distance", value: rideDistance(ride.distance))
                        if ride.points.isEmpty { Text("Waiting for GPS…").foregroundStyle(.secondary) }
                        Button("Finish Ride", role: .destructive) {
                            recorder.finish()
                            player.checkpoint()
                        }
                    } else if recorder.isStarting {
                        ProgressView("Waiting for location permission…")
                        Button("Cancel") { recorder.cancelStart() }
                    } else {
                        Button("Start Ride", systemImage: "location.fill") { recorder.start() }
                        Text("Recording continues with the screen locked until you finish the ride.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let issue = recorder.locationIssue {
                        Text(issue).foregroundStyle(.secondary)
                        if recorder.activeRide == nil, let settings = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: settings)
                        }
                    }
                    if let issue = recorder.storageIssue {
                        Text(issue).foregroundStyle(.orange)
                    }
                }

                Section("Ride history") {
                    if recorder.rides.isEmpty {
                        Text("Saved rides will appear here.").foregroundStyle(.secondary)
                    }
                    ForEach(recorder.rides) { ride in
                        NavigationLink {
                            RideDetailView(ride: ride, rides: recorder.rides, history: library.snapshot)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ride.startedAt.formatted(date: .abbreviated, time: .shortened))
                                Text("\(rideDistance(ride.distance)) · \(playbackTime(ride.elapsed(through: ride.lastRecordedAt)))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                if ride.endedAt == nil { Text("Incomplete").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }

                Section("Sample data") {
                    NavigationLink {
                        let demo = RideDemo.sample
                        if let ride = demo.rides.first {
                            RideDetailView(ride: ride, rides: demo.rides, history: demo.history, isDemo: true)
                        }
                    } label: {
                        Label("Explore a demo ride", systemImage: "map")
                    }
                }
            }
            .navigationTitle("Rides")
            .popsToRoot()
        }
    }
}

private struct RideDetailView: View {
    let ride: MotorcycleRide
    let rides: [MotorcycleRide]
    let history: LibrarySnapshot
    var isDemo = false
    @AppStorage(MoreRideGraphs.unlockedKey) private var moreGraphsUnlocked = false
    @State private var showsSubscribePrompt = false

    var body: some View {
        let music = ride.musicTracks(from: history.plays, through: ride.lastRecordedAt)
        let tracks = Dictionary(uniqueKeysWithValues: history.tracks.map { ($0.id, $0) })
        let acceleration = RideAcceleration(ride: ride).summary()
        List {
            Section {
                NavigationLink {
                    RideReplayView(timeline: RideReplay(ride: ride, history: history), isDemo: isDemo)
                } label: {
                    Label("Replay ride", systemImage: "play.circle")
                }
            }
            if ride.points.count > 1 {
                Section("Route") {
                    RideTrace(points: ride.points).frame(height: 180)
                    if moreGraphsUnlocked {
                        NavigationLink {
                            RideGraphsView(ride: ride, isDemo: isDemo)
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
                LabeledContent("Distance", value: rideDistance(ride.distance))
                LabeledContent("Elapsed time", value: playbackTime(ride.elapsed(through: ride.lastRecordedAt)))
                LabeledContent("Moving time", value: playbackTime(ride.movingTime))
                LabeledContent("Average moving speed", value: rideSpeed(ride.averageMovingSpeed))
                LabeledContent("Top GPS speed", value: rideSpeed(ride.topSpeed))
                LabeledContent("GPS fixes", value: ride.points.count.formatted())
                if ride.endedAt == nil { Text("Incomplete · through last GPS fix").foregroundStyle(.secondary) }
            }
            Section {
                if acceleration.readingCount == 0 {
                    Text("Not enough GPS speed readings to measure acceleration on this ride.")
                        .foregroundStyle(.secondary)
                } else {
                    accelerationPeak("Hardest braking", acceleration.hardestBraking)
                    accelerationPeak("Hardest acceleration", acceleration.hardestAcceleration)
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
        .navigationTitle(isDemo ? "Demo ride" : ride.startedAt.formatted(date: .abbreviated, time: .omitted))
        .navigationBarTitleDisplayMode(.inline)
        // A placeholder until there's a real subscription to offer.
        .alert("Subscribe to Unlock", isPresented: $showsSubscribePrompt) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("More graphs, like g-force through the ride, come with a Needle Log subscription.")
        }
    }

    /// A hardest value, with when it happened so it can be found in the replay.
    private func accelerationPeak(_ title: String, _ sample: RideAccelerationSample?) -> some View {
        LabeledContent {
            Text(sample.map { rideAcceleration($0.acceleration) } ?? "None")
        } label: {
            Text(title)
            if let sample {
                Text("\(playbackTime(sample.time.timeIntervalSince(ride.startedAt))) into the ride")
            }
        }
    }
}

/// Extra graphs for a ride, part of the planned subscription.
private struct RideGraphsView: View {
    let ride: MotorcycleRide
    let isDemo: Bool

    var body: some View {
        let acceleration = RideAcceleration(ride: ride)
        List {
            Section("G-force") {
                if acceleration.samples.isEmpty {
                    Text("Not enough GPS speed readings to graph g-force on this ride.")
                        .foregroundStyle(.secondary)
                } else {
                    GForceChart(ride: ride, samples: acceleration.samples)
                }
            }

            // A row in its own section instead of a footer. The space every list keeps clear of the mini-player is
            // placed between the last section and its footer, which pushed a footer far below the graph.
            // A spacing of 0 keeps this note right under the graph.
            Section {
                Text("Above zero is speeding up and below zero is braking. The dashed lines mark 0.3 g. " + rideAccelerationNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            .listSectionSpacing(0)
        }
        .navigationTitle(isDemo ? "Demo graphs" : "More graphs")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Acceleration and braking through a ride, in g, filled teal above zero and orange below.
private struct GForceChart: View {
    private struct Point: Identifiable {
        let id: Int
        let minutes: Double
        let g: Double
        /// Points in different stretches sit on either side of a GPS gap and aren't joined.
        let stretch: Int
    }

    private let points: [Point]
    private let limit: Double
    private let summary: String

    init(ride: MotorcycleRide, samples: [RideAccelerationSample]) {
        points = Self.chartPoints(ride: ride, samples: samples)
        let peak = points.map { abs($0.g) }.max() ?? 0
        limit = max(0.5, (peak * 10).rounded(.up) / 10)
        let braking = samples.map(\.acceleration).filter { $0 < 0 }.min()
        let speedingUp = samples.map(\.acceleration).filter { $0 > 0 }.max()
        summary = "Hardest braking \(braking.map(rideAcceleration) ?? "none"), "
            + "hardest acceleration \(speedingUp.map(rideAcceleration) ?? "none")"
    }

    var body: some View {
        let hard = RideAcceleration.hardThreshold / RideAcceleration.gravity
        Chart {
            ForEach(points) { point in
                AreaMark(x: .value("Minutes", point.minutes), yStart: .value("g", 0.0),
                         yEnd: .value("g", max(point.g, 0)), series: .value("Stretch", "up \(point.stretch)"))
                    .foregroundStyle(Color.teal.opacity(0.75))
                AreaMark(x: .value("Minutes", point.minutes), yStart: .value("g", 0.0),
                         yEnd: .value("g", min(point.g, 0)), series: .value("Stretch", "down \(point.stretch)"))
                    .foregroundStyle(Color.orange.opacity(0.75))
            }
            RuleMark(y: .value("g", 0.0))
                .foregroundStyle(Color.secondary)
            RuleMark(y: .value("g", hard))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.secondary)
            RuleMark(y: .value("g", -hard))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.secondary)
        }
        .chartYScale(domain: -limit...limit)
        .chartXAxisLabel("Minutes into the ride")
        .chartYAxisLabel("g")
        .frame(height: 220)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("G-force through the ride")
        .accessibilityValue(summary)
    }

    /// Long rides have thousands of values, so each small group keeps only its strongest one, which keeps the peaks.
    private static func chartPoints(ride: MotorcycleRide, samples: [RideAccelerationSample]) -> [Point] {
        let groupSize = max(1, Int((Double(samples.count) / 800).rounded(.up)))
        var points: [Point] = []
        var group: [RideAccelerationSample] = []
        var stretch = 0

        func addStrongest() {
            guard let strongest = group.max(by: { abs($0.acceleration) < abs($1.acceleration) }) else { return }
            points.append(Point(id: points.count, minutes: strongest.time.timeIntervalSince(ride.startedAt) / 60,
                                g: strongest.acceleration / RideAcceleration.gravity, stretch: stretch))
            group = []
        }

        for (index, sample) in samples.enumerated() {
            // A value that doesn't overlap the one before it comes after a GPS gap, so the graph breaks there.
            if index > 0, sample.interval.start > samples[index - 1].interval.end {
                addStrongest()
                stretch += 1
            }
            group.append(sample)
            if group.count == groupSize { addStrongest() }
        }
        addStrongest()
        return points
    }
}

private struct RideSongView: View {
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
                LabeledContent("During this song", value: rideSpeed(comparison.averageDuringSong))
                LabeledContent("Rest of the ride", value: rideSpeed(comparison.averageElsewhere))
                if let songSpeed = comparison.averageDuringSong, let otherSpeed = comparison.averageElsewhere {
                    let difference = songSpeed - otherSpeed
                    LabeledContent("Observed difference", value: (difference > 0 ? "+" : "") + rideSpeed(difference))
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
                        LabeledContent("Typical speed difference", value: signedRideSpeed(comparison.typicalDifference))
                        LabeledContent("Rides with this song", value: comparison.rides.count.formatted())
                        LabeledContent("Reference rides", value: comparison.referenceRideCount.formatted())
                        LabeledContent("Matched moving GPS time", value: rideSeconds(comparison.matchedSeconds))
                        Text("Nearby GPS traces can overlap on parallel roads. Traffic and conditions can also affect the comparison.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(comparison.rides) { match in
                        Section(match.startedAt.formatted(date: .abbreviated, time: .shortened)) {
                            LabeledContent("During this song", value: rideSpeed(match.songSpeed))
                            LabeledContent("Reference speed", value: rideSpeed(match.referenceSpeed))
                            LabeledContent("Difference", value: signedRideSpeed(match.difference))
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

private struct RideTrace: View {
    let points: [RidePoint]
    var highlights: [RideRouteSection] = []
    var marker: ReplayRoutePosition? = nil

    var body: some View {
        Canvas { context, size in
            guard let first = points.first, size.width > 24, size.height > 24 else { return }
            let longitudeScale = cos(first.latitude * .pi / 180)
            let plotted = points.map { point -> CGPoint in
                var longitude = point.longitude - first.longitude
                if longitude > 180 { longitude -= 360 }
                if longitude < -180 { longitude += 360 }
                return CGPoint(x: longitude * longitudeScale, y: first.latitude - point.latitude)
            }
            let x = plotted.map(\.x)
            let y = plotted.map(\.y)
            let minX = x.min() ?? 0, maxX = x.max() ?? 0
            let minY = y.min() ?? 0, maxY = y.max() ?? 0
            let scale = min((size.width - 24) / max(maxX - minX, 0.000001), (size.height - 24) / max(maxY - minY, 0.000001))
            let screenPoints = plotted.map { point in
                CGPoint(x: size.width / 2 + (point.x - (minX + maxX) / 2) * scale,
                        y: size.height / 2 + (point.y - (minY + maxY) / 2) * scale)
            }
            var path = Path()
            for (index, screen) in screenPoints.enumerated() {
                if index == 0 || points[index].time.timeIntervalSince(points[index - 1].time) > MotorcycleRide.maximumFixGap {
                    path.move(to: screen)
                } else {
                    path.addLine(to: screen)
                }
            }
            let style = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
            context.stroke(path, with: .color(highlights.isEmpty ? .teal : .gray.opacity(0.4)), style: style)
            var highlighted = Path()
            for leg in highlights {
                let start = screenPoints[leg.pointIndex]
                let end = screenPoints[leg.pointIndex + 1]
                highlighted.move(to: pointBetween(start, end, fraction: leg.startFraction))
                highlighted.addLine(to: pointBetween(start, end, fraction: leg.endFraction))
            }
            context.stroke(highlighted, with: .color(.teal), style: style)
            if let marker, screenPoints.indices.contains(marker.pointIndex) {
                let start = screenPoints[marker.pointIndex]
                let point: CGPoint
                if marker.fraction > 0, screenPoints.indices.contains(marker.pointIndex + 1) {
                    point = pointBetween(start, screenPoints[marker.pointIndex + 1], fraction: marker.fraction)
                } else {
                    point = start
                }
                let dot = Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
                context.fill(dot, with: .color(.orange))
                context.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
        }
        .accessibilityLabel(highlights.isEmpty ? "Recorded route outline" : "Route sections highlighted during playback")
    }

    private func pointBetween(_ start: CGPoint, _ end: CGPoint, fraction: Double) -> CGPoint {
        let fraction = CGFloat(fraction)
        return CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
    }
}

private struct RideReplayView: View {
    let timeline: RideReplay
    let isDemo: Bool
    @State private var offset = 0.0

    var body: some View {
        let location = timeline.location(at: offset)
        let song = timeline.song(at: offset)
        ScrollViewReader { scroll in
            List {
                Section("Timeline") {
                    if !timeline.speedRuns.isEmpty {
                        ReplaySpeedChart(runs: timeline.speedRuns, duration: timeline.duration, offset: offset)
                    }
                    Slider(value: $offset, in: 0...max(0.001, timeline.duration))
                        .disabled(timeline.duration <= 0)
                        .accessibilityLabel("Time into the ride")
                        .accessibilityValue(playbackTime(offset))
                    LabeledContent("Time into ride", value: playbackTime(offset) + " / " + playbackTime(timeline.duration))
                    LabeledContent("GPS speed", value: rideSpeed(location?.speed))
                    LabeledContent("Acceleration", value: replayAcceleration(timeline.acceleration(at: offset)))
                    if let song {
                        LabeledContent("Playing", value: timeline.tracks[song.trackID]?.title ?? "Unknown track")
                        LabeledContent("Position in song", value: playbackTime(song.position))
                    } else {
                        LabeledContent("Playing", value: "No recorded playback")
                    }
                }
                .id("timeline")

                if !timeline.ride.points.isEmpty {
                    Section("Route") {
                        RideTrace(points: timeline.ride.points, marker: location).frame(height: 160)
                        if location == nil { Text("No GPS position at this time.").foregroundStyle(.secondary) }
                    }
                }
                if !timeline.actions.isEmpty {
                    Section("Playback events") {
                        ForEach(timeline.actions) { action in
                            Button {
                                offset = action.offset
                                withAnimation { scroll.scrollTo("timeline", anchor: .top) }
                            } label: {
                                let track = timeline.tracks[action.trackID]
                                let distance = action.seekDistance.map { " · " + rideSeconds($0) } ?? ""
                                SongListLabel(key: track.map { TrackArtworkKey(track: $0) },
                                              title: action.title + distance,
                                              detail: playbackTime(action.offset) + " · " + (track?.title ?? "Unknown track"))
                            }
                            .listRowInsets(SongListLabel.rowInsets)
                        }
                    }
                }
            }
        }
        .navigationTitle(isDemo ? "Demo replay" : "Ride Replay")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReplaySpeedChart: View {
    let runs: [[ReplaySpeedPoint]]
    let duration: TimeInterval
    let offset: TimeInterval

    var body: some View {
        let peak = runs.joined().map(\.speed).max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            Text("GPS speed · up to \(rideSpeed(peak))").font(.caption).foregroundStyle(.secondary)
            Canvas { context, size in
                let maxTime = max(0.001, duration)
                let maxSpeed = max(1, peak)
                var path = Path()
                for run in runs {
                    for (index, sample) in run.enumerated() {
                        let point = CGPoint(x: sample.offset / maxTime * size.width,
                                            y: size.height - sample.speed / maxSpeed * (size.height - 4) - 2)
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                context.stroke(path, with: .color(.teal), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                var cursor = Path()
                let x = offset / maxTime * size.width
                cursor.move(to: CGPoint(x: x, y: 0))
                cursor.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(cursor, with: .color(.orange), lineWidth: 2)
            }
            .frame(height: 110)
            .accessibilityHidden(true)
        }
    }
}

private func rideSeconds(_ seconds: TimeInterval) -> String {
    seconds >= 60 ? playbackTime(seconds) : seconds.formatted(.number.precision(.fractionLength(1))) + " s"
}

private func rideDistance(_ meters: Double) -> String {
    (meters / 1_609.344).formatted(.number.precision(.fractionLength(2))) + " mi"
}

private func rideSpeed(_ metersPerSecond: Double?) -> String {
    guard let metersPerSecond else { return "Unavailable" }
    return (metersPerSecond * 3_600 / 1_609.344).formatted(.number.precision(.fractionLength(1))) + " mph"
}

private let rideAccelerationNote = "Worked out from GPS speed changes over about 3 seconds, so short, sharp stops read "
    + "lower than they felt. Hard means 0.3 g or more."

/// Acceleration or braking as a positive number of g.
private func rideAcceleration(_ metersPerSecondSquared: Double) -> String {
    (abs(metersPerSecondSquared) / RideAcceleration.gravity).formatted(.number.precision(.fractionLength(2))) + " g"
}

/// A hardest value from `summary`, telling no GPS speed data apart from none of that kind.
private func rideAccelerationPeak(_ sample: RideAccelerationSample?, of summary: RideAccelerationSummary) -> String {
    guard summary.readingCount > 0 else { return "Unavailable" }
    return sample.map { rideAcceleration($0.acceleration) } ?? "None"
}

private func replayAcceleration(_ metersPerSecondSquared: Double?) -> String {
    guard let metersPerSecondSquared else { return "Unavailable" }
    if abs(metersPerSecondSquared) < 0.02 * RideAcceleration.gravity { return "Steady" }
    return (metersPerSecondSquared < 0 ? "Braking " : "Speeding up ") + rideAcceleration(metersPerSecondSquared)
}

private func rideTimes(_ count: Int) -> String {
    switch count {
    case 0: "None"
    case 1: "Once"
    default: "\(count.formatted()) times"
    }
}

private func signedRideSpeed(_ speed: Double?) -> String {
    guard let speed else { return "Unavailable" }
    return (speed > 0 ? "+" : "") + rideSpeed(speed)
}
