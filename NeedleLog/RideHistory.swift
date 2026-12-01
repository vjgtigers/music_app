import Foundation

struct RidePoint: Codable, Equatable {
    let time: Date
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    let speed: Double?

    func distance(to point: Self) -> Double {
        let radians = Double.pi / 180
        let latitudeDifference = (point.latitude - latitude) * radians
        let longitudeDifference = (point.longitude - longitude) * radians
        let a = pow(sin(latitudeDifference / 2), 2)
            + cos(latitude * radians) * cos(point.latitude * radians) * pow(sin(longitudeDifference / 2), 2)
        return 12_742_000 * asin(sqrt(max(0, min(1, a))))
    }
}

struct MotorcycleRide: Identifiable, Codable, Equatable {
    static let maximumFixGap: TimeInterval = 30
    static let maximumSpeed = 100.0

    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    private(set) var points: [RidePoint] = []
    private(set) var distance = 0.0
    private(set) var movingTime: TimeInterval = 0
    private(set) var topSpeed: Double?

    init(startedAt: Date = .now) {
        id = UUID()
        self.startedAt = startedAt
    }

    var lastRecordedAt: Date { points.last?.time ?? startedAt }

    func elapsed(through date: Date) -> TimeInterval {
        max(0, (endedAt ?? date).timeIntervalSince(startedAt))
    }

    var averageMovingSpeed: Double? { movingTime > 0 ? distance / movingTime : nil }

    @discardableResult
    mutating func append(_ point: RidePoint) -> Bool {
        guard endedAt == nil, point.time >= startedAt,
              (-90...90).contains(point.latitude), (-180...180).contains(point.longitude),
              (0...50).contains(point.horizontalAccuracy) else { return false }

        let measuredSpeed = point.speed.flatMap { (0...Self.maximumSpeed).contains($0) ? $0 : nil }
        if let previous = points.last {
            let gap = point.time.timeIntervalSince(previous.time)
            guard gap > 0 else { return false }
            if gap <= Self.maximumFixGap {
                let step = previous.distance(to: point)
                let uncertainty = max(previous.horizontalAccuracy, point.horizontalAccuracy)
                guard step <= Self.maximumSpeed * gap + uncertainty else { return false }

                let averageSpeed = step / gap
                let moving = measuredSpeed.map { $0 >= 1.4 } ?? (averageSpeed >= 1.4)
                if moving {
                    movingTime += gap
                    if step >= max(2, min(8, uncertainty / 3)) { distance += step }
                }
            }
        }

        if let measuredSpeed { topSpeed = max(topSpeed ?? 0, measuredSpeed) }
        points.append(point)
        return true
    }
}

struct RideMusicPlay: Identifiable {
    let id: UUID
    let trackID: UUID
    let seconds: TimeInterval
    let windows: [DateInterval]
}

struct RideSong: Identifiable {
    let id: UUID
    let plays: [RideMusicPlay]

    var seconds: TimeInterval { plays.reduce(0) { $0 + $1.seconds } }
    var windows: [DateInterval] { plays.flatMap(\.windows).sorted { $0.start < $1.start } }
}

struct RideRouteSection {
    let pointIndex: Int
    let startFraction: Double
    let endFraction: Double
}

struct RideSpeedComparison {
    let routeSections: [RideRouteSection]
    let matchedRouteSeconds: TimeInterval
    let movingSecondsDuringSong: TimeInterval
    let movingSecondsElsewhere: TimeInterval
    let averageDuringSong: Double?
    let averageElsewhere: Double?
}

