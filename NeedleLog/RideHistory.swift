import Foundation

struct RidePoint: Codable, Equatable {
    let time: Date
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    let speed: Double?
    /// Meters above sea level. Rides recorded before altitude was saved don't have it.
    var altitude: Double? = nil

    /// The GPS speed, unless it's faster than a motorcycle can go.
    var usableSpeed: Double? { speed.flatMap { (0...MotorcycleRide.maximumSpeed).contains($0) ? $0 : nil } }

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
    /// A name given to the ride. Without one, the ride is shown by its date.
    var name: String? = nil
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

/// A stretch of a route drawn in one color on a map.
struct RouteRun: Equatable {
    /// An index into the map's colors, or nil for gray.
    let level: Int?
    /// The first and last of the ride's points it joins.
    let points: ClosedRange<Int>
}

extension MotorcycleRide {
    /// Joins neighboring stretches between fixes that share a color level, so a map draws a few lines rather than
    /// one per fix. A long ride is first cut into at most about `maximumRuns` pieces, each taking the level of its
    /// middle stretch. GPS gaps end a run, so no line crosses them.
    /// - Parameter legLevels: A level for each stretch between neighboring fixes.
    func routeRuns(legLevels: [Int?], maximumRuns: Int = 600) -> [RouteRun] {
        let legCount = points.count - 1
        guard legCount > 0, legLevels.count == legCount, maximumRuns > 0 else { return [] }
        func isGap(_ leg: Int) -> Bool { points[leg + 1].time.timeIntervalSince(points[leg].time) > Self.maximumFixGap }
        let piece = max(1, Int((Double(legCount) / Double(maximumRuns)).rounded(.up)))
        var runs: [RouteRun] = []
        var leg = 0
        while leg < legCount {
            guard !isGap(leg) else {
                leg += 1
                continue
            }
            var end = leg + 1
            while end < legCount, end - leg < piece, !isGap(end) { end += 1 }
            let level = legLevels[(leg + end - 1) / 2]
            if let last = runs.last, last.level == level, last.points.upperBound == leg {
                runs[runs.count - 1] = RouteRun(level: level, points: last.points.lowerBound...end)
            } else {
                runs.append(RouteRun(level: level, points: leg...end))
            }
            leg = end
        }
        return runs
    }

    /// The fix closest in time to `date`, for putting a moment of the ride on a map.
    func pointIndex(nearest date: Date) -> Int? {
        guard !points.isEmpty else { return nil }
        var low = 0, high = points.count - 1
        while low < high {
            let middle = (low + high) / 2
            if points[middle].time < date { low = middle + 1 } else { high = middle }
        }
        // `low` is the first fix at or after `date`, unless every fix is earlier; the one before may be closer.
        if low > 0, date.timeIntervalSince(points[low - 1].time) <= points[low].time.timeIntervalSince(date) { return low - 1 }
        return low
    }
}

/// Totals across saved rides.
struct RideTotals {
    /// The distance ridden in one week.
    struct Week: Identifiable {
        let start: Date
        let distance: Double

        var id: Date { start }
    }

    let rideCount: Int
    let distance: Double
    let movingTime: TimeInterval
    let topSpeed: Double?
    /// The ride that covered the most distance.
    let longestRide: MotorcycleRide?

    init(rides: [MotorcycleRide]) {
        rideCount = rides.count
        distance = rides.reduce(0) { $0 + $1.distance }
        movingTime = rides.reduce(0) { $0 + $1.movingTime }
        topSpeed = rides.compactMap(\.topSpeed).max()
        longestRide = rides.max { $0.distance < $1.distance }
    }

    var averageMovingSpeed: Double? { movingTime > 0 ? distance / movingTime : nil }

