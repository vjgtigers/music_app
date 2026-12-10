import Charts
import SwiftUI

/// Speed through the ride over shaded bands for the songs that played. Tapping shows the song and speed at that time.
struct SpeedSongsChart: View {
    let data: RideGraphData
    @State private var selectedMinute: Double?

    private var unit: DistanceUnit { data.unit }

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
                    LineMark(x: .value("Minutes", point.minutes), y: .value(unit.speedSymbol, point.value),
                             series: .value("Run", point.run))
                        .foregroundStyle(Color.primary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                ForEach(data.songMarkers) { action in
                    PointMark(x: .value("Minutes", action.offset / 60), y: .value(unit.speedSymbol, 0.0))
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
            .chartYAxisLabel(unit.speedSymbol)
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
            .accessibilityValue("Top speed \(Int(peak.rounded())) \(unit.speedSymbol), \(data.songs.count) songs")

            Text(selection)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private var selection: String {
        guard let selectedMinute else { return "Tap the graph to see the song and speed at that moment." }
        let offset = selectedMinute * 60
        let speed = data.replay.location(at: offset)?.speed.map { rideSpeed($0, unit) } ?? "No GPS speed"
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
struct MusicTimelineChart: View {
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
struct SongComparisonChart: View {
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
struct ColorScaleLegend: View {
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

struct SpeedBandChart: View {
    let bands: [RideGraphData.SpeedBand]
    let unit: DistanceUnit

    var body: some View {
        Chart(bands) { band in
            BarMark(x: .value(unit.speedSymbol, band.id), y: .value("Minutes", band.seconds / 60))
                .foregroundStyle(Color.teal)
                .annotation(position: .top) {
                    Text(playbackTime(band.seconds)).font(.caption2).foregroundStyle(.secondary)
                }
        }
        .chartXAxisLabel(unit.speedSymbol)
        .chartYAxisLabel("Minutes")
        .frame(height: 200)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time at each speed")
        .accessibilityValue(bands.map { "\($0.id) \(unit.speedSymbol), \(playbackTime($0.seconds))" }.joined(separator: "; "))
    }
}

/// Each stop as a bar at the time it started, as tall as it lasted.
struct StopsChart: View {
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
struct CorneringChart: View {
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
struct LeanChart: View {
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

struct ElevationChart: View {
    let data: RideGraphData

    var body: some View {
        Chart(data.elevation) { point in
            LineMark(x: .value("Minutes", point.minutes), y: .value(data.unit.heightName, data.unit.height(point.value)),
                     series: .value("Run", point.run))
                .foregroundStyle(Color.green)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXScale(domain: 0...data.durationMinutes)
        .chartXAxisLabel("Minutes into the ride")
        .chartYAxisLabel(data.unit.heightName)
        .frame(height: 200)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Elevation through the ride")
    }
}

/// Acceleration and braking through a ride, in g, filled teal above zero and orange below.
struct GForceChart: View {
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