extension MotorcycleRide {
    func musicPlays(from plays: [ListeningPlay], through date: Date) -> [RideMusicPlay] {
        let end = endedAt ?? date
        return plays.compactMap { play in
            guard let details = play.details else { return nil }
            var listened = 0.0
            var windows: [DateInterval] = []
            for segment in details.segments {
                let overlapStart = max(startedAt, segment.startedAt)
                let overlapEnd = min(end, segment.endedAt)
                let elapsed = segment.endedAt.timeIntervalSince(segment.startedAt)
                let mediaSeconds = segment.endPosition - segment.startPosition
                guard elapsed > 0, mediaSeconds > 0, overlapStart < overlapEnd else { continue }
                let window = DateInterval(start: overlapStart, end: overlapEnd)
                windows.append(window)
                listened += mediaSeconds * window.duration / elapsed
            }
            guard listened > 0 else { return nil }
            return RideMusicPlay(id: play.id, trackID: play.trackID, seconds: listened, windows: windows)
        }
    }

    func musicTracks(from plays: [ListeningPlay], through date: Date) -> [RideSong] {
        Dictionary(grouping: musicPlays(from: plays, through: date), by: \.trackID)
            .map { RideSong(id: $0.key, plays: $0.value) }
            .sorted { $0.seconds == $1.seconds ? $0.id.uuidString < $1.id.uuidString : $0.seconds > $1.seconds }
    }

    func compareSpeed(during windows: [DateInterval]) -> RideSpeedComparison {
        let windows = Self.merge(windows)
        var sections: [RideRouteSection] = []
        var routeSeconds = 0.0
        var totalMoving = 0.0
        var totalSpeedIntegral = 0.0
        var songMoving = 0.0
        var songSpeedIntegral = 0.0
        var firstWindow = 0

        for index in points.indices.dropLast() {
            let start = points[index]
            let end = points[index + 1]
            let gap = end.time.timeIntervalSince(start.time)
            guard gap > 0, gap <= Self.maximumFixGap else { continue }

            // Use recorded moving speeds at both ends of a short GPS interval.
            let firstSpeed = start.speed ?? 0
            let lastSpeed = end.speed ?? 0
            let movingRange = 1.4...Self.maximumSpeed
            let usableSpeed = gap <= 10 && movingRange.contains(firstSpeed) && movingRange.contains(lastSpeed)
            if usableSpeed {
                totalMoving += gap
                totalSpeedIntegral += gap * (firstSpeed + lastSpeed) / 2
            }

            while firstWindow < windows.count && windows[firstWindow].end <= start.time { firstWindow += 1 }
            var windowIndex = firstWindow
            while windowIndex < windows.count && windows[windowIndex].start < end.time {
                let window = windows[windowIndex]
                let from = max(start.time, window.start)
                let to = min(end.time, window.end)
                if to > from {
                    let fractionFrom = from.timeIntervalSince(start.time) / gap
                    let fractionTo = to.timeIntervalSince(start.time) / gap
                    let seconds = to.timeIntervalSince(from)
                    sections.append(RideRouteSection(pointIndex: index, startFraction: fractionFrom, endFraction: fractionTo))
                    routeSeconds += seconds
                    if usableSpeed {
                        let middle = (fractionFrom + fractionTo) / 2
                        songMoving += seconds
                        songSpeedIntegral += seconds * (firstSpeed + (lastSpeed - firstSpeed) * middle)
                    }
                }
                windowIndex += 1
            }
        }

        let otherMoving = max(0, totalMoving - songMoving)
        return RideSpeedComparison(
            routeSections: sections, matchedRouteSeconds: routeSeconds, movingSecondsDuringSong: songMoving,
            movingSecondsElsewhere: otherMoving, averageDuringSong: songMoving > 0 ? songSpeedIntegral / songMoving : nil,
            averageElsewhere: otherMoving > 0.000001 ? max(0, totalSpeedIntegral - songSpeedIntegral) / otherMoving : nil
        )
    }

    private static func merge(_ windows: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for window in windows.sorted(by: { $0.start < $1.start }) where window.duration > 0 {
            if let last = merged.last, window.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, window.end))
            } else {
                merged.append(window)
            }
        }
        return merged
    }
}
