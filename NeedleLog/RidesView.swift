import Charts
import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// More ride graphs are meant to come with a subscription, which doesn't exist yet. Until it does, a testing
/// setting stands in for having it.
enum MoreRideGraphs {
    static let unlockedKey = "moreRideGraphsUnlocked"
}

struct RidesView: View {
    @ObservedObject var recorder: RideRecorder
    @ObservedObject var library: MusicLibrary
    let player: PlaybackController
    @State private var rideToDelete: MotorcycleRide?
    @State private var confirmsFinish = false
    @State private var showsRideControls = false
    @State private var shownRideControlsRequests = 0
    @State private var rideSearch = ""
    @AppStorage(RideRecorder.keepsScreenOnKey) private var keepsScreenOn = false
    @AppStorage(PlaybackController.announcesSongsKey) private var announcesSongs = false
    @AppStorage(RideRecorder.opensRideControlsKey) private var opensRideControlsOnStart = false
    @AppStorage(RideRecorder.startsMusicKey) private var startsMusic = false
    @AppStorage(RideRecorder.pausesMusicKey) private var pausesMusic = false
    @AppStorage(RideRecorder.announcedMilesKey) private var announcedMiles = 0

    var body: some View {
        NavigationStack {
            List {
                Section("Ride recording") {
                    if let ride = recorder.activeRide {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            LabeledContent {
                                Text(playbackTime(ride.elapsed(through: context.date)))
                            } label: {
                                Text("Elapsed time")
                                // Location arrives about once a second, so a long silence means the GPS signal is weak
                                // or lost, and that stretch of the route won't be recorded.
                                if let last = ride.points.last,
                                   context.date.timeIntervalSince(last.time) > MotorcycleRide.maximumSpeedGap {
                                    Text("No GPS fix for \(playbackTime(context.date.timeIntervalSince(last.time)))")
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        LabeledContent("Distance", value: rideDistance(ride.distance))
                        LabeledContent("Moving time", value: playbackTime(ride.movingTime))
                        if ride.points.isEmpty {
                            Text("Waiting for GPS…").foregroundStyle(.secondary)
                        } else {
                            LabeledContent("Current GPS speed", value: rideSpeed(ride.points.last?.usableSpeed))
                            LabeledContent("Top GPS speed", value: rideSpeed(ride.topSpeed))
                        }
                        Button("Finish Ride", role: .destructive) { confirmsFinish = true }
                            .confirmationDialog("Finish this ride?", isPresented: $confirmsFinish, titleVisibility: .visible) {
                                Button("Finish Ride", role: .destructive) {
                                    recorder.finish()
                                }
                                Button("Keep Recording", role: .cancel) {}
                            } message: {
                                Text("Recording stops and the ride is saved. A finished ride can’t be continued.")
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
                    Button("Ride Controls", systemImage: "hand.tap") { showsRideControls = true }
                    NavigationLink {
                        recordingOptions
                    } label: {
                        Label("Recording Options", systemImage: "slider.horizontal.3")
                    }
                }

                Section("Ride history") {
                    if recorder.rides.isEmpty {
                        Text("Saved rides will appear here.").foregroundStyle(.secondary)
                    } else {
                        NavigationLink {
                            RideTotalsView(rides: recorder.rides, history: library.snapshot, play: playSongs)
                        } label: {
                            Label("Totals across rides", systemImage: "chart.bar")
                        }
                        // One GPX file per ride, for mapping apps or a copy kept off the phone.
                        let routes = recorder.rides.filter { !$0.points.isEmpty }.map(RideGPXFile.init)
                        if !routes.isEmpty {
                            ShareLink(items: routes) { file in
                                SharePreview(file.ride.name ?? "Ride route (GPX)", image: Image(systemName: "map"))
                            } label: {
                                Label("Export all routes (GPX)", systemImage: "square.and.arrow.up.on.square")
                            }
                        }
                        ShareLink(item: RideSummaryCSVFile(rides: recorder.rides),
                                  preview: SharePreview("Ride summaries (CSV)", image: Image(systemName: "tablecells"))) {
                            Label("Export ride summaries (CSV)", systemImage: "tablecells")
                        }
                    }
                }

                // Searching matches a ride's name or the date it's listed under.
                let shownRides = rideSearch.isEmpty ? recorder.rides : recorder.rides.filter { ride in
                    [ride.name, ride.startedAt.formatted(date: .abbreviated, time: .shortened),
                     ride.startedAt.formatted(.dateTime.month(.wide).year())]
                        .compactMap { $0 }
                        .contains { $0.localizedStandardContains(rideSearch) }
                }
                if !rideSearch.isEmpty && shownRides.isEmpty {
                    Text("No rides match “\(rideSearch)”.").foregroundStyle(.secondary)
                }
                ForEach(RideMonth.grouping(shownRides)) { month in
                    Section {
                        ForEach(month.rides) { ride in
                            rideRow(ride)
                        }
                    } header: {
                        HStack {
                            Text(month.title)
                            Spacer()
                            Text(rideDistance(month.distance))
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
            .searchable(text: $rideSearch, prompt: "Ride names or dates")
            .popsToRoot()
            .fullScreenCover(isPresented: $showsRideControls) {
                RideControlsView(player: player, recorder: recorder, library: library)
            }
            // Also checked when the screen first appears, for a ride started before it existed.
            .onChange(of: recorder.opensRideControls, initial: true) { _, opens in
                guard opens else { return }
                recorder.opensRideControls = false
                if recorder.activeRide != nil { showsRideControls = true }
            }
            // The Open Ride Controls shortcut, also checked when the screen first appears in case it launched the app.
            .onChange(of: recorder.rideControlsRequests, initial: true) { _, requests in
                guard requests > shownRideControlsRequests else { return }
                shownRideControlsRequests = requests
                showsRideControls = true
            }
            // A tap you can feel when recording starts and stops.
            .sensoryFeedback(trigger: recorder.activeRide?.id) { old, new in
                switch (old, new) {
                case (nil, _?): .start
                case (_?, nil): .stop
                default: nil
                }
            }
            .confirmationDialog(
                "Delete this ride?",
                isPresented: Binding(get: { rideToDelete != nil }, set: { if !$0 { rideToDelete = nil } }),
                titleVisibility: .visible,
                presenting: rideToDelete
            ) { ride in
                Button("Delete Ride", role: .destructive) { recorder.delete(ride) }
                Button("Cancel", role: .cancel) {}
            } message: { ride in
                Text("The route and statistics from \(ride.startedAt.formatted(date: .abbreviated, time: .shortened)) "
                     + "will be deleted. Your songs and listening history stay. This can’t be undone.")
            }
        }
    }

    /// What happens while a ride records, kept off the main Rides page so saved rides stay near the top.
    private var recordingOptions: some View {
        Form {
            Section("While riding") {
                Toggle(isOn: $opensRideControlsOnStart) {
                    Text("Open Ride Controls When Recording Starts")
                    Text("Large buttons for gloves, ready as soon as the ride begins.")
                }
                Toggle(isOn: $keepsScreenOn) {
                    Text("Keep Screen On While Recording")
                    Text("For a phone mounted on the bike. Uses more battery.")
                }
                .onChange(of: keepsScreenOn) { _, _ in recorder.updateScreenLock() }
            }
            Section("Music and voice") {
                Toggle(isOn: $startsMusic) {
                    Text("Play Music When Recording Starts")
                    Text("Carries on with what was paused, or shuffles your library.")
                }
                Toggle(isOn: $pausesMusic) {
                    Text("Pause Music When Recording Finishes")
                    Text("Pauses once the ride is saved, however it finished.")
                }
                Toggle(isOn: $announcesSongs) {
                    Text("Announce Songs While Recording")
                    Text("Reads out each new song’s title and artist, with the music lowered for a moment.")
                }
                Picker(selection: $announcedMiles) {
                    Text("Off").tag(0)
                    Text("Every Mile").tag(1)
                    ForEach([5, 10, 25], id: \.self) { miles in
                        Text("Every \(miles) Miles").tag(miles)
                    }
                } label: {
                    Text("Announce Distance")
                    Text("Reads out the distance and time as you pass each step, such as “5 miles in 12 minutes.”")
                }
            }
        }
        .navigationTitle("Recording Options")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Plays songs from a ride page or Ride Totals, in the order given.
    private func playSongs(_ tracks: [Track]) {
        if let first = tracks.first { player.play(first, in: tracks) }
    }

    private func rideRow(_ ride: MotorcycleRide) -> some View {
        NavigationLink {
            RideDetailView(ride: ride, rides: recorder.rides, history: library.snapshot,
                           rename: { name in recorder.rename(ride, to: name) },
                           play: playSongs,
                           delete: { recorder.delete(ride) })
            .equatable()
        } label: {
            HStack(spacing: 12) {
                RideThumbnail(rideID: ride.id, points: ride.points)
                    .equatable()
                VStack(alignment: .leading, spacing: 4) {
                    Text(ride.name ?? ride.startedAt.formatted(date: .abbreviated, time: .shortened))
                    let date = ride.name == nil ? "" : ride.startedAt.formatted(date: .abbreviated, time: .omitted) + " · "
                    Text(date + "\(rideDistance(ride.distance)) · \(playbackTime(ride.elapsed(through: ride.lastRecordedAt)))")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if ride.endedAt == nil { Text("Incomplete").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { rideToDelete = ride }
        }
    }
}

/// The saved rides a song played on, opened from Song Details.
struct SongRidesView: View {
    let rides: [MotorcycleRide]
    let allRides: [MotorcycleRide]
    let history: LibrarySnapshot

    var body: some View {
        List(rides) { ride in
            NavigationLink {
                RideDetailView(ride: ride, rides: allRides, history: history)
            } label: {
                LabeledContent(ride.name ?? ride.startedAt.formatted(date: .abbreviated, time: .shortened),
                               value: rideDistance(ride.distance))
            }
        }
        .navigationTitle("Rides")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Saved rides from one calendar month, for the ride list's sections.
private struct RideMonth: Identifiable {
    let start: Date
    var rides: [MotorcycleRide]

    var id: Date { start }
    var distance: Double { rides.reduce(0) { $0 + $1.distance } }

    var title: String {
        Calendar.current.isDate(start, equalTo: .now, toGranularity: .year)
            ? start.formatted(.dateTime.month(.wide))
            : start.formatted(.dateTime.month(.wide).year())
    }

    /// Rides, newest first, split by the month they started in.
    static func grouping(_ rides: [MotorcycleRide]) -> [RideMonth] {
        var months: [RideMonth] = []
        let calendar = Calendar.current
        for ride in rides {
            let start = calendar.dateInterval(of: .month, for: ride.startedAt)?.start ?? ride.startedAt
            if let index = months.firstIndex(where: { $0.start == start }) {
                months[index].rides.append(ride)
            } else {
                months.append(RideMonth(start: start, rides: [ride]))
            }
        }
        return months
    }
}

/// Compared so the page isn't rebuilt each time the ride list updates, about once a second while a ride records,
/// when nothing it shows has changed. Unchanged arrays compare quickly because they share storage.
extension RideDetailView: Equatable {
    static func == (lhs: RideDetailView, rhs: RideDetailView) -> Bool {
        lhs.ride == rhs.ride && lhs.isDemo == rhs.isDemo && lhs.history == rhs.history
            && lhs.rides.map(\.id) == rhs.rides.map(\.id)
    }
}

struct RideDetailView: View {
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
                LabeledContent("Distance", value: rideDistance(ride.distance))
                LabeledContent("Elapsed time", value: playbackTime(ride.elapsed(through: ride.lastRecordedAt)))
                LabeledContent("Moving time", value: playbackTime(ride.movingTime))
                let stopped = ride.elapsed(through: ride.lastRecordedAt) - ride.movingTime
                if stopped >= 60 { LabeledContent("Stopped", value: playbackTime(stopped)) }
                LabeledContent("Average moving speed", value: rideSpeed(ride.averageMovingSpeed))
                // The climb is one of the More Graphs figures, so it shows here only once those are unlocked.
                if moreGraphsUnlocked, let climb = ride.climb() {
                    LabeledContent("Climbed", value: rideFeet(climb * 3.28084))
                }
                LabeledContent {
                    Text(rideSpeed(ride.topSpeed))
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
            "Distance: " + rideDistance(ride.distance),
            "Moving time: " + playbackTime(ride.movingTime),
            "Average moving speed: " + rideSpeed(ride.averageMovingSpeed),
            "Top GPS speed: " + rideSpeed(ride.topSpeed),
        ]
        // Like the Climbed row, the climb is shared only once More Graphs is unlocked.
        if moreGraphsUnlocked, let climb = ride.climb() { lines.append("Climbed: " + rideFeet(climb * 3.28084)) }
        if songCount > 0 { lines.append("Songs played: " + songCount.formatted()) }
        return lines.joined(separator: "\n")
    }

    /// The title of the song that was playing at `time`, if one was.
    private func song(at time: Date, in replay: RideReplay) -> String? {
        replay.song(at: time.timeIntervalSince(ride.startedAt)).map { replay.tracks[$0.trackID]?.title ?? "Unknown track" }
    }
}

/// The ride's route on a map, with where it started and finished. It opens as a sheet so the mini-player and tab bar
/// don't cover the map's controls.
private struct RideMapSheet: View {
    let ride: MotorcycleRide
    let title: String
    /// A graph's measure to color the route by, with its legend and markers. Without one, the plain route shows.
    var overlay: RouteMapOverlay? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Map(initialPosition: .automatic) {
                if let overlay {
                    ForEach(Array(ride.routeRuns(legLevels: overlay.legLevels).enumerated()), id: \.offset) { _, run in
                        MapPolyline(coordinates: ride.points[run.points].map(Self.coordinate))
                            .stroke(run.level.map { overlay.colors[$0] } ?? RouteMapOverlay.noValueColor, lineWidth: 5)
                    }
                    ForEach(Array(overlay.markers.enumerated()), id: \.offset) { _, marker in
                        Marker(marker.title, systemImage: marker.systemImage, coordinate: Self.coordinate(marker.point))
                            .tint(marker.color)
                    }
                } else {
                    ForEach(Array(Self.segments(of: ride).enumerated()), id: \.offset) { _, coordinates in
                        MapPolyline(coordinates: coordinates)
                            .stroke(Color.teal, lineWidth: 4)
                    }
                }
                if let start = ride.points.first {
                    Marker("Start", systemImage: "flag", coordinate: Self.coordinate(start))
                        .tint(.green)
                }
                if ride.points.count > 1, let finish = ride.points.last {
                    Marker("Finish", systemImage: "flag.checkered", coordinate: Self.coordinate(finish))
                        .tint(.red)
                }
                // Where the ride's top GPS speed was measured, on the plain route.
                if overlay == nil, let topSpeed = ride.topSpeed, topSpeed > 0,
                   let fastest = ride.points.first(where: { $0.speed == topSpeed }) {
                    Marker(rideSpeed(topSpeed), systemImage: "gauge.with.needle", coordinate: Self.coordinate(fastest))
                        .tint(.orange)
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let overlay, overlay.legend != nil || overlay.note != nil {
                    RouteMapLegend(overlay: overlay)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private static func coordinate(_ point: RidePoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    /// The route split wherever GPS dropped out, so the map doesn't draw a straight line across the gap.
    private static func segments(of ride: MotorcycleRide) -> [[CLLocationCoordinate2D]] {
        var segments: [[CLLocationCoordinate2D]] = []
        for (index, point) in ride.points.enumerated() {
            if index == 0 || point.time.timeIntervalSince(ride.points[index - 1].time) > MotorcycleRide.maximumFixGap {
                segments.append([])
            }
            segments[segments.count - 1].append(coordinate(point))
        }
        return segments.filter { $0.count > 1 }
    }
}

/// Distance, time and speed across every saved ride, with the distance ridden each recent week.
private struct RideTotalsView: View {
    let rides: [MotorcycleRide]
    let history: LibrarySnapshot
    var play: (([Track]) -> Void)? = nil
    @State private var songSpeeds: [RideSongSpeed]?
    /// Meters climbed across rides that saved elevation; nil until worked out, or when none did.
    @State private var totalClimb: Double?
    @AppStorage(MoreRideGraphs.unlockedKey) private var moreGraphsUnlocked = false

    private static let weekCount = 12
    private static let shownSongs = 10

    var body: some View {
        let totals = RideTotals(rides: rides)
        let weeks = RideTotals.weeklyDistance(of: rides, weeks: Self.weekCount, through: .now)
        List {
            Section("All rides") {
                LabeledContent("Rides", value: totals.rideCount.formatted())
                LabeledContent("Distance", value: rideDistance(totals.distance))
                LabeledContent("Moving time", value: playbackTime(totals.movingTime))
                LabeledContent("Average moving speed", value: rideSpeed(totals.averageMovingSpeed))
                if let fastest = rides.filter({ $0.topSpeed != nil }).max(by: { $0.topSpeed ?? 0 < $1.topSpeed ?? 0 }) {
                    NavigationLink {
                        RideDetailView(ride: fastest, rides: rides, history: history, play: play)
                    } label: {
                        LabeledContent {
                            Text(rideSpeed(fastest.topSpeed))
                        } label: {
                            Text("Top GPS speed")
                            Text(fastest.name ?? fastest.startedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                } else {
                    LabeledContent("Top GPS speed", value: rideSpeed(nil))
                }
                if moreGraphsUnlocked, let totalClimb {
                    LabeledContent("Climbed", value: rideFeet(totalClimb * 3.28084))
                }
                if totals.rideCount > 0 {
                    LabeledContent("Average ride", value: rideDistance(totals.distance / Double(totals.rideCount)))
                }
                if let longest = totals.longestRide {
                    NavigationLink {
                        RideDetailView(ride: longest, rides: rides, history: history, play: play)
                    } label: {
                        LabeledContent {
                            Text(rideDistance(longest.distance))
                        } label: {
                            Text("Longest ride")
                            Text(longest.name ?? longest.startedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
            }
            Section("Distance by week") {
                Chart(weeks) { week in
                    BarMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value("Miles", week.distance / 1_609.344))
                        .foregroundStyle(Color.teal)
                }
                .chartYAxisLabel("Miles")
                .frame(height: 200)
                .padding(.vertical, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Distance ridden each week for the last \(Self.weekCount) weeks")
                .accessibilityValue(weeks.map { "\($0.start.formatted(date: .abbreviated, time: .omitted)), \(rideDistance($0.distance))" }
                    .joined(separator: "; "))
                LabeledContent("This week", value: rideDistance(weeks.last?.distance ?? 0))
                LabeledContent("Last \(Self.weekCount) weeks", value: rideDistance(weeks.reduce(0) { $0 + $1.distance }))
                LabeledContent("This year", value: rideDistance(RideTotals.yearDistance(of: rides, through: .now)))
            }
            // The last section keeps its note as a row, since a footer there would sit far below it.
            Section("Songs by speed") {
                if let songSpeeds {
                    if songSpeeds.isEmpty {
                        Text("Songs show up here once one has played for a minute of moving time on your rides.")
                            .foregroundStyle(.secondary)
                    }
                    let tracks = Dictionary(history.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    // The listed songs, fastest first, skipping any no longer in the library.
                    let fastest = songSpeeds.prefix(Self.shownSongs).compactMap { tracks[$0.id] }
                    if let play, !fastest.isEmpty {
                        Button("Play These Songs", systemImage: "play.fill") { play(fastest) }
                    }
                    ForEach(songSpeeds.prefix(Self.shownSongs)) { song in
                        LabeledContent {
                            Text(rideSpeed(song.averageSpeed))
                        } label: {
                            Text(tracks[song.id]?.title ?? "Unknown track")
                            let rideCount = song.rideCount == 1 ? "1 ride" : "\(song.rideCount.formatted()) rides"
                            Text("\(rideCount) · \(playbackTime(song.movingSeconds)) moving")
                        }
                    }
                    Text("Your average moving speed while each song played, fastest first, across every ride it played on. "
                         + "Roads and traffic play a part too.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("Ride Totals")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard songSpeeds == nil else { return }
            let rides = self.rides
            let plays = history.plays
            let (speeds, climb) = await Task.detached(priority: .userInitiated) {
                let climbs = rides.compactMap { $0.climb() }
                return (RideSongSpeed.ranked(rides: rides, plays: plays), climbs.isEmpty ? nil : climbs.reduce(0, +))
            }.value
            songSpeeds = speeds
            totalClimb = climb
        }
    }
}

/// A ride's route as a .gpx file to share with mapping and ride apps. The file is written only when it's shared.
private struct RideGPXFile: Transferable {
    let ride: MotorcycleRide

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gpx) { file in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm"
            let name = "Ride " + formatter.string(from: file.ride.startedAt)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(file.ride.id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name).appendingPathExtension("gpx")
            try file.ride.gpx(named: file.ride.name ?? name).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Every ride's date, name, distance, times and speeds as a .csv file for a spreadsheet, written when shared.
private struct RideSummaryCSVFile: Transferable {
    let rides: [MotorcycleRide]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Needle Log rides.csv")
            try MotorcycleRide.summaryCSV(file.rides).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

private extension UTType {
    /// GPX has no type built into iOS, so it's described by its file extension.
    static let gpx = UTType(filenameExtension: "gpx", conformingTo: .xml) ?? .xml
}

/// A graph's measure drawn along a ride's route on the map.
private struct RouteMapOverlay: Identifiable {
    enum Legend: Equatable {
        /// A scale through `colors`, such as slow to fast.
        case scale(leading: String, trailing: String)
        /// Named colors, such as playing and paused.
        case keys([RouteMapKey])
    }

    /// Stretches without a value, such as no GPS speed.
    static let noValueColor = Color.gray.opacity(0.6)

    /// The graph's name, shown as the map's title.
    let title: String
    /// For each stretch between neighboring fixes, an index into `colors`, or nil to leave it gray.
    let legLevels: [Int?]
    let colors: [Color]
    var legend: Legend? = nil
    var markers: [RouteMapMarker] = []
    var note: String? = nil

    var id: String { title }
}

private struct RouteMapKey: Equatable {
    let name: String
    let color: Color
}

private struct RouteMapMarker {
    let title: String
    let systemImage: String
    let color: Color
    let point: RidePoint
}

/// The legend and note along the bottom of a graph's map.
private struct RouteMapLegend: View {
    let overlay: RouteMapOverlay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch overlay.legend {
            case .scale(let leading, let trailing):
                ColorScaleLegend(leading: leading, colors: overlay.colors, trailing: trailing)
            case .keys(let keys):
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(keys, id: \.name) { key in
                        HStack(spacing: 6) {
                            Circle().fill(key.color).frame(width: 10, height: 10)
                            Text(key.name).lineLimit(1)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            case nil:
                EmptyView()
            }
            if let note = overlay.note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }
}

/// Extra graphs for a ride, part of the planned subscription.
private struct RideGraphsView: View {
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
        .task {
            guard data == nil else { return }
            let ride = self.ride
            let history = self.history
            data = await Task.detached(priority: .userInitiated) { RideGraphData(ride: ride, history: history) }.value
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
            let value = bySpeed ? song.averageSpeed.map(mph) : song.hardestBraking.map { $0 / RideAcceleration.gravity }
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
                    SongComparisonChart(bars: bars, color: .teal, reference: data.ride.averageMovingSpeed.map(mph)) {
                        $0.formatted(.number.precision(.fractionLength(1))) + " mph"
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
                          legColors: data.legSpeeds.map { $0.map { routeSpeedColor($0 / data.peakLegSpeed) } })
                    .frame(height: 220)
                ColorScaleLegend(leading: "0 mph", colors: stride(from: 0.0, through: 1, by: 0.25).map(routeSpeedColor),
                                 trailing: rideSpeed(data.peakLegSpeed))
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
                SpeedBandChart(bands: data.speedBands)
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
            Text("Stops of 10 seconds or more below about 3 mph, the same cutoff moving time uses.")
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
                Text("Not enough GPS readings above 11 mph to estimate cornering on this ride.").foregroundStyle(.secondary)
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
                 + "turns above 11 mph, so it's rough and reads lower than the tightest part of a corner.")
        }
    }

    private func leanSection(_ data: RideGraphData) -> some View {
        let corners = data.cornering.corners
        return Section {
            if data.cornering.samples.isEmpty {
                Text("Not enough GPS readings above 11 mph to estimate lean on this ride.").foregroundStyle(.secondary)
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
                LabeledContent("Highest", value: rideFeet(data.elevation.map(\.value).max() ?? 0))
                LabeledContent("Lowest", value: rideFeet(data.elevation.map(\.value).min() ?? 0))
                if let climb = data.climb {
                    LabeledContent("Climbed", value: rideFeet(climb * 3.28084))
                }
                mapButton { data.elevationMap() }
                Text("GPS elevation can be off by 30 feet or more, so the climb counts only rises of about 30 feet or more.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A value at a moment of the ride, for line charts.
private struct RideChartPoint: Identifiable {
    let id: Int
    let minutes: Double
    let value: Double
    /// Points in different runs sit on either side of a gap in GPS and aren't joined.
    let run: Int
}

/// Everything the More graphs page draws, worked out once when the page opens.
private struct RideGraphData {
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
        /// The band's label in mph, such as 20–40.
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

    static let speedBandMPH = 20
    static let speedBandCount = 5
    static let minimumStop: TimeInterval = 10
    /// Charts with more points than this are thinned out to keep them quick to draw.
    static let maximumChartPoints = 1_000

    let ride: MotorcycleRide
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
    let peakLegSpeed: Double
    let speedBands: [SpeedBand]
    let stops: [DateInterval]
    let acceleration: RideAcceleration
    let cornering: RideCornering
    let corneringDots: [CorneringDot]
    /// In feet.
    let elevation: [RideChartPoint]
    /// In meters.
    let climb: Double?

    init(ride: MotorcycleRide, history: LibrarySnapshot) {
        self.ride = ride
        let replay = RideReplay(ride: ride, history: history)
        self.replay = replay
        durationMinutes = max(0.1, replay.duration / 60)
        let start = ride.startedAt
        func minutes(_ date: Date) -> Double { date.timeIntervalSince(start) / 60 }

        var speedPoints: [RideChartPoint] = []
        for (run, points) in replay.speedRuns.enumerated() {
            for point in points {
                speedPoints.append(RideChartPoint(id: speedPoints.count, minutes: point.offset / 60, value: mph(point.speed), run: run))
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
        peakLegSpeed = max(1, legSpeeds.compactMap { $0 }.max() ?? 0)

        let bandSeconds = ride.secondsAtSpeeds(bandWidth: Double(Self.speedBandMPH) * 1_609.344 / 3_600,
                                               bandCount: Self.speedBandCount)
        speedBands = bandSeconds.enumerated().map { index, seconds in
            let low = index * Self.speedBandMPH
            let label = index == Self.speedBandCount - 1 ? "\(low)+" : "\(low)–\(low + Self.speedBandMPH)"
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
            elevation.append(RideChartPoint(id: elevation.count, minutes: minutes(point.time), value: altitude * 3.28084, run: run))
        }
        self.elevation = elevation
        climb = ride.climb()
    }

    func minutes(_ date: Date) -> Double { date.timeIntervalSince(ride.startedAt) / 60 }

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
                               legLevels: legSpeeds.map { $0.map { Self.mapStep($0 / peakLegSpeed) } },
                               colors: Self.scaleColors(routeSpeedColor),
                               legend: .scale(leading: "0 mph", trailing: rideSpeed(peakLegSpeed)),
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
        let bandWidth = Double(Self.speedBandMPH) * 1_609.344 / 3_600
        let colors = Self.scaleColors(routeSpeedColor, steps: count)
        return RouteMapOverlay(title: "Time at each speed",
                               legLevels: legSpeeds.map { $0.map { min(count - 1, Int($0 / bandWidth)) } },
                               colors: colors,
                               legend: .keys(speedBands.enumerated().map { RouteMapKey(name: "\($1.id) mph", color: colors[$0]) }))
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
                               note: "Cornering is estimated above 11 mph, so slower parts of the route are gray. "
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
            highest.map { RouteMapMarker(title: "Highest, " + rideFeet(($0.altitude ?? 0) * 3.28084),
                                         systemImage: "arrow.up.to.line", color: .brown, point: $0) },
            lowest.map { RouteMapMarker(title: "Lowest, " + rideFeet(($0.altitude ?? 0) * 3.28084),
                                        systemImage: "arrow.down.to.line", color: .green, point: $0) },
        ].compactMap { $0 }
        return RouteMapOverlay(title: "Elevation", legLevels: levels, colors: Self.scaleColors(routeElevationColor),
                               legend: .scale(leading: rideFeet(bottom * 3.28084), trailing: rideFeet((bottom + range) * 3.28084)),
                               markers: markers,
                               note: "GPS elevation can be off by 30 feet or more.")
    }
}

/// Speed through the ride over shaded bands for the songs that played. Tapping shows the song and speed at that time.
private struct SpeedSongsChart: View {
    let data: RideGraphData
    @State private var selectedMinute: Double?

    var body: some View {
        let peak = data.speedPoints.map(\.value).max() ?? 0
        let top = max(10, (peak / 10).rounded(.up) * 10)
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(data.songSpans) { span in
                    RectangleMark(xStart: .value("Minutes", span.start), xEnd: .value("Minutes", span.end))
                        .foregroundStyle(Color.teal.opacity(span.shaded ? 0.35 : 0.15))
                }
                ForEach(data.speedPoints) { point in
                    LineMark(x: .value("Minutes", point.minutes), y: .value("mph", point.value),
                             series: .value("Run", point.run))
                        .foregroundStyle(Color.primary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                ForEach(data.songMarkers) { action in
                    PointMark(x: .value("Minutes", action.offset / 60), y: .value("mph", 0.0))
                        .foregroundStyle(by: .value("Action", action.title))
                        .symbolSize(40)
                }
                if let selectedMinute {
                    RuleMark(x: .value("Minutes", selectedMinute))
                        .foregroundStyle(Color.orange)
                }
            }
            .chartForegroundStyleScale { (name: String) in musicColor(name) }
            .chartXScale(domain: 0...data.durationMinutes)
            .chartYScale(domain: 0...top)
            .chartXAxisLabel("Minutes into the ride")
            .chartYAxisLabel("mph")
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in select(at: location, proxy: proxy, geometry: geometry) }
                }
            }
            .frame(height: 240)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Speed through the ride, with the songs that played")
            .accessibilityValue("Top speed \(Int(peak.rounded())) mph, \(data.songs.count) songs")

            Text(selection)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private var selection: String {
        guard let selectedMinute else { return "Tap the graph to see the song and speed at that moment." }
        let offset = selectedMinute * 60
        let speed = data.replay.location(at: offset)?.speed.map { rideSpeed($0) } ?? "No GPS speed"
        let song = data.replay.song(at: offset).map { data.replay.tracks[$0.trackID]?.title ?? "Unknown track" } ?? "No music"
        return "\(playbackTime(offset)) into the ride · \(speed) · \(song)"
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plot = proxy.plotFrame,
              let minute = proxy.value(atX: location.x - geometry[plot].origin.x, as: Double.self) else { return }
        selectedMinute = min(max(minute, 0), data.durationMinutes)
    }
}

/// When music played, was paused, or was off through the ride, with skips and seeks marked below.
private struct MusicTimelineChart: View {
    let data: RideGraphData

    var body: some View {
        Chart {
            RectangleMark(xStart: .value("Minutes", 0.0), xEnd: .value("Minutes", data.durationMinutes),
                          y: .value("Row", "Music"), height: .fixed(22))
                .foregroundStyle(by: .value("State", "No music"))
            ForEach(Array(data.pauses.enumerated()), id: \.offset) { _, pause in
                RectangleMark(xStart: .value("Minutes", data.minutes(pause.start)), xEnd: .value("Minutes", data.minutes(pause.end)),
                              y: .value("Row", "Music"), height: .fixed(22))
                    .foregroundStyle(by: .value("State", "Paused"))
            }
            ForEach(data.songSpans) { span in
                RectangleMark(xStart: .value("Minutes", span.start), xEnd: .value("Minutes", span.end),
                              y: .value("Row", "Music"), height: .fixed(22))
                    .foregroundStyle(by: .value("State", "Playing"))
            }
            ForEach(data.timelineMarkers) { action in
                PointMark(x: .value("Minutes", action.offset / 60), y: .value("Row", "Skips and seeks"))
                    .foregroundStyle(by: .value("State", action.title))
                    .symbolSize(40)
            }
        }
        .chartForegroundStyleScale { (name: String) in musicColor(name) }
        .chartXScale(domain: 0...data.durationMinutes)
        .chartXAxisLabel("Minutes into the ride")
        .frame(height: data.timelineMarkers.isEmpty ? 100 : 140)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Music through the ride")
        .accessibilityValue("Playing \(playbackTime(data.playingSeconds)), paused \(playbackTime(data.pausedSeconds))")
    }
}

/// One bar per song, largest first, with the song's title above its bar.
private struct SongComparisonChart: View {
    struct Bar: Identifiable {
        /// The song's label.
        let id: String
        let value: Double
    }

    let bars: [Bar]
    let color: Color
    /// Drawn as a dashed line, such as the whole ride's average.
    let reference: Double?
    let format: (Double) -> String

    var body: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("Value", bar.value), y: .value("Song", bar.id), height: .fixed(14))
                    .foregroundStyle(color)
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("\(bar.id) · \(format(bar.value))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
            }
            if let reference {
                RuleMark(x: .value("Value", reference))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.secondary)
            }
        }
        .chartYAxis(.hidden)
        .frame(height: CGFloat(bars.count) * 40 + 30)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Songs compared")
        .accessibilityValue(bars.map { "\($0.id), \(format($0.value))" }.joined(separator: "; "))
    }
}

/// A color scale under a colored route, from its lowest value to its highest.
private struct ColorScaleLegend: View {
    let leading: String
    let colors: [Color]
    let trailing: String

    var body: some View {
        HStack(spacing: 8) {
            Text(leading)
            Capsule()
                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                .frame(height: 8)
            Text(trailing)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct SpeedBandChart: View {
    let bands: [RideGraphData.SpeedBand]

    var body: some View {
        Chart(bands) { band in
            BarMark(x: .value("mph", band.id), y: .value("Minutes", band.seconds / 60))
                .foregroundStyle(Color.teal)
                .annotation(position: .top) {
                    Text(playbackTime(band.seconds)).font(.caption2).foregroundStyle(.secondary)
                }
        }
        .chartXAxisLabel("mph")
        .chartYAxisLabel("Minutes")
        .frame(height: 200)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time at each speed")
        .accessibilityValue(bands.map { "\($0.id) mph, \(playbackTime($0.seconds))" }.joined(separator: "; "))
    }
}

/// Each stop as a bar at the time it started, as tall as it lasted.
private struct StopsChart: View {
    let data: RideGraphData

    var body: some View {
        Chart {
            ForEach(Array(data.stops.enumerated()), id: \.offset) { _, stop in
                BarMark(x: .value("Minutes into the ride", data.minutes(stop.start)),
                        y: .value("Minutes stopped", stop.duration / 60), width: .fixed(5))
                    .foregroundStyle(Color.orange)
            }
        }
        .chartXScale(domain: 0...data.durationMinutes)
        .chartXAxisLabel("Minutes into the ride")
        .chartYAxisLabel("Minutes stopped")
        .frame(height: 180)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stops through the ride")
        .accessibilityValue("\(data.stops.count) stops")
    }
}

/// Cornering against braking and speeding up, one dot per moment, like a track-day friction circle.
private struct CorneringChart: View {
    let dots: [RideGraphData.CorneringDot]

    var body: some View {
        let peak = dots.map { max(abs($0.lateral), abs($0.longitudinal)) }.max() ?? 0
        let limit = max(0.5, (peak * 10).rounded(.up) / 10)
        Chart {
            RuleMark(x: .value("Cornering", 0.0)).foregroundStyle(Color.secondary)
            RuleMark(y: .value("Speeding up", 0.0)).foregroundStyle(Color.secondary)
            ForEach(dots) { dot in
                PointMark(x: .value("Cornering", dot.lateral), y: .value("Speeding up", dot.longitudinal))
                    .symbolSize(14)
                    .foregroundStyle(Color.teal.opacity(0.5))
            }
        }
        .chartXScale(domain: -limit...limit)
        .chartYScale(domain: -limit...limit)
        .chartXAxisLabel("Cornering g, left (−) to right (+)")
        .chartYAxisLabel("Braking (−) to speeding up (+), g")
        .frame(height: 280)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cornering against braking and speeding up")
        .accessibilityValue("\(dots.count) moments, up to \(peak.formatted(.number.precision(.fractionLength(2)))) g")
    }
}

/// The deepest estimated lean of each corner, at the time it happened.
private struct LeanChart: View {
    let data: RideGraphData

    var body: some View {
        Chart {
            ForEach(Array(data.cornering.corners.enumerated()), id: \.offset) { _, corner in
                BarMark(x: .value("Minutes", data.minutes(corner.time)), y: .value("Degrees", abs(corner.leanAngle)),
                        width: .fixed(4))
                    .foregroundStyle(by: .value("Side", corner.lateral < 0 ? "Left" : "Right"))
            }
        }
        .chartForegroundStyleScale(["Left": Color.indigo, "Right": Color.teal])
        .chartXScale(domain: 0...data.durationMinutes)
        .chartXAxisLabel("Minutes into the ride")
        .chartYAxisLabel("Degrees of lean")
        .frame(height: 200)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estimated lean in each corner")
        .accessibilityValue("\(data.cornering.corners.count) corners")
    }
}

private struct ElevationChart: View {
    let data: RideGraphData

    var body: some View {
        Chart(data.elevation) { point in
            LineMark(x: .value("Minutes", point.minutes), y: .value("Feet", point.value), series: .value("Run", point.run))
                .foregroundStyle(Color.green)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXScale(domain: 0...data.durationMinutes)
        .chartXAxisLabel("Minutes into the ride")
        .chartYAxisLabel("Feet")
        .frame(height: 200)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Elevation through the ride")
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

/// Very large playback buttons and the ride's speed, for a phone on the bike's mount and gloved hands.
private struct RideControlsView: View {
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
                    Text(ride.points.last?.usableSpeed.map { Int(($0 * 3_600 / 1_609.344).rounded()).formatted() } ?? "–")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("mph").font(.title2.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text("\(rideDistance(ride.distance)) · \(playbackTime(ride.movingTime)) moving")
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

/// A small drawing of a ride's route for the ride list. The list updates with every GPS fix while a ride records, so
/// the drawing compares only its ride and point count, and isn't redrawn for saved rides that didn't change.
private struct RideThumbnail: View, Equatable {
    let rideID: MotorcycleRide.ID
    let points: [RidePoint]

    static func == (lhs: RideThumbnail, rhs: RideThumbnail) -> Bool {
        lhs.rideID == rhs.rideID && lhs.points.count == rhs.points.count
    }

    /// Long rides are drawn with about this many points, which is plenty at this size.
    private static let drawnPoints = 200

    var body: some View {
        Canvas { context, size in
            guard let first = points.first, points.count > 1 else { return }
            let longitudeScale = cos(first.latitude * .pi / 180)
            func project(_ point: RidePoint) -> CGPoint {
                var longitude = point.longitude - first.longitude
                if longitude > 180 { longitude -= 360 }
                if longitude < -180 { longitude += 360 }
                return CGPoint(x: longitude * longitudeScale, y: first.latitude - point.latitude)
            }
            let projected = points.map(project)
            let minX = projected.map(\.x).min() ?? 0, maxX = projected.map(\.x).max() ?? 0
            let minY = projected.map(\.y).min() ?? 0, maxY = projected.map(\.y).max() ?? 0
            let inset = 5.0
            let scale = min((size.width - inset * 2) / max(maxX - minX, 0.000001),
                            (size.height - inset * 2) / max(maxY - minY, 0.000001))
            func screen(_ index: Int) -> CGPoint {
                CGPoint(x: size.width / 2 + (projected[index].x - (minX + maxX) / 2) * scale,
                        y: size.height / 2 + (projected[index].y - (minY + maxY) / 2) * scale)
            }

            let step = max(1, points.count / Self.drawnPoints)
            var path = Path()
            var lastDrawn: Int?
            for index in points.indices {
                let afterGap = index > 0 && points[index].time.timeIntervalSince(points[index - 1].time) > MotorcycleRide.maximumFixGap
                if afterGap, let last = lastDrawn, last != index - 1 {
                    // Finish the stretch before the gap where it really ended.
                    path.addLine(to: screen(index - 1))
                }
                guard index == 0 || afterGap || index.isMultiple(of: step) || index == points.count - 1 else { continue }
                if index == 0 || afterGap { path.move(to: screen(index)) } else { path.addLine(to: screen(index)) }
                lastDrawn = index
            }
            context.stroke(path, with: .color(.teal), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 44, height: 44)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

private struct RideTrace: View {
    let points: [RidePoint]
    var highlights: [RideRouteSection] = []
    var marker: ReplayRoutePosition? = nil
    /// A color for the stretch after each fix; nil leaves that stretch gray.
    var legColors: [Color?] = []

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
            context.stroke(path, with: .color(highlights.isEmpty && legColors.isEmpty ? .teal : .gray.opacity(0.4)), style: style)
            for (index, color) in legColors.enumerated() where index + 1 < screenPoints.count {
                guard let color,
                      points[index + 1].time.timeIntervalSince(points[index].time) <= MotorcycleRide.maximumFixGap else { continue }
                var leg = Path()
                leg.move(to: screenPoints[index])
                leg.addLine(to: screenPoints[index + 1])
                context.stroke(leg, with: .color(color), style: style)
            }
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
        .accessibilityLabel(!legColors.isEmpty ? "Route outline, colored along the way"
                            : highlights.isEmpty ? "Recorded route outline" : "Route sections highlighted during playback")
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
    @State private var isReplaying = false
    @State private var replaySpeed = 30.0

    private static let replaySpeeds = [10.0, 30.0, 60.0]
    /// How often the replay moves forward while playing.
    private static let replayStepSeconds = 0.1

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
                    HStack {
                        Button {
                            if !isReplaying && offset >= timeline.duration { offset = 0 }
                            isReplaying.toggle()
                        } label: {
                            Label(isReplaying ? "Pause Replay" : "Play Replay", systemImage: isReplaying ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(.borderless)
                        .disabled(timeline.duration <= 0)
                        Spacer()
                        Picker("Replay speed", selection: $replaySpeed) {
                            ForEach(Self.replaySpeeds, id: \.self) { speed in
                                Text("\(Int(speed))×").tag(speed)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 160)
                    }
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
        .task(id: isReplaying) {
            // Moves through the ride at the chosen speed until it reaches the end or is paused.
            guard isReplaying else { return }
            while isReplaying {
                do { try await Task.sleep(for: .seconds(Self.replayStepSeconds)) } catch { return }
                let next = offset + replaySpeed * Self.replayStepSeconds
                if next >= timeline.duration {
                    offset = timeline.duration
                    isReplaying = false
                } else {
                    offset = next
                }
            }
        }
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

/// From meters per second.
private func mph(_ metersPerSecond: Double) -> Double {
    metersPerSecond * 3_600 / 1_609.344
}

private func rideFeet(_ feet: Double) -> String {
    feet.formatted(.number.precision(.fractionLength(0))) + " ft"
}

/// A lean as a positive number of degrees.
private func rideDegrees(_ degrees: Double) -> String {
    abs(degrees).formatted(.number.precision(.fractionLength(0))) + "°"
}

/// Colors for music states and playback actions on the graphs.
private func musicColor(_ name: String) -> Color {
    switch name {
    case "Playing": .teal
    case "Paused": .orange
    case "Skipped": .red
    case "Rewound": .purple
    case "Sought forward": .blue
    default: .gray.opacity(0.3)
    }
}

/// From blue when slow to red at `fraction` 1, the fastest part of the ride.
private func routeSpeedColor(_ fraction: Double) -> Color {
    Color(hue: 0.6 * (1 - min(max(fraction, 0), 1)), saturation: 0.85, brightness: 0.9)
}

/// From pale yellow for gentle cornering or lean to deep red at `fraction` 1.
private func routeCorneringColor(_ fraction: Double) -> Color {
    let fraction = min(max(fraction, 0), 1)
    return Color(hue: 0.14 * (1 - fraction), saturation: 0.35 + 0.6 * fraction, brightness: 0.95)
}

/// From green at the ride's lowest point to brown at its highest.
private func routeElevationColor(_ fraction: Double) -> Color {
    let fraction = min(max(fraction, 0), 1)
    return Color(hue: 0.33 - 0.25 * fraction, saturation: 0.75, brightness: 0.8 - 0.25 * fraction)
}

/// Orange for braking and teal for speeding up, strongest at 0.3 g or more.
private func routeAccelerationColor(_ metersPerSecondSquared: Double) -> Color {
    let strength = min(1, abs(metersPerSecondSquared) / RideAcceleration.hardThreshold)
    return (metersPerSecondSquared < 0 ? Color.orange : Color.teal).opacity(0.2 + 0.8 * strength)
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
