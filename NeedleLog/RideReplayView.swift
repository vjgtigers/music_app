import SwiftUI

struct RideReplayView: View {
    @Environment(\.distanceUnit) private var unit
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
                    LabeledContent("GPS speed", value: rideSpeed(location?.speed, unit))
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
    @Environment(\.distanceUnit) private var unit
    let runs: [[ReplaySpeedPoint]]
    let duration: TimeInterval
    let offset: TimeInterval

    var body: some View {
        let peak = runs.joined().map(\.speed).max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            Text("GPS speed · up to \(rideSpeed(peak, unit))").font(.caption).foregroundStyle(.secondary)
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
