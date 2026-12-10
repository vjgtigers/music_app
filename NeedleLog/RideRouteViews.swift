import MapKit
import SwiftUI

/// The ride's route on a map, with where it started and finished. It opens as a sheet so the mini-player and tab bar
/// don't cover the map's controls.
struct RideMapSheet: View {
    @Environment(\.distanceUnit) private var unit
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
                    Marker(rideSpeed(topSpeed, unit), systemImage: "gauge.with.needle", coordinate: Self.coordinate(fastest))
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

/// A graph's measure drawn along a ride's route on the map.
struct RouteMapOverlay: Identifiable {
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

struct RouteMapKey: Equatable {
    let name: String
    let color: Color
}

struct RouteMapMarker {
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

/// A small drawing of a ride's route for the ride list. The list updates with every GPS fix while a ride records, so
/// the drawing compares only its ride and point count, and isn't redrawn for saved rides that didn't change.
struct RideThumbnail: View, Equatable {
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

struct RideTrace: View {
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
