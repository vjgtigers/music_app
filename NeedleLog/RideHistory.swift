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
}

extension MotorcycleRide {
    func musicPlays(from plays: [ListeningPlay], through date: Date) -> [RideMusicPlay] {
        let end = endedAt ?? date
        return plays.compactMap { play in
            guard let details = play.details else { return nil }
            let listened = details.segments.reduce(0.0) { total, segment in
                let overlapStart = max(startedAt, segment.startedAt)
                let overlapEnd = min(end, segment.endedAt)
                let elapsed = segment.endedAt.timeIntervalSince(segment.startedAt)
                guard elapsed > 0, overlapStart < overlapEnd else { return total }
                let mediaSeconds = segment.endPosition - segment.startPosition
                return total + mediaSeconds * (overlapEnd.timeIntervalSince(overlapStart) / elapsed)
            }
            guard listened > 0 else { return nil }
            return RideMusicPlay(id: play.id, trackID: play.trackID, seconds: listened)
        }
    }
}
