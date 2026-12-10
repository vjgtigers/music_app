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

/// A change in speed between two GPS fixes. Positive values are speeding up; negative values are braking.
struct RideAccelerationSample {
    /// From the earlier fix to the later one.
    let interval: DateInterval
    /// In meters per second squared.
    let acceleration: Double

    /// The middle of the interval, where the value is placed in time.
    var time: Date { interval.start.addingTimeInterval(interval.duration / 2) }
}

struct RideAccelerationSummary {
    /// How many values were measured; zero means there wasn't enough GPS speed data.
    let readingCount: Int
    let hardestBraking: RideAccelerationSample?
    let hardestAcceleration: RideAccelerationSample?
    let hardBrakingCount: Int
    let hardAccelerationCount: Int
}

/// Acceleration and braking worked out from the GPS speed saved with each fix. It needs no other sensors, so it
/// also covers rides recorded before it existed.
///
/// GPS gives about one speed a second, and subtracting two speeds adds their errors together, so each value is
/// measured across at least `window` seconds. That keeps the values steady, but a short, sharp stop reads lower
/// than its peak.
struct RideAcceleration {
    static let gravity = 9.80665
    /// The shortest span each value is measured across.
    static let window: TimeInterval = 3
    /// Speeds further apart than this aren't compared, so a gap in GPS speed starts a new stretch.
    static let maximumFixSpacing: TimeInterval = 3
    /// Speeding up or braking at least this hard, about 6.6 mph each second, counts as hard.
    static let hardThreshold = 0.3 * gravity
    /// Averaged over three seconds, a motorcycle doesn't brake or speed up harder than this, so larger values
    /// come from GPS speed errors and are left out.
    static let plausibleLimit = 1.2 * gravity

    /// In time order.
    let samples: [RideAccelerationSample]

    init(ride: MotorcycleRide) {
        // Group the fixes with usable speeds into stretches without gaps.
        var stretches: [[(time: Date, speed: Double)]] = []
        var previousTime: Date?
        for point in ride.points {
            guard let speed = point.speed, (0...MotorcycleRide.maximumSpeed).contains(speed) else { continue }
            if previousTime.map({ point.time.timeIntervalSince($0) > Self.maximumFixSpacing }) ?? true {
                stretches.append([])
            }
            stretches[stretches.count - 1].append((point.time, speed))
            previousTime = point.time
        }

        // Compare each speed with the first one at least `window` seconds later in the same stretch.
        var samples: [RideAccelerationSample] = []
        for stretch in stretches {
            var later = 0
            for (index, start) in stretch.enumerated() {
                later = max(later, index + 1)
                while later < stretch.count, stretch[later].time.timeIntervalSince(start.time) < Self.window { later += 1 }
                guard later < stretch.count else { break }
                let end = stretch[later]
                let acceleration = (end.speed - start.speed) / end.time.timeIntervalSince(start.time)
                guard abs(acceleration) <= Self.plausibleLimit else { continue }
                samples.append(RideAccelerationSample(interval: DateInterval(start: start.time, end: end.time),
                                                      acceleration: acceleration))
            }
        }
        self.samples = samples
    }

    /// The hardest braking and acceleration among the values `includes` accepts, and how many times each was hard.
    func summary(where includes: (RideAccelerationSample) -> Bool = { _ in true }) -> RideAccelerationSummary {
        var readingCount = 0
        var hardestBraking: RideAccelerationSample?
        var hardestAcceleration: RideAccelerationSample?
        var brakingCount = 0
        var accelerationCount = 0
        var previous: RideAccelerationSample?
        for sample in samples where includes(sample) {
            readingCount += 1
            if sample.acceleration < min(0, hardestBraking?.acceleration ?? 0) { hardestBraking = sample }
            if sample.acceleration > max(0, hardestAcceleration?.acceleration ?? 0) { hardestAcceleration = sample }

            // Overlapping values come from the same stretch of riding, so one hard stop or pull away counts once.
            let continues = previous.map { sample.interval.start <= $0.interval.end } ?? false
            let wasBraking = continues && (previous?.acceleration ?? 0) <= -Self.hardThreshold
            let wasAccelerating = continues && (previous?.acceleration ?? 0) >= Self.hardThreshold
            if sample.acceleration <= -Self.hardThreshold && !wasBraking { brakingCount += 1 }
            if sample.acceleration >= Self.hardThreshold && !wasAccelerating { accelerationCount += 1 }
            previous = sample
        }
        return RideAccelerationSummary(readingCount: readingCount, hardestBraking: hardestBraking,
                                       hardestAcceleration: hardestAcceleration,
                                       hardBrakingCount: brakingCount, hardAccelerationCount: accelerationCount)
    }

    /// The value measured around `time`, or nil when no GPS speeds span it.
    func acceleration(at time: Date) -> Double? {
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let index = lower + (upper - lower) / 2
            if samples[index].time < time { lower = index + 1 } else { upper = index }
        }
        // The values centered just before and just after `time`; use the closer one that spans it.
        return [lower - 1, lower]
            .filter { samples.indices.contains($0) && samples[$0].interval.contains(time) }
            .min { abs(samples[$0].time.timeIntervalSince(time)) < abs(samples[$1].time.timeIntervalSince(time)) }
            .map { samples[$0].acceleration }
    }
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
