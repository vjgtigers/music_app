import Foundation

struct MatchedRide: Identifiable, Sendable {
    let id: UUID
    let startedAt: Date
    let matchedSeconds: TimeInterval
    let songSpeed: Double
    let referenceSpeed: Double
    let referenceRideIDs: Set<UUID>

    var difference: Double { songSpeed - referenceSpeed }
}

struct RoadSongComparison: Sendable {
    let rides: [MatchedRide]

    var matchedSeconds: TimeInterval { rides.reduce(0) { $0 + $1.matchedSeconds } }
    var referenceRideCount: Int { Set(rides.flatMap(\.referenceRideIDs)).count }
    var typicalDifference: Double? { median(rides.map(\.difference)) }

    static func calculate(trackID: UUID, rides: [MotorcycleRide], plays: [ListeningPlay]) -> Self {
        let songPlays = plays.filter { $0.trackID == trackID }
        let finished = rides.filter { $0.endedAt != nil }
        var index = RoadIndex()
        var songRides: [(ride: MotorcycleRide, windows: [DateInterval])] = []

        for ride in finished {
            if Task.isCancelled { return Self(rides: []) }
            let windows = ride.musicPlays(from: songPlays, through: ride.lastRecordedAt).flatMap(\.windows)
            if windows.isEmpty {
                for point in ride.points.indices.dropLast() {
                    if let sample = RoadSample(ride: ride, index: point) { index.add(sample) }
                }
            } else {
                songRides.append((ride, windows))
            }
        }

        let matched = songRides.compactMap { ride, windows -> MatchedRide? in
            var seconds = 0.0
            var songSpeedTime = 0.0
            var referenceSpeedTime = 0.0
            var referenceIDs: Set<UUID> = []
            for section in ride.compareSpeed(during: windows).routeSections {
                if Task.isCancelled { return nil }
                guard let sample = RoadSample(ride: ride, index: section.pointIndex,
                                              from: section.startFraction, to: section.endFraction) else { continue }
                let speeds = index.referenceSpeeds(near: sample)
                guard let speed = median(Array(speeds.values)) else { continue }
                seconds += sample.seconds
                songSpeedTime += sample.speed * sample.seconds
                referenceSpeedTime += speed * sample.seconds
                referenceIDs.formUnion(speeds.keys)
            }
            guard seconds >= 15 else { return nil }
            return MatchedRide(id: ride.id, startedAt: ride.startedAt, matchedSeconds: seconds,
                               songSpeed: songSpeedTime / seconds, referenceSpeed: referenceSpeedTime / seconds,
                               referenceRideIDs: referenceIDs)
        }
        return Self(rides: matched.sorted { $0.startedAt > $1.startedAt })
    }
}

private typealias Position = SIMD3<Double>

private struct RoadSample {
    let rideID: UUID
    let center: Position
    let heading: Position
    let speed: Double
    let seconds: TimeInterval

    init?(ride: MotorcycleRide, index: Int, from: Double = 0, to: Double = 1) {
        let start = ride.points[index]
        let end = ride.points[index + 1]
        let duration = end.time.timeIntervalSince(start.time)
        let speedRange = 1.4...MotorcycleRide.maximumSpeed
        guard duration > 0, duration <= 10, to > from,
              start.horizontalAccuracy <= 15, end.horizontalAccuracy <= 15,
              let startSpeed = start.speed, let endSpeed = end.speed,
              speedRange.contains(startSpeed), speedRange.contains(endSpeed) else { return nil }

        let origin = Self.position(start)
        let displacement = Self.position(end) - origin
        let length = sqrt(dot(displacement, displacement))
        guard (6...120).contains(length) else { return nil }

        let middle = (from + to) / 2
        rideID = ride.id
        center = origin + displacement * middle
        heading = displacement / length
        speed = startSpeed + (endSpeed - startSpeed) * middle
        seconds = duration * (to - from)
    }

    private static func position(_ point: RidePoint) -> Position {
        let latitude = point.latitude * .pi / 180
        let longitude = point.longitude * .pi / 180
        let radius = 6_371_000.0
        return Position(radius * cos(latitude) * cos(longitude),
                        radius * cos(latitude) * sin(longitude), radius * sin(latitude))
    }
}

private struct RoadCell: Hashable {
    let x: Int
    let y: Int
    let z: Int

    static func at(_ position: Position, size: Double) -> Self {
        Self(x: Int(floor(position.x / size)), y: Int(floor(position.y / size)), z: Int(floor(position.z / size)))
    }
}

private struct RoadIndex {
    private let radius = 20.0
    private let directionThreshold = cos(25 * Double.pi / 180)
    private var cells: [RoadCell: [RoadSample]] = [:]

    mutating func add(_ sample: RoadSample) {
        cells[RoadCell.at(sample.center, size: radius), default: []].append(sample)
    }

    func referenceSpeeds(near song: RoadSample) -> [UUID: Double] {
        let cell = RoadCell.at(song.center, size: radius)
        var closest: [UUID: (distance: Double, speed: Double)] = [:]
        // Centers within one cell width must be in this cell or one of its neighbors.
        for x in -1...1 {
            for y in -1...1 {
                for z in -1...1 {
                    let neighbor = RoadCell(x: cell.x + x, y: cell.y + y, z: cell.z + z)
                    guard let candidates = cells[neighbor] else { continue }
                    for candidate in candidates where dot(song.heading, candidate.heading) >= directionThreshold {
                        let offset = song.center - candidate.center
                        let squared = dot(offset, offset)
                        if squared <= radius * radius && squared < (closest[candidate.rideID]?.distance ?? .infinity) {
                            closest[candidate.rideID] = (squared, candidate.speed)
                        }
                    }
                }
            }
        }
        return closest.mapValues { $0.speed }
    }
}

private func dot(_ lhs: Position, _ rhs: Position) -> Double {
    lhs.x * rhs.x + lhs.y * rhs.y + lhs.z * rhs.z
}

private func median(_ values: [Double]) -> Double? {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return nil }
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
}
