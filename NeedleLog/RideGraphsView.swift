import MapKit
import SwiftUI

/// Extra graphs for a ride, part of the planned subscription.
struct RideGraphsView: View {
    @Environment(\.distanceUnit) private var unit
    let ride: MotorcycleRide
    let history: LibrarySnapshot
    let isDemo: Bool
    @State private var data: RideGraphData?
    @State private var songMeasure = SongMeasure.speed
    @State private var routeColoring = RouteColoring.speed
    @State private var mapOverlay: RouteMapOverlay?

    private enum SongMeasure: Hashable { case speed, braking }
    private enum RouteColoring: Hashable { case speed, acceleration }

    var body: some View {
        Group {
            if let data {
                List {
                    speedSection(data)
                    timelineSection(data)
                    songsSection(data)
                    routeSection(data)
                    speedBandsSection(data)
                    stopsSection(data)
                    gForceSection(data)
                    corneringSection(data)
                    leanSection(data)
                    // Keep this last section free of a footer. The space every list keeps clear of the mini-player
                    // is placed between the last section and its footer, which would push a footer far below.
                    elevationSection(data)
                }
            } else {
                ProgressView("Drawing graphs…")
            }
        }
        .navigationTitle(isDemo ? "Demo graphs" : "More graphs")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $mapOverlay) { overlay in
            RideMapSheet(ride: ride, title: overlay.title, overlay: overlay)
        }
        // The graphs are worked out in the chosen units, so they're worked out again if those change.
        .task(id: unit) {
            guard data?.unit != unit else { return }
            let ride = self.ride
            let history = self.history
            let unit = self.unit
            data = await Task.detached(priority: .userInitiated) { RideGraphData(ride: ride, history: history, unit: unit) }.value
        }
    }

    /// Opens the route on a map, colored by what the graph above it shows.
    private func mapButton(_ overlay: @escaping () -> RouteMapOverlay) -> some View {
        Button("View on Map", systemImage: "map") { mapOverlay = overlay() }
    }

    private func speedSection(_ data: RideGraphData) -> some View {
        Section {
            if data.speedPoints.isEmpty {
                Text("Not enough GPS speed readings to graph speed on this ride.").foregroundStyle(.secondary)
            } else {
                SpeedSongsChart(data: data)
                mapButton { data.speedMap(title: "Speed and songs", marksSongs: true) }
            }
        } header: {
            Text("Speed and songs")
        } footer: {
            Text("Each shaded band is a song, and the shade changes when the song does. Dots along the bottom mark pauses and skips.")
        }
    }

    private func timelineSection(_ data: RideGraphData) -> some View {
        Section {
            MusicTimelineChart(data: data)
            LabeledContent("Playing", value: playbackTime(data.playingSeconds))
            LabeledContent("Paused", value: playbackTime(data.pausedSeconds))
            LabeledContent("No music", value: playbackTime(data.silentSeconds))
            LabeledContent("Skips", value: rideTimes(data.skipCount))
            LabeledContent("Rewinds", value: rideTimes(data.rewindCount))
            mapButton { data.musicMap() }
        } header: {
            Text("Music timeline")
        } footer: {
            Text("The top row shows when music played, was paused, or was off. Skips and seeks are marked below it.")
        }
    }

    private func songsSection(_ data: RideGraphData) -> some View {
        let bySpeed = songMeasure == .speed
        let bars = data.songs.compactMap { song -> SongComparisonChart.Bar? in
            let value = bySpeed ? song.averageSpeed.map(data.unit.speed) : song.hardestBraking.map { $0 / RideAcceleration.gravity }
            return value.map { SongComparisonChart.Bar(id: song.label, value: $0) }
        }
        .sorted { $0.value > $1.value }
        return Section {
            if data.songs.isEmpty {
                Text("No songs played during this ride.").foregroundStyle(.secondary)
            } else {
                Picker("Compare by", selection: $songMeasure) {
                    Text("Average speed").tag(SongMeasure.speed)
                    Text("Hardest braking").tag(SongMeasure.braking)
                }
                .pickerStyle(.segmented)
                if bars.isEmpty {
                    Text(bySpeed ? "Not enough GPS speed readings while songs played." : "No braking was measured while songs played.")
                        .foregroundStyle(.secondary)
                } else if bySpeed {
                    SongComparisonChart(bars: bars, color: .teal, reference: data.ride.averageMovingSpeed.map(data.unit.speed)) {
                        $0.formatted(.number.precision(.fractionLength(1))) + " " + data.unit.speedSymbol
                    }
                } else {
                    SongComparisonChart(bars: bars, color: .orange, reference: nil) {
                        $0.formatted(.number.precision(.fractionLength(2))) + " g"
                    }
                }
                mapButton { data.songsMap() }
            }
        } header: {
            Text("Songs compared")
        } footer: {
            Text(bySpeed ? "Average moving speed while each song played. The dashed line is the whole ride's average."
                 : "The hardest braking while each song played. " + rideAccelerationNote)
        }
    }

    private func routeSection(_ data: RideGraphData) -> some View {
        Section {
            Picker("Color by", selection: $routeColoring) {
                Text("Speed").tag(RouteColoring.speed)
                Text("Braking and speeding up").tag(RouteColoring.acceleration)
            }
            .pickerStyle(.segmented)
            if routeColoring == .speed {
                RideTrace(points: data.ride.points,
                          legColors: data.legSpeeds.map { $0.map { routeSpeedColor($0 / data.speedScaleTop) } })
                    .frame(height: 220)
                ColorScaleLegend(leading: "0 " + data.unit.speedSymbol, colors: stride(from: 0.0, through: 1, by: 0.25).map(routeSpeedColor),
                                 trailing: rideSpeed(data.speedScaleTop, unit))
            } else {
                RideTrace(points: data.ride.points, legColors: data.legAccelerations.map { $0.map(routeAccelerationColor) })
                    .frame(height: 220)
                ColorScaleLegend(leading: "Braking", colors: [.orange, .orange.opacity(0.2), .teal.opacity(0.2), .teal],
                                 trailing: "Speeding up")
            }
            mapButton {
                routeColoring == .speed ? data.speedMap(title: "Speed", marksSongs: false)
                    : data.gForceMap(title: "Braking and speeding up")
            }
        } header: {
            Text("Route colors")
        } footer: {
            Text(routeColoring == .speed ? "Gray parts of the route have no GPS speed."
                 : "The strongest colors mean 0.3 g or more. Gray parts of the route have no GPS speed.")
        }
    }

    private func speedBandsSection(_ data: RideGraphData) -> some View {
        Section {
            if data.speedBands.allSatisfy({ $0.seconds == 0 }) {
                Text("Not enough GPS speed readings to measure this ride.").foregroundStyle(.secondary)
            } else {
                SpeedBandChart(bands: data.speedBands, unit: data.unit)
                mapButton { data.speedBandMap() }
            }
        } header: {
            Text("Time at each speed")
        } footer: {
            Text("Time between GPS speed readings, grouped by their average. Time without GPS speed isn't counted.")
        }
    }

    private func stopsSection(_ data: RideGraphData) -> some View {
        Section {
            LabeledContent("Stops", value: data.stops.isEmpty ? "None" : data.stops.count.formatted())
            if !data.stops.isEmpty {
                StopsChart(data: data)
                LabeledContent("Time stopped", value: playbackTime(data.stops.reduce(0) { $0 + $1.duration }))
                LabeledContent("Longest stop", value: playbackTime(data.stops.map(\.duration).max() ?? 0))
                mapButton { data.stopsMap() }
            }
        } header: {
            Text("Stops")
        } footer: {
            Text("Stops of 10 seconds or more below about \(unit.speedText(MotorcycleRide.stoppedSpeed, places: 0)), "
                 + "the same cutoff moving time uses.")
        }
    }

    private func gForceSection(_ data: RideGraphData) -> some View {
        Section {
            if data.acceleration.samples.isEmpty {
                Text("Not enough GPS speed readings to graph g-force on this ride.").foregroundStyle(.secondary)
            } else {
                GForceChart(ride: data.ride, samples: data.acceleration.samples)
                mapButton { data.gForceMap(title: "G-force") }
            }
        } header: {
            Text("G-force")
        } footer: {
            Text("Above zero is speeding up and below zero is braking. The dashed lines mark 0.3 g. " + rideAccelerationNote)
        }
    }

    private func corneringSection(_ data: RideGraphData) -> some View {
        let lateral = data.cornering.samples.map(\.lateral)
        return Section {
            if lateral.isEmpty {
                Text("Not enough GPS readings above \(data.corneringSpeedText) to estimate cornering on this ride.")
                    .foregroundStyle(.secondary)
            } else {
                if !data.corneringDots.isEmpty { CorneringChart(dots: data.corneringDots) }
                LabeledContent("Hardest left cornering", value: lateral.filter { $0 < 0 }.min().map(rideAcceleration) ?? "None")
                LabeledContent("Hardest right cornering", value: lateral.filter { $0 > 0 }.max().map(rideAcceleration) ?? "None")
                mapButton { data.corneringMap() }
            }
        } header: {
            Text("Cornering and braking")
        } footer: {
            Text("Each dot is a moment of the ride. Cornering is estimated from how fast the GPS direction of travel "
                 + "turns above \(data.corneringSpeedText), so it's rough and reads lower than the tightest part of a corner.")
        }
    }

    private func leanSection(_ data: RideGraphData) -> some View {
        let corners = data.cornering.corners
        return Section {
            if data.cornering.samples.isEmpty {
                Text("Not enough GPS readings above \(data.corneringSpeedText) to estimate lean on this ride.")
                    .foregroundStyle(.secondary)
            } else if corners.isEmpty {
                Text("No corners leaned \(rideDegrees(RideCornering.cornerLean)) or more.").foregroundStyle(.secondary)
            } else {
                LeanChart(data: data)
                LabeledContent("Corners", value: corners.count.formatted())
                LabeledContent("Deepest left lean",
                               value: corners.map(\.leanAngle).filter { $0 < 0 }.min().map(rideDegrees) ?? "None")
                LabeledContent("Deepest right lean",
                               value: corners.map(\.leanAngle).filter { $0 > 0 }.max().map(rideDegrees) ?? "None")
                mapButton { data.leanMap() }
            }
        } header: {
            Text("Lean angle (estimate)")
        } footer: {
            Text("The lean that balances each corner's estimated cornering, counting corners of "
                 + "\(rideDegrees(RideCornering.cornerLean)) or more. Tire width and how you sit change a real lean by a "
                 + "few degrees, and motion sensors would measure it more closely.")
        }
    }

    private func elevationSection(_ data: RideGraphData) -> some View {
        Section("Elevation") {
            if data.elevation.isEmpty {
                Text("No elevation was saved on this ride. Rides recorded from now on save it.").foregroundStyle(.secondary)
            } else {
                ElevationChart(data: data)
                LabeledContent("Highest", value: rideHeight(data.elevation.map(\.value).max() ?? 0, data.unit))
                LabeledContent("Lowest", value: rideHeight(data.elevation.map(\.value).min() ?? 0, data.unit))
                if let climb = data.climb {
                    LabeledContent("Climbed", value: rideHeight(climb, data.unit))
                }
                mapButton { data.elevationMap() }
                Text("GPS elevation can be off by \(data.gpsHeightError) or more, so the climb counts only rises of about "
                     + "\(data.gpsHeightError) or more.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A value at a moment of the ride, for line charts.
struct RideChartPoint: Identifiable {
    let id: Int
    let minutes: Double
    let value: Double
    /// Points in different runs sit on either side of a gap in GPS and aren't joined.
    let run: Int
}

/// Everything the More graphs page draws, worked out once when the page opens.
struct RideGraphData {
    struct Song: Identifiable {
        let id: UUID
        /// The title, numbered when two songs share it so each gets its own bar.
        let label: String
        let windows: [DateInterval]
        let averageSpeed: Double?
        /// In meters per second squared, as a positive number.
        let hardestBraking: Double?
    }

    /// One stretch of a song playing, in minutes into the ride.
    struct SongSpan: Identifiable {
        let id: Int
        let start: Double
        let end: Double
        /// Flips each time the song changes, so neighboring songs are told apart.
        let shaded: Bool
    }

    struct SpeedBand: Identifiable {
        /// The band's label in mph or km/h, such as 20–40.
        let id: String
        let seconds: TimeInterval
    }

    struct CorneringDot: Identifiable {
        let id: Int
        /// In g; positive turns right.
        let lateral: Double
        /// In g; positive speeds up.
        let longitudinal: Double
    }

    static let speedBandCount = 5
    /// The width of each speed band: 20 mph, or 30 km/h.
    static func speedBandWidth(_ unit: DistanceUnit) -> Int { unit == .miles ? 20 : 30 }
    static let minimumStop: TimeInterval = 10
    /// Charts with more points than this are thinned out to keep them quick to draw.
    static let maximumChartPoints = 1_000

    let ride: MotorcycleRide
    /// The units the figures, labels and map legends are in.
    let unit: DistanceUnit
    let replay: RideReplay
    let durationMinutes: Double
    let speedPoints: [RideChartPoint]
    let songs: [Song]
    let songSpans: [SongSpan]
    let pauses: [DateInterval]
    /// Pauses and skips, marked on the speed graph.
    let songMarkers: [ReplayAction]
    /// Skips and seeks, marked on the music timeline.
    let timelineMarkers: [ReplayAction]
    let playingSeconds: TimeInterval
    let pausedSeconds: TimeInterval
    let silentSeconds: TimeInterval
    let skipCount: Int
    let rewindCount: Int
    /// For each stretch between neighboring GPS fixes.
    let legSpeeds: [Double?]
    let legAccelerations: [Double?]
    /// The top of the speed color scale: the ride's top GPS speed, so the legend shows the same top speed as the ride.
    /// Each stretch averages the speeds at its two ends, so the fastest stretch alone would read a little lower.
    let speedScaleTop: Double
    let speedBands: [SpeedBand]
    let stops: [DateInterval]
    let acceleration: RideAcceleration
    let cornering: RideCornering
    let corneringDots: [CorneringDot]
    /// In meters.
    let elevation: [RideChartPoint]
    /// In meters.
    let climb: Double?

    init(ride: MotorcycleRide, history: LibrarySnapshot, unit: DistanceUnit) {
        self.ride = ride
        self.unit = unit
        let replay = RideReplay(ride: ride, history: history)
        self.replay = replay
        durationMinutes = max(0.1, replay.duration / 60)
        let start = ride.startedAt
        func minutes(_ date: Date) -> Double { date.timeIntervalSince(start) / 60 }

        var speedPoints: [RideChartPoint] = []
        for (run, points) in replay.speedRuns.enumerated() {
            for point in points {
                speedPoints.append(RideChartPoint(id: speedPoints.count, minutes: point.offset / 60, value: unit.speed(point.speed), run: run))
            }
        }
        self.speedPoints = speedPoints

        let acceleration = RideAcceleration(ride: ride)
        self.acceleration = acceleration
        var titles: [String: Int] = [:]
        songs = ride.musicTracks(from: history.plays, through: ride.lastRecordedAt).map { song in
            let title = replay.tracks[song.id]?.title ?? "Unknown track"
            let number = (titles[title] ?? 0) + 1
            titles[title] = number
            let windows = song.windows
            let braking = acceleration.summary { sample in windows.contains { $0.contains(sample.time) } }.hardestBraking
            return Song(id: song.id, label: number > 1 ? "\(title) (\(number))" : title, windows: windows,
                        averageSpeed: ride.compareSpeed(during: windows).averageDuringSong,
                        hardestBraking: braking.map { -$0.acceleration })
        }

        var spans: [SongSpan] = []
        var shaded = false
        var previousSong: UUID?
        let windows = songs.flatMap { song in song.windows.map { (song: song.id, window: $0) } }.sorted { $0.window.start < $1.window.start }
        for (song, window) in windows {
            if let previousSong, previousSong != song { shaded.toggle() }
            previousSong = song
            spans.append(SongSpan(id: spans.count, start: minutes(window.start), end: minutes(window.end), shaded: shaded))
        }
        songSpans = spans

        let pauses = ride.musicPauses(from: history.plays, through: ride.lastRecordedAt)
        self.pauses = pauses
        songMarkers = replay.actions.filter { ["Paused", "Skipped"].contains($0.title) }
        timelineMarkers = replay.actions.filter { ["Skipped", "Rewound", "Sought forward"].contains($0.title) }
        skipCount = timelineMarkers.filter { $0.title == "Skipped" }.count
        rewindCount = timelineMarkers.filter { $0.title == "Rewound" }.count
        playingSeconds = Self.totalSeconds(windows.map(\.window))
        pausedSeconds = Self.totalSeconds(pauses)
        silentSeconds = max(0, replay.duration - playingSeconds - pausedSeconds)

        let points = ride.points
        let legs = points.indices.dropLast()
        legSpeeds = legs.map { ride.speed(afterFix: $0) }
        legAccelerations = legs.map { index in
            let gap = points[index + 1].time.timeIntervalSince(points[index].time)
            return acceleration.acceleration(at: points[index].time.addingTimeInterval(gap / 2))
        }
        speedScaleTop = max(1, ride.topSpeed ?? 0, legSpeeds.compactMap { $0 }.max() ?? 0)

        let bandWidth = Self.speedBandWidth(unit)
        let bandSeconds = ride.secondsAtSpeeds(bandWidth: unit.metersPerSecond(Double(bandWidth)), bandCount: Self.speedBandCount)
        speedBands = bandSeconds.enumerated().map { index, seconds in
            let low = index * bandWidth
            let label = index == Self.speedBandCount - 1 ? "\(low)+" : "\(low)–\(low + bandWidth)"
            return SpeedBand(id: label, seconds: seconds)
        }
        stops = ride.stops(minimumDuration: Self.minimumStop)

        let cornering = RideCornering(ride: ride)
        self.cornering = cornering
        let pairs = cornering.samples.compactMap { sample in
            acceleration.acceleration(at: sample.time).map { (lateral: sample.lateral, longitudinal: $0) }
        }
        let dotStep = max(1, Int((Double(pairs.count) / Double(Self.maximumChartPoints)).rounded(.up)))
        corneringDots = stride(from: 0, to: pairs.count, by: dotStep).map { index in
            CorneringDot(id: index, lateral: pairs[index].lateral / RideAcceleration.gravity,
                         longitudinal: pairs[index].longitudinal / RideAcceleration.gravity)
        }

        var elevation: [RideChartPoint] = []
        let measured = points.filter { $0.altitude != nil }
        let elevationStep = max(1, Int((Double(measured.count) / Double(Self.maximumChartPoints)).rounded(.up)))
        var run = 0
        var previousTime: Date?
        for (index, point) in measured.enumerated() {
            guard let altitude = point.altitude else { continue }
            if let previousTime, point.time.timeIntervalSince(previousTime) > MotorcycleRide.maximumFixGap { run += 1 }
            previousTime = point.time
            // Thin out long rides, but keep the first point after each gap so runs stay apart.
            let startsRun = elevation.last.map { $0.run != run } ?? true
            guard startsRun || index.isMultiple(of: elevationStep) || index == measured.count - 1 else { continue }
            elevation.append(RideChartPoint(id: elevation.count, minutes: minutes(point.time), value: altitude, run: run))
        }
        self.elevation = elevation
        climb = ride.climb()
    }

    func minutes(_ date: Date) -> Double { date.timeIntervalSince(ride.startedAt) / 60 }

    /// The speed cornering is estimated above, such as "11 mph".
    var corneringSpeedText: String { unit.speedText(RideCornering.minimumSpeed, places: 0) }

    /// How far off GPS elevation can be, roughly.
    var gpsHeightError: String { unit == .miles ? "30 feet" : "10 meters" }

    /// The time covered by `intervals`, counting overlaps once.
    private static func totalSeconds(_ intervals: [DateInterval]) -> TimeInterval {
        var total = 0.0
        var reached: Date?
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            let start = max(interval.start, reached ?? interval.start)
            if interval.end > start { total += interval.end.timeIntervalSince(start) }
            reached = max(reached ?? interval.end, interval.end)
        }
        return total
    }
}

/// The maps behind each graph's View on Map: the route colored by what that graph shows.
private extension RideGraphData {
    /// How many steps a color scale on the map has. Neighboring stretches on one step are drawn as one line.
    static let mapScaleSteps = 9
    /// Lean angles at this or deeper get the scale's strongest color.
    static let mapLeanRange = 40.0
    /// Cornering at this or harder gets the scale's strongest color, in meters per second squared.
    static let mapCorneringRange = 0.5 * RideAcceleration.gravity
    static let markedCorners = 15
    /// Colors for telling songs apart. Songs share a color once there are more songs than colors.
    static let songColors: [Color] = [.teal, .orange, .purple, .pink, .blue, .green, .yellow, .red, .mint, .brown]

    /// A step on a scale of `steps`, for `fraction` from 0 to 1.
    static func mapStep(_ fraction: Double, of steps: Int = mapScaleSteps) -> Int {
        Int((min(max(fraction, 0), 1) * Double(steps - 1)).rounded())
    }

    static func scaleColors(_ color: (Double) -> Color, steps: Int = mapScaleSteps) -> [Color] {
        (0..<steps).map { color(Double($0) / Double(steps - 1)) }
    }

    /// The middle of each stretch between neighboring fixes.
    var legMiddles: [Date] {
        let points = ride.points
        return points.indices.dropLast().map { index in
            points[index].time.addingTimeInterval(points[index + 1].time.timeIntervalSince(points[index].time) / 2)
        }
    }

    /// A cornering value for the stretch after each fix, from the estimate at that fix; nil below 11 mph.
    func legCornering(_ value: (RideCorneringSample) -> Double) -> [Double?] {
        let byTime = Dictionary(cornering.samples.map { ($0.time, value($0)) }, uniquingKeysWith: { first, _ in first })
        return ride.points.dropLast().map { byTime[$0.time] }
    }

    func marker(_ title: String, _ systemImage: String, _ color: Color, at date: Date) -> RouteMapMarker? {
        ride.pointIndex(nearest: date).map { RouteMapMarker(title: title, systemImage: systemImage, color: color, point: ride.points[$0]) }
    }

    /// A marker where each song first started during the ride.
    func songStarts(color: (Int) -> Color) -> [RouteMapMarker] {
        songs.enumerated().compactMap { index, song in
            song.windows.map(\.start).min().flatMap { marker(song.label, "music.note", color(index), at: $0) }
        }
    }

    func speedMap(title: String, marksSongs: Bool) -> RouteMapOverlay {
        let markers = marksSongs ? songStarts { _ in .indigo } : []
        return RouteMapOverlay(title: title,
                               legLevels: legSpeeds.map { $0.map { Self.mapStep($0 / speedScaleTop) } },
                               colors: Self.scaleColors(routeSpeedColor),
                               legend: .scale(leading: "0 " + unit.speedSymbol, trailing: rideSpeed(speedScaleTop, unit)),
                               markers: markers,
                               note: (markers.isEmpty ? "" : "Markers show where each song started. ")
                                   + "Gray parts of the route have no GPS speed.")
    }

    func musicMap() -> RouteMapOverlay {
        let playing = songs.flatMap(\.windows)
        let levels = legMiddles.map { time -> Int? in
            if playing.contains(where: { $0.contains(time) }) { return 0 }
            return pauses.contains { $0.contains(time) } ? 1 : nil
        }
        let icons = ["Skipped": "forward.end.fill", "Rewound": "backward.fill", "Sought forward": "forward.fill"]
        let markers = timelineMarkers.compactMap { action in
            marker(action.title, icons[action.title] ?? "music.note", musicColor(action.title),
                   at: ride.startedAt.addingTimeInterval(action.offset))
        }
        return RouteMapOverlay(title: "Music timeline", legLevels: levels,
                               colors: [musicColor("Playing"), musicColor("Paused")],
                               legend: .keys([RouteMapKey(name: "Playing", color: musicColor("Playing")),
                                              RouteMapKey(name: "Paused", color: musicColor("Paused")),
                                              RouteMapKey(name: "No music", color: RouteMapOverlay.noValueColor)]),
                               markers: markers,
                               note: markers.isEmpty ? nil : "Markers show skips and seeks.")
    }

    func songsMap() -> RouteMapOverlay {
        let colors = Self.songColors
        let levels = legMiddles.map { time in
            songs.firstIndex { $0.windows.contains { $0.contains(time) } }.map { $0 % colors.count }
        }
        return RouteMapOverlay(title: "Songs compared", legLevels: levels, colors: colors,
                               markers: songStarts { colors[$0 % colors.count] },
                               note: "Each color is a song, marked where it started. Gray parts had no music playing.")
    }

    func speedBandMap() -> RouteMapOverlay {
        let count = Self.speedBandCount
        let bandWidth = unit.metersPerSecond(Double(Self.speedBandWidth(unit)))
        let colors = Self.scaleColors(routeSpeedColor, steps: count)
        return RouteMapOverlay(title: "Time at each speed",
                               legLevels: legSpeeds.map { $0.map { min(count - 1, Int($0 / bandWidth)) } },
                               colors: colors,
                               legend: .keys(speedBands.enumerated().map { RouteMapKey(name: "\($1.id) \(unit.speedSymbol)", color: colors[$0]) }))
    }

    func stopsMap() -> RouteMapOverlay {
        RouteMapOverlay(title: "Stops", legLevels: Array(repeating: 0, count: legSpeeds.count), colors: [.teal],
                        markers: stops.compactMap { marker(playbackTime($0.duration), "pause.fill", .red, at: $0.start) },
                        note: "Each marker is a stop of 10 seconds or more, with how long it lasted.")
    }

    func gForceMap(title: String) -> RouteMapOverlay {
        let half = Self.mapScaleSteps / 2
        let levels = legAccelerations.map { value in
            value.map { half + Int((min(max($0 / RideAcceleration.hardThreshold, -1), 1) * Double(half)).rounded()) }
        }
        let summary = acceleration.summary()
        let markers = [
            summary.hardestBraking.flatMap {
                marker("Hardest braking, " + rideAcceleration($0.acceleration), "arrow.down", .orange, at: $0.time)
            },
            summary.hardestAcceleration.flatMap {
                marker("Hardest speeding up, " + rideAcceleration($0.acceleration), "arrow.up", .teal, at: $0.time)
            },
        ].compactMap { $0 }
        return RouteMapOverlay(title: title, legLevels: levels,
                               colors: (0..<Self.mapScaleSteps).map {
                                   routeAccelerationColor(Double($0 - half) / Double(half) * RideAcceleration.hardThreshold)
                               },
                               legend: .scale(leading: "Braking", trailing: "Speeding up"),
                               markers: markers,
                               note: "The strongest colors mean 0.3 g or more. Gray parts of the route have no GPS speed.")
    }

    func corneringMap() -> RouteMapOverlay {
        let samples = cornering.samples
        let markers = [
            samples.filter { $0.lateral < 0 }.min { $0.lateral < $1.lateral }.flatMap {
                marker("Hardest left, " + rideAcceleration($0.lateral), "arrow.turn.up.left", .purple, at: $0.time)
            },
            samples.filter { $0.lateral > 0 }.max { $0.lateral < $1.lateral }.flatMap {
                marker("Hardest right, " + rideAcceleration($0.lateral), "arrow.turn.up.right", .purple, at: $0.time)
            },
        ].compactMap { $0 }
        return RouteMapOverlay(title: "Cornering and braking",
                               legLevels: legCornering(\.lateral).map { $0.map { Self.mapStep(abs($0) / Self.mapCorneringRange) } },
                               colors: Self.scaleColors(routeCorneringColor),
                               legend: .scale(leading: "0 g", trailing: rideAcceleration(Self.mapCorneringRange) + "+"),
                               markers: markers,
                               note: "Cornering is estimated above \(corneringSpeedText), so slower parts of the route are gray. "
                                   + "Braking is on the G-force map.")
    }

    func leanMap() -> RouteMapOverlay {
        let corners = cornering.corners
        let deepest = corners.sorted { abs($0.leanAngle) > abs($1.leanAngle) }.prefix(Self.markedCorners)
        let markers = deepest.compactMap { corner in
            corner.lateral < 0
                ? marker(rideDegrees(corner.leanAngle) + " left", "arrow.turn.up.left", .purple, at: corner.time)
                : marker(rideDegrees(corner.leanAngle) + " right", "arrow.turn.up.right", .purple, at: corner.time)
        }
        return RouteMapOverlay(title: "Lean angle (estimate)",
                               legLevels: legCornering(\.leanAngle).map { $0.map { Self.mapStep(abs($0) / Self.mapLeanRange) } },
                               colors: Self.scaleColors(routeCorneringColor),
                               legend: .scale(leading: "0°", trailing: rideDegrees(Self.mapLeanRange) + "+"),
                               markers: markers,
                               note: corners.count > Self.markedCorners ? "The \(Self.markedCorners) deepest corners are marked." : nil)
    }

    func elevationMap() -> RouteMapOverlay {
        let points = ride.points
        let measured = points.filter { $0.altitude != nil }
        let highest = measured.max { ($0.altitude ?? 0) < ($1.altitude ?? 0) }
        let lowest = measured.min { ($0.altitude ?? 0) < ($1.altitude ?? 0) }
        let bottom = lowest?.altitude ?? 0
        let range = max(1, (highest?.altitude ?? 0) - bottom)
        let levels = points.indices.dropLast().map { index -> Int? in
            guard let start = points[index].altitude, let end = points[index + 1].altitude else { return nil }
            return Self.mapStep(((start + end) / 2 - bottom) / range)
        }
        let markers = [
            highest.map { RouteMapMarker(title: "Highest, " + rideHeight($0.altitude ?? 0, unit),
                                         systemImage: "arrow.up.to.line", color: .brown, point: $0) },
            lowest.map { RouteMapMarker(title: "Lowest, " + rideHeight($0.altitude ?? 0, unit),
                                        systemImage: "arrow.down.to.line", color: .green, point: $0) },
        ].compactMap { $0 }
        return RouteMapOverlay(title: "Elevation", legLevels: levels, colors: Self.scaleColors(routeElevationColor),
                               legend: .scale(leading: rideHeight(bottom, unit), trailing: rideHeight(bottom + range, unit)),
                               markers: markers,
                               note: "GPS elevation can be off by \(gpsHeightError) or more.")
    }
}
