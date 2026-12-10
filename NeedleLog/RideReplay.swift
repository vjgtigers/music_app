import Foundation

struct ReplayRoutePosition {
    let pointIndex: Int
    let fraction: Double
    let speed: Double?
}

struct ReplaySong {
    let trackID: UUID
    let position: TimeInterval
}

struct ReplayAction: Identifiable {
    let id: String
    let trackID: UUID
    let title: String
    let offset: TimeInterval
    let seekDistance: TimeInterval?
}

struct ReplaySpeedPoint {
    let offset: TimeInterval
    let speed: Double
}

struct RideReplay {
    let ride: MotorcycleRide
    let tracks: [UUID: Track]
    let actions: [ReplayAction]
    let speedRuns: [[ReplaySpeedPoint]]
    private let songs: [(trackID: UUID, segment: ListenedSegment)]
    private let accelerations: RideAcceleration

    init(ride: MotorcycleRide, history: LibrarySnapshot) {
        self.ride = ride
        tracks = Dictionary(uniqueKeysWithValues: history.tracks.map { ($0.id, $0) })
        let end = ride.endedAt ?? ride.lastRecordedAt
        var windows: [(trackID: UUID, segment: ListenedSegment)] = []
        var cues: [ReplayAction] = []
        for play in history.plays {
            guard let details = play.details, details.requestedAt <= end, details.lastRecordedAt >= ride.startedAt else { continue }
            for segment in details.segments where segment.startedAt < end && segment.endedAt > ride.startedAt {
                windows.append((play.trackID, segment))
            }
            for (index, event) in details.events.enumerated() where event.time >= ride.startedAt && event.time <= end {
                let offset = event.time.timeIntervalSince(ride.startedAt)
                if let cue = Self.action(event, play: play, index: index, offset: offset) { cues.append(cue) }
            }
        }
        songs = windows.sorted { $0.segment.startedAt < $1.segment.startedAt }
        actions = cues.sorted { $0.offset < $1.offset }
        speedRuns = Self.chartData(ride)
        accelerations = RideAcceleration(ride: ride)
    }

    var duration: TimeInterval { ride.elapsed(through: ride.lastRecordedAt) }

    /// Acceleration from GPS speed changes around `offset`; negative is braking.
    func acceleration(at offset: TimeInterval) -> Double? {
        accelerations.acceleration(at: ride.startedAt.addingTimeInterval(offset))
    }

    func location(at offset: TimeInterval) -> ReplayRoutePosition? {
        let time = ride.startedAt.addingTimeInterval(offset)
        let points = ride.points
        var lower = 0
        var upper = points.count
        while lower < upper {
            let index = lower + (upper - lower) / 2
            if points[index].time < time { lower = index + 1 } else { upper = index }
        }
        guard lower < points.count else { return nil }
        let after = points[lower]
        if after.time == time {
            return ReplayRoutePosition(pointIndex: lower, fraction: 0, speed: Self.speed(after))
        }
        guard lower > 0 else { return nil }
        let before = points[lower - 1]
        let gap = after.time.timeIntervalSince(before.time)
        guard gap > 0, gap <= MotorcycleRide.maximumFixGap else { return nil }
        let fraction = time.timeIntervalSince(before.time) / gap
        var speed: Double?
        if gap <= 10, let first = Self.speed(before), let last = Self.speed(after) {
            speed = first + (last - first) * fraction
        }
        return ReplayRoutePosition(pointIndex: lower - 1, fraction: fraction, speed: speed)
    }

    func song(at offset: TimeInterval) -> ReplaySong? {
        let time = ride.startedAt.addingTimeInterval(offset)
        guard let match = songs.last(where: { $0.segment.startedAt <= time && $0.segment.endedAt > time }) else { return nil }
        let segment = match.segment
        let fraction = time.timeIntervalSince(segment.startedAt) / segment.endedAt.timeIntervalSince(segment.startedAt)
        return ReplaySong(trackID: match.trackID, position: segment.startPosition + (segment.endPosition - segment.startPosition) * fraction)
    }

    private static func action(_ event: ListeningEvent, play: ListeningPlay, index: Int, offset: TimeInterval) -> ReplayAction? {
        let title: String
        var distance: TimeInterval?
        switch event.kind {
        case .started: title = "Started"
        case .paused: title = "Paused"
        case .resumed: title = "Resumed"
        case .ended where event.cause?.isSkip == true: title = "Skipped"
        case .seekCompleted:
            guard let destination = event.destination, destination != event.position else { return nil }
            title = destination < event.position ? "Rewound" : "Sought forward"
            distance = abs(destination - event.position)
        default: return nil
        }
        return ReplayAction(id: "\(play.id.uuidString)-\(index)", trackID: play.trackID, title: title, offset: offset, seekDistance: distance)
    }

    private static func speed(_ point: RidePoint) -> Double? {
        point.speed.flatMap { (0...MotorcycleRide.maximumSpeed).contains($0) ? $0 : nil }
    }

    /// Long rides are thinned to about this many speed readings, to keep the speed charts quick to draw.
    private static let chartPointLimit = 1_000

    /// GPS speeds for the speed charts, split where the GPS speed stops for more than 10 seconds.
    private static func chartData(_ ride: MotorcycleRide) -> [[ReplaySpeedPoint]] {
        var runs: [[ReplaySpeedPoint]] = []
        var previous: Date?
        for point in ride.points {
            guard let speed = speed(point) else {
                previous = nil
                continue
            }
            if previous.map({ point.time.timeIntervalSince($0) > 10 }) ?? true { runs.append([]) }
            runs[runs.count - 1].append(ReplaySpeedPoint(offset: point.time.timeIntervalSince(ride.startedAt), speed: speed))
            previous = point.time
        }
        // Thinning keeps the slowest and fastest reading of each group, so the charts still reach the ride's top
        // speed. Keeping every so many readings instead could skip it, and the chart then read a little low.
        let groupSize = 2 * ride.points.count / chartPointLimit
        guard groupSize > 2 else { return runs }
        return runs.map { run in
            var kept: Set<Int> = [0, run.count - 1]
            for start in stride(from: 0, to: run.count, by: groupSize) {
                let group = start..<min(start + groupSize, run.count)
                if let slowest = group.min(by: { run[$0].speed < run[$1].speed }) { kept.insert(slowest) }
                if let fastest = group.max(by: { run[$0].speed < run[$1].speed }) { kept.insert(fastest) }
            }
            return kept.sorted().map { run[$0] }
        }
    }
}
