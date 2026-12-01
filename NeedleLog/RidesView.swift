import SwiftUI
import UIKit

struct RidesView: View {
    @ObservedObject var recorder: RideRecorder
    let library: MusicLibrary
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
                            RideDetailView(ride: ride, library: library)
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
            }
            .navigationTitle("Rides")
        }
    }
}

private struct RideDetailView: View {
    let ride: MotorcycleRide
    @ObservedObject var library: MusicLibrary

    var body: some View {
        let music = ride.musicPlays(from: library.snapshot.plays, through: ride.lastRecordedAt)
        let tracks = Dictionary(uniqueKeysWithValues: library.snapshot.tracks.map { ($0.id, $0) })
        List {
            if ride.points.count > 1 {
                Section("Route") {
                    RideTrace(points: ride.points).frame(height: 180)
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
            Section("Music during the ride") {
                let total = music.reduce(0.0) { $0 + $1.seconds }
                LabeledContent("Time played", value: playbackTime(total))
                if music.isEmpty { Text("No recorded listening during this ride.").foregroundStyle(.secondary) }
                ForEach(music) { play in
                    LabeledContent(tracks[play.trackID]?.title ?? "Unknown track", value: playbackTime(play.seconds))
                }
            }
        }
        .navigationTitle(ride.startedAt.formatted(date: .abbreviated, time: .omitted))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RideTrace: View {
    let points: [RidePoint]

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
            var path = Path()
            for (index, point) in plotted.enumerated() {
                let screen = CGPoint(x: size.width / 2 + (point.x - (minX + maxX) / 2) * scale,
                                     y: size.height / 2 + (point.y - (minY + maxY) / 2) * scale)
                if index == 0 || points[index].time.timeIntervalSince(points[index - 1].time) > MotorcycleRide.maximumFixGap {
                    path.move(to: screen)
                } else {
                    path.addLine(to: screen)
                }
            }
            context.stroke(path, with: .color(.teal), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .accessibilityLabel("Recorded route outline")
    }
}

private func rideDistance(_ meters: Double) -> String {
    (meters / 1_609.344).formatted(.number.precision(.fractionLength(2))) + " mi"
}

private func rideSpeed(_ metersPerSecond: Double?) -> String {
    guard let metersPerSecond else { return "Unavailable" }
    return (metersPerSecond * 3_600 / 1_609.344).formatted(.number.precision(.fractionLength(1))) + " mph"
}
