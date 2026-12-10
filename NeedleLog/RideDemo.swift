import Foundation

struct RideDemo {
    let rides: [MotorcycleRide]
    let history: LibrarySnapshot

    static let sample: Self = {
        let anchor = Date(timeIntervalSince1970: 1_767_268_800)
        let rides = [2.0, 2.5, -0.4, 0.4].enumerated().map { index, offset in
            makeRide(start: anchor.addingTimeInterval(-Double(index) * 86_400), speedOffset: offset)
        }
        let tracks = [
            Track(id: UUID(), fileName: "", title: "Late Shift", artist: "Demo music", album: nil, duration: 180),
            Track(id: UUID(), fileName: "", title: "Turning Point", artist: "Demo music", album: nil, duration: 180)
        ]
        let plays = rides.prefix(2).flatMap { ride in
            [makePlay(track: tracks[0], ride: ride, ranges: [6...23, 31...57]),
             makePlay(track: tracks[1], ride: ride, ranges: [60...70])]
        }
        return Self(rides: rides, history: LibrarySnapshot(tracks: tracks, plays: plays))
    }()

    private static func makeRide(start: Date, speedOffset: Double) -> MotorcycleRide {
        var ride = MotorcycleRide(startedAt: start)
        for index in 0...70 {
            let step = Double(index)
            let latitude = 40.1 + step * 0.00003 + sin(step / 8) * 0.0013
            let longitude = -84.2 + step * 0.0003
            let speed = 14.0 + sin(step / 7) * 3 + speedOffset
            let spot = RidePoint(time: start, latitude: latitude, longitude: longitude, horizontalAccuracy: 4, speed: speed)
            let time: Date
            if let previous = ride.points.last, let previousSpeed = previous.speed {
                time = previous.time.addingTimeInterval(previous.distance(to: spot) / ((speed + previousSpeed) / 2))
            } else {
                time = start
            }
            let altitude = 240 + step * 0.5 + sin(step / 9) * 12
            ride.append(RidePoint(time: time, latitude: latitude, longitude: longitude, horizontalAccuracy: 4, speed: speed,
                                  altitude: altitude))
        }
        ride.endedAt = ride.lastRecordedAt
        return ride
    }

    private static func makePlay(track: Track, ride: MotorcycleRide, ranges: [ClosedRange<Int>]) -> ListeningPlay {
        var events: [ListeningEvent] = []
        var segments: [ListenedSegment] = []
        var position = 0.0
        let first = ride.points[ranges[0].lowerBound].time
        let end = ride.points[ranges[ranges.count - 1].upperBound].time
        events.append(ListeningEvent(kind: .started, time: first, position: position, origin: .system))
        for (index, range) in ranges.enumerated() {
            let starts = ride.points[range.lowerBound].time
            let ends = ride.points[range.upperBound].time
            if index > 0 {
                let rewind = max(0, position - 8)
                events.append(ListeningEvent(kind: .seekCompleted, time: starts, position: position, origin: .remote,
                                             cause: .scrubber, destination: rewind))
                position = rewind
                events.append(ListeningEvent(kind: .resumed, time: starts, position: position, origin: .remote))
            }
            let next = position + ends.timeIntervalSince(starts)
            segments.append(ListenedSegment(startedAt: starts, endedAt: ends, startPosition: position, endPosition: next))
            position = next
            if index < ranges.count - 1 {
                events.append(ListeningEvent(kind: .paused, time: ends, position: position, origin: .remote))
            }
        }
        events.append(ListeningEvent(kind: .ended, time: end, position: position, origin: .remote, cause: .next))
        let details = ListeningDetails(requestedAt: first, lastRecordedAt: end, lastPosition: position,
                                       duration: track.duration, events: events, segments: segments)
        let seconds = segments.reduce(0) { $0 + ($1.endPosition - $1.startPosition) }
        return ListeningPlay(id: UUID(), trackID: track.id, startedAt: first, secondsListened: seconds, details: details)
    }
}
