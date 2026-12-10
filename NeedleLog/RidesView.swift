import SwiftUI
import UIKit

/// More ride graphs are meant to come with a subscription, which doesn't exist yet. Until it does, a testing
/// setting stands in for having it.
enum MoreRideGraphs {
    static let unlockedKey = "moreRideGraphsUnlocked"
}

struct RidesView: View {
    @Environment(\.distanceUnit) private var unit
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
    @AppStorage(RideRecorder.announcedDistanceKey) private var announcedDistance = 0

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
                        LabeledContent("Distance", value: rideDistance(ride.distance, unit))
                        LabeledContent("Moving time", value: playbackTime(ride.movingTime))
                        if ride.points.isEmpty {
                            Text("Waiting for GPS…").foregroundStyle(.secondary)
                        } else {
                            LabeledContent("Current GPS speed", value: rideSpeed(ride.points.last?.usableSpeed, unit))
                            LabeledContent("Top GPS speed", value: rideSpeed(ride.topSpeed, unit))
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
                        ShareLink(item: RideSummaryCSVFile(rides: recorder.rides, unit: unit),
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
                            Text(rideDistance(month.distance, unit))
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
                Picker(selection: $announcedDistance) {
                    Text("Off").tag(0)
                    Text("Every \(unit == .miles ? "Mile" : "Kilometer")").tag(1)
                    ForEach([5, 10, 25], id: \.self) { count in
                        Text("Every \(count) \(unit.rawValue)").tag(count)
                    }
                } label: {
                    Text("Announce Distance")
                    Text("Reads out the distance and time as you pass each step, such as “5 \(unit.spokenPluralName) in 12 minutes.”")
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
                    Text(date + "\(rideDistance(ride.distance, unit)) · \(playbackTime(ride.elapsed(through: ride.lastRecordedAt)))")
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
    @Environment(\.distanceUnit) private var unit
    let rides: [MotorcycleRide]
    let allRides: [MotorcycleRide]
    let history: LibrarySnapshot

    var body: some View {
        List(rides) { ride in
            NavigationLink {
                RideDetailView(ride: ride, rides: allRides, history: history)
            } label: {
                LabeledContent(ride.name ?? ride.startedAt.formatted(date: .abbreviated, time: .shortened),
                               value: rideDistance(ride.distance, unit))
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