    /// The distance ridden in each of the `count` weeks up to and including the one holding `date`, oldest first.
    /// Each ride counts toward the week it started in.
    static func weeklyDistance(of rides: [MotorcycleRide], weeks count: Int, through date: Date,
                               calendar: Calendar = .current) -> [Week] {
        guard count > 0, let thisWeek = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [] }
        let starts = (0..<count).reversed().compactMap { calendar.date(byAdding: .weekOfYear, value: -$0, to: thisWeek) }
        var distances = Dictionary(uniqueKeysWithValues: starts.map { ($0, 0.0) })
        for ride in rides {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: ride.startedAt)?.start,
                  distances[week] != nil else { continue }
            distances[week, default: 0] += ride.distance
        }
        return starts.map { Week(start: $0, distance: distances[$0] ?? 0) }
    }

    /// The distance of the rides that started in the calendar year holding `date`.
    static func yearDistance(of rides: [MotorcycleRide], through date: Date, calendar: Calendar = .current) -> Double {
        guard let year = calendar.dateInterval(of: .year, for: date) else { return 0 }
        return rides.filter { year.contains($0.startedAt) }.reduce(0) { $0 + $1.distance }
    }
}

/// A song's average moving speed across every ride it played on.
struct RideSongSpeed: Identifiable {
    /// The song's track ID.
    let id: UUID
    let averageSpeed: Double
    /// Moving GPS time while the song played, which the average is weighted by.
    let movingSeconds: TimeInterval
    let rideCount: Int

    /// Songs' average moving speed across rides, fastest first. Songs with less than `minimumSeconds` of moving GPS
    /// time while playing are left out, since a few seconds say little.
    static func ranked(rides: [MotorcycleRide], plays: [ListeningPlay], minimumSeconds: TimeInterval = 60) -> [Self] {
        var totals: [UUID: (speedSeconds: Double, seconds: Double, rides: Int)] = [:]
        for ride in rides {
            for song in ride.musicTracks(from: plays, through: ride.lastRecordedAt) {
                let comparison = ride.compareSpeed(during: song.windows)
                guard let average = comparison.averageDuringSong, comparison.movingSecondsDuringSong > 0 else { continue }
                var entry = totals[song.id] ?? (0, 0, 0)
                entry.speedSeconds += average * comparison.movingSecondsDuringSong
                entry.seconds += comparison.movingSecondsDuringSong
                entry.rides += 1
                totals[song.id] = entry
            }
        }
        return totals.compactMap { id, entry in
            guard entry.seconds >= minimumSeconds else { return nil }
            return Self(id: id, averageSpeed: entry.speedSeconds / entry.seconds, movingSeconds: entry.seconds, rideCount: entry.rides)
        }
        .sorted { $0.averageSpeed == $1.averageSpeed ? $0.id.uuidString < $1.id.uuidString : $0.averageSpeed > $1.averageSpeed }
    }
}

/// How hard the ride was turning at one GPS fix.
struct RideCorneringSample {
    let time: Date
    /// Sideways acceleration in meters per second squared; positive turns right and negative turns left.
    let lateral: Double

    /// The lean that balances `lateral`, in degrees; positive leans right.
    var leanAngle: Double { atan(lateral / RideAcceleration.gravity) * 180 / .pi }
}

/// Cornering estimated from GPS alone: how fast the direction of travel turns, times the speed. It needs no other
/// sensors, so it also covers rides recorded before it existed.
///
/// GPS gives about one position a second, so each direction of travel is measured across at least `span` seconds.
/// That keeps small position errors from swinging it, but it smooths the sharpest part of a tight corner.
struct RideCornering {
    /// The shortest stretch each direction of travel is measured across, on each side of a fix.
    static let span: TimeInterval = 2
    /// Below about 11 mph, small GPS position errors swing the direction of travel too much.
    static let minimumSpeed = 5.0
    /// Turns that balance at least this lean count as corners.
    static let cornerLean = 8.0
    static let cornerThreshold = tan(cornerLean * .pi / 180) * RideAcceleration.gravity

    /// In time order.
    let samples: [RideCorneringSample]
    /// The hardest sample of each corner, in time order. A corner needs two samples in a row past
    /// `cornerThreshold`, turning the same way, which leaves out most single GPS errors and quick lane changes.
    let corners: [RideCorneringSample]

