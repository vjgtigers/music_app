import Charts
import SwiftUI

/// Distance, time and speed across every saved ride, with the distance ridden each recent week.
struct RideTotalsView: View {
    @Environment(\.distanceUnit) private var unit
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
                LabeledContent("Distance", value: rideDistance(totals.distance, unit))
                LabeledContent("Moving time", value: playbackTime(totals.movingTime))
                LabeledContent("Average moving speed", value: rideSpeed(totals.averageMovingSpeed, unit))
                if let fastest = rides.filter({ $0.topSpeed != nil }).max(by: { $0.topSpeed ?? 0 < $1.topSpeed ?? 0 }) {
                    NavigationLink {
                        RideDetailView(ride: fastest, rides: rides, history: history, play: play)
                    } label: {
                        LabeledContent {
                            Text(rideSpeed(fastest.topSpeed, unit))
                        } label: {
                            Text("Top GPS speed")
                            Text(fastest.name ?? fastest.startedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                } else {
                    LabeledContent("Top GPS speed", value: rideSpeed(nil, unit))
                }
                if moreGraphsUnlocked, let totalClimb {
                    LabeledContent("Climbed", value: rideHeight(totalClimb, unit))
                }
                if totals.rideCount > 0 {
                    LabeledContent("Average ride", value: rideDistance(totals.distance / Double(totals.rideCount), unit))
                }
                if let longest = totals.longestRide {
                    NavigationLink {
                        RideDetailView(ride: longest, rides: rides, history: history, play: play)
                    } label: {
                        LabeledContent {
                            Text(rideDistance(longest.distance, unit))
                        } label: {
                            Text("Longest ride")
                            Text(longest.name ?? longest.startedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
            }
            Section("Distance by week") {
                Chart(weeks) { week in
                    BarMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value(unit.rawValue, unit.distance(week.distance)))
                        .foregroundStyle(Color.teal)
                }
                .chartYAxisLabel(unit.rawValue)
                .frame(height: 200)
                .padding(.vertical, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Distance ridden each week for the last \(Self.weekCount) weeks")
                .accessibilityValue(weeks.map { "\($0.start.formatted(date: .abbreviated, time: .omitted)), \(rideDistance($0.distance, unit))" }
                    .joined(separator: "; "))
                LabeledContent("This week", value: rideDistance(weeks.last?.distance ?? 0, unit))
                LabeledContent("Last \(Self.weekCount) weeks", value: rideDistance(weeks.reduce(0) { $0 + $1.distance }, unit))
                LabeledContent("This year", value: rideDistance(RideTotals.yearDistance(of: rides, through: .now), unit))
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
                            Text(rideSpeed(song.averageSpeed, unit))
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