    init(ride: MotorcycleRide) {
        let points = ride.points
        var samples: [RideCorneringSample] = []
        for (index, point) in points.enumerated() {
            guard let speed = point.usableSpeed, speed >= Self.minimumSpeed,
                  let before = Self.neighbor(of: index, in: points, step: -1),
                  let after = Self.neighbor(of: index, in: points, step: 1) else { continue }
            let incoming = Self.offset(from: points[before], to: point)
            let outgoing = Self.offset(from: point, to: points[after])
            guard hypot(incoming.east, incoming.north) >= 5, hypot(outgoing.east, outgoing.north) >= 5 else { continue }
            // The angle from the incoming direction to the outgoing one, positive when turning clockwise, to the right.
            let turn = atan2(incoming.north * outgoing.east - incoming.east * outgoing.north,
                             incoming.east * outgoing.east + incoming.north * outgoing.north)
            // Each direction is the one halfway along its stretch, so the two are this far apart in time.
            let seconds = points[after].time.timeIntervalSince(points[before].time) / 2
            let lateral = speed * turn / seconds
            // Larger values come from GPS position errors, as with acceleration.
            guard abs(lateral) <= RideAcceleration.plausibleLimit else { continue }
            samples.append(RideCorneringSample(time: point.time, lateral: lateral))
        }
        self.samples = samples

        var corners: [RideCorneringSample] = []
        var turn: [RideCorneringSample] = []
        func finishTurn() {
            if turn.count >= 2, let peak = turn.max(by: { abs($0.lateral) < abs($1.lateral) }) { corners.append(peak) }
            turn = []
        }
        for sample in samples {
            guard abs(sample.lateral) >= Self.cornerThreshold else {
                finishTurn()
                continue
            }
            if let last = turn.last, sample.time.timeIntervalSince(last.time) > RideAcceleration.maximumFixSpacing
                || (last.lateral > 0) != (sample.lateral > 0) {
                finishTurn()
            }
            turn.append(sample)
        }
        finishTurn()
        self.corners = corners
    }

    /// The first fix at least `span` seconds before (`step` -1) or after (`step` 1) the one at `index`, without
    /// crossing a gap in GPS.
    private static func neighbor(of index: Int, in points: [RidePoint], step: Int) -> Int? {
        var current = index
        while true {
            let next = current + step
            guard points.indices.contains(next),
                  abs(points[next].time.timeIntervalSince(points[current].time)) <= RideAcceleration.maximumFixSpacing
            else { return nil }
            if abs(points[next].time.timeIntervalSince(points[index].time)) >= span { return next }
            current = next
        }
    }

    /// Meters east and north from one fix to another, treating the ground between them as flat.
    private static func offset(from start: RidePoint, to end: RidePoint) -> (east: Double, north: Double) {
        let metersPerDegree = 6_371_000 * Double.pi / 180
        var longitude = end.longitude - start.longitude
        if longitude > 180 { longitude -= 360 }
        if longitude < -180 { longitude += 360 }
        return (longitude * metersPerDegree * cos(start.latitude * .pi / 180),
                (end.latitude - start.latitude) * metersPerDegree)
    }
}

extension MotorcycleRide {
    /// Below this speed, about 3 mph, the ride counts as stopped. Moving time uses the same speed.
    static let stoppedSpeed = 1.4
    /// GPS speeds further apart than this aren't joined, so the speed between them is unknown.
    static let maximumSpeedGap: TimeInterval = 10

    /// The average of the GPS speeds at both ends of the stretch from fix `index` to the next one, or nil when
    /// either is missing or they're more than `maximumSpeedGap` apart.
    func speed(afterFix index: Int) -> Double? {
        guard points.indices.contains(index + 1) else { return nil }
        let start = points[index]
        let end = points[index + 1]
        let gap = end.time.timeIntervalSince(start.time)
        guard gap > 0, gap <= Self.maximumSpeedGap, let first = start.usableSpeed, let last = end.usableSpeed else { return nil }
        return (first + last) / 2
    }

    /// How long the ride spent in each band of GPS speed, each `bandWidth` meters per second wide, starting from 0.
    /// The last of the `bandCount` bands also holds everything faster. Time without GPS speed isn't counted.
    func secondsAtSpeeds(bandWidth: Double, bandCount: Int) -> [TimeInterval] {
        var seconds = Array(repeating: 0.0, count: bandCount)
        for index in points.indices.dropLast() {
            guard let speed = speed(afterFix: index) else { continue }
            let band = min(bandCount - 1, Int(speed / bandWidth))
            seconds[band] += points[index + 1].time.timeIntervalSince(points[index].time)
        }
        return seconds
    }

    /// Times the ride stood still for at least `minimumDuration`, judged the same way as moving time.
    func stops(minimumDuration: TimeInterval) -> [DateInterval] {
        var stops: [DateInterval] = []
        var current: DateInterval?
        func finishStop() {
            if let stop = current, stop.duration >= minimumDuration { stops.append(stop) }
            current = nil
        }
        for index in points.indices.dropLast() {
            let start = points[index]
            let end = points[index + 1]
            let gap = end.time.timeIntervalSince(start.time)
            guard gap > 0, gap <= Self.maximumFixGap else {
                finishStop()
                continue
            }
            let moving = end.usableSpeed.map { $0 >= Self.stoppedSpeed } ?? (start.distance(to: end) / gap >= Self.stoppedSpeed)
            if moving {
                finishStop()
            } else if let stop = current, stop.end == start.time {
                current = DateInterval(start: stop.start, end: end.time)
            } else {
                finishStop()
                current = DateInterval(start: start.time, end: end.time)
            }
        }
        finishStop()
        return stops
    }

    /// When songs were paused during the ride: from each pause until the song resumed or ended.
    func musicPauses(from plays: [ListeningPlay], through date: Date) -> [DateInterval] {
        let end = endedAt ?? date
        var pauses: [DateInterval] = []
        func add(from pausedAt: Date, to resumedAt: Date) {
            let from = max(startedAt, pausedAt)
            let to = min(end, resumedAt)
            if from < to { pauses.append(DateInterval(start: from, end: to)) }
        }
        for play in plays {
            guard let details = play.details else { continue }
            var pausedAt: Date?
            for event in details.events {
                switch event.kind {
                case .paused:
                    pausedAt = pausedAt ?? event.time
                case .resumeRequested, .pauseEnded, .resumed, .ended:
                    if let pausedAt { add(from: pausedAt, to: event.time) }
                    pausedAt = nil
                default:
                    break
                }
            }
            if let pausedAt { add(from: pausedAt, to: details.lastRecordedAt) }
        }
        return pauses.sorted { $0.start < $1.start }
    }

    /// Meters climbed, or nil without saved elevation. GPS elevation wanders by several meters, so a rise only
    /// counts once it reaches `threshold` and the climb lasts until elevation falls `threshold` below its top.
    func climb(threshold: Double = 10) -> Double? {
        let altitudes = points.compactMap(\.altitude)
        guard var valley = altitudes.first else { return nil }
        var total = 0.0
        // The highest point so far while climbing, or nil while looking for the next climb.
        var peak: Double?
        for altitude in altitudes.dropFirst() {
            if let top = peak {
                if altitude > top {
                    peak = altitude
                } else if top - altitude >= threshold {
                    total += top - valley
                    valley = altitude
                    peak = nil
                }
            } else {
                valley = min(valley, altitude)
                if altitude - valley >= threshold { peak = altitude }
            }
        }
        if let top = peak { total += top - valley }
        return total
    }

    /// The route as a GPX 1.1 file, which most mapping and ride apps can open. A gap in GPS longer than
    /// `maximumFixGap` starts a new track segment, so other apps don't draw a straight line across it.
    func gpx(named name: String) -> Data {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime]
        timestamp.timeZone = TimeZone(secondsFromGMT: 0)
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<gpx version="1.1" creator="Needle Log" xmlns="http://www.topografix.com/GPX/1/1">"#,
            "  <metadata><time>\(timestamp.string(from: startedAt))</time></metadata>",
            "  <trk>",
            "    <name>\(Self.xmlEscaped(name))</name>",
        ]
        for (index, point) in points.enumerated() {
            if index == 0 || point.time.timeIntervalSince(points[index - 1].time) > Self.maximumFixGap {
                if index > 0 { lines.append("    </trkseg>") }
                lines.append("    <trkseg>")
            }
            let elevation = point.altitude.map { String(format: "<ele>%.1f</ele>", $0) } ?? ""
            lines.append(String(format: #"      <trkpt lat="%.7f" lon="%.7f">"#, point.latitude, point.longitude)
                         + elevation + "<time>\(timestamp.string(from: point.time))</time></trkpt>")
        }
        if !points.isEmpty { lines.append("    </trkseg>") }
        lines += ["  </trk>", "</gpx>", ""]
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// One row per ride, for a spreadsheet: when it was, its name, and its distance, times and speeds in `unit`.
    static func summaryCSV(_ rides: [MotorcycleRide], in unit: DistanceUnit) -> Data {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime]
        timestamp.timeZone = TimeZone(secondsFromGMT: 0)
        func number(_ value: Double?, places: Int) -> String {
            guard let value, value.isFinite else { return "" }
            return String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        let distanceName = unit == .miles ? "miles" : "km", speedName = unit == .miles ? "mph" : "kmh"
        var lines = ["ride_id,name,started_at_utc,ended_at_utc,distance_\(distanceName),elapsed_seconds,moving_seconds,"
                     + "average_moving_\(speedName),top_gps_\(speedName),gps_fixes"]
        for ride in rides {
            lines.append([
                ride.id.uuidString,
                csvCell(ride.name ?? ""),
                timestamp.string(from: ride.startedAt),
                ride.endedAt.map(timestamp.string) ?? "",
                number(unit.distance(ride.distance), places: 2),
                number(ride.elapsed(through: ride.lastRecordedAt), places: 0),
                number(ride.movingTime, places: 0),
                number(ride.averageMovingSpeed.map(unit.speed), places: 1),
                number(ride.topSpeed.map(unit.speed), places: 1),
                String(ride.points.count),
            ].joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Quotes a text cell, and keeps a name starting with =, +, - or @ from running as a spreadsheet formula.
    private static func csvCell(_ value: String) -> String {
        let startsFormula = value.first { !$0.isWhitespace }.map { "=+-@".contains($0) } ?? false
        return "\"" + (startsFormula ? "'" + value : value).replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Sentences for Siri to read aloud about a ride being recorded, such as
    /// "12.3 miles in 1 hour 5 minutes. Top speed 61 miles per hour."
    func spokenStatus(at date: Date, in unit: DistanceUnit) -> String {
        var sentences = [spokenSummary(at: date, in: unit)]
        if let last = points.last {
            // As on the Rides screen, a long silence means the GPS signal is weak or lost.
            let silence = date.timeIntervalSince(last.time)
            if silence > Self.maximumSpeedGap { sentences.append("No GPS fix for " + Self.spokenDuration(silence) + ".") }
        } else {
            sentences.append("Waiting for GPS.")
        }
        return sentences.joined(separator: " ")
    }

    /// The distance, time and top speed in words, such as "12.3 miles in 1 hour 5 minutes. Top speed 61 miles per hour."
    func spokenSummary(at date: Date, in unit: DistanceUnit) -> String {
        var sentences = [unit.distance(distance).formatted(.number.precision(.fractionLength(1))) + " "
                         + unit.spokenPluralName + " in " + Self.spokenDuration(elapsed(through: date)) + "."]
        if let topSpeed {
            sentences.append("Top speed " + unit.speed(topSpeed).formatted(.number.precision(.fractionLength(0)))
                             + " " + unit.spokenSpeedName + ".")
        }
        return sentences.joined(separator: " ")
    }

    /// What's read out as a ride passes a distance, such as "5 miles in 12 minutes."
    func spokenMilestone(_ count: Int, _ unit: DistanceUnit, at date: Date) -> String {
        "\(count) \(unit.spokenName(count: count)) in " + Self.spokenDuration(elapsed(through: date)) + "."
    }

    /// "under a minute", "1 minute", "2 hours 5 minutes".
    private static func spokenDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        guard minutes > 0 else { return "under a minute" }
        func count(_ value: Int, _ unit: String) -> String { "\(value) \(unit)" + (value == 1 ? "" : "s") }
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return count(rest, "minute") }
        return rest == 0 ? count(hours, "hour") : count(hours, "hour") + " " + count(rest, "minute")
    }

    private static func xmlEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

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
