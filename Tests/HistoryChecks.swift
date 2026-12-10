import Foundation

@main
struct HistoryChecks {
    static func main() throws {
        let track = Track(
            id: UUID(), fileName: "track.m4a", title: "Walk, Then \"Run\"",
            artist: "=Example", album: nil, duration: 100
        )
        let date = Date(timeIntervalSince1970: 0)
        func moment(_ seconds: TimeInterval) -> PlaybackMoment {
            PlaybackMoment(date: date.addingTimeInterval(seconds), uptime: seconds)
        }
        var library = LibrarySnapshot(tracks: [track])
        var session = ListeningSession(trackID: track.id, duration: 100, position: 0, origin: .app, cause: .selection, at: moment(0))
        library.record(session.snapshot)
        precondition(library.plays.count == 1 && library.plays[0].startedAt == nil,
                     "Record starting an item separately from audio playback")

        session.setBuffering(true, at: moment(0))
        session.observe(0, playing: true, at: moment(0.5))
        session.observe(8, playing: true, at: moment(8.5))
        let cancelled = UUID()
        session.requestSeek(to: 60, id: cancelled, origin: .app, cause: .scrubber, at: moment(8.5))
        let forward = UUID()
        session.requestSeek(to: 50, id: forward, origin: .remote, cause: .scrubber, at: moment(8.75))
        session.observe(50, playing: true, at: moment(9))
        session.completeSeek(to: 50, finished: true, at: moment(9))
        session.observe(55, playing: true, at: moment(14))
        session.requestSeek(to: 6, id: UUID(), origin: .app, cause: .scrubber, at: moment(14))
        session.completeSeek(to: 6, finished: true, at: moment(14.25))
        session.observe(11, playing: true, at: moment(19.25))
        session.pause(origin: .system, cause: .interrupted, at: moment(19.25))
        session.requestResume(origin: .remote, at: moment(23.25))
        session.observe(11, playing: true, at: moment(23.25))
        session.requestSeek(to: 98, id: UUID(), origin: .app, cause: .scrubber, at: moment(24))
        session.completeSeek(to: 98, finished: true, at: moment(24.25))
        session.observe(100, playing: false, at: moment(26.25))
        session.finish(cause: .finished, origin: .system, at: moment(26.25))

        let play = session.snapshot
        library.record(play)
        let details = play.details!
        let totals = details.totals
        precondition(library.plays.count == 1 && play.secondsListened == 20, "Update the same play and count audio that moved")
        precondition(play.startedAt == moment(0.5).date && totals.startupSeconds == 0.5, "Separate request and audio start")
        precondition(play.reachedEnd && details.end?.cause == .finished && details.lastPosition == 100, "Record natural end")
        precondition(totals.seekRequests == 4 && totals.forwardCount == 2 && totals.forwardSeconds == 129,
                     "Ignore cancelled seeks in the forward distance")
        precondition(totals.rewindCount == 1 && totals.rewindSeconds == 49, "Measure the actual rewind")
        precondition(totals.pauseCount == 1 && totals.pausedSeconds == 4 && totals.bufferSeconds == 0.5,
                     "Time interruptions and buffering independently")
        precondition(totals.uniqueSeconds == 18 && details.segments.count == 4, "Merge repeated audio for coverage")
        precondition(details.events.contains { $0.kind == .seekCancelled && $0.actionID == cancelled })
        precondition(details.events.contains { $0.kind == .seekCompleted && $0.actionID == forward && $0.origin == .remote })

        var skip = ListeningSession(trackID: track.id, duration: 100, position: 0, origin: .system, cause: .autoplay, at: moment(30))
        skip.setBuffering(true, at: moment(30))
        skip.finish(cause: .next, origin: .remote, at: moment(31))
        library.record(skip.snapshot)
        precondition(library.plays.count == 2 && play.id != skip.id, "Keep each selection or replay separate")
        precondition(skip.snapshot.startedAt == nil && skip.snapshot.secondsListened == 0)
        precondition(skip.snapshot.details?.end?.cause?.isSkip == true, "Log skips during loading")
        precondition(play.countsAsPlay && !play.countsAsSkip, "A song heard to the end counts as a play")
        precondition(skip.snapshot.countsAsSkip && !skip.snapshot.countsAsPlay, "Next before most of the song is a skip")
        var late = ListeningSession(trackID: track.id, duration: 100, position: 85, origin: .app, cause: .selection, at: moment(40))
        late.observe(85, playing: true, at: moment(40))
        late.observe(90, playing: true, at: moment(45))
        late.finish(cause: .next, origin: .app, at: moment(45))
        precondition(!late.snapshot.countsAsSkip && !late.snapshot.countsAsPlay, "Next near the end isn't a skip")

        var jump = ListeningSession(trackID: track.id, duration: 100, position: 0, origin: .app, cause: .replay, at: moment(0))
        jump.observe(2, playing: true, at: moment(2))
        jump.observe(60, playing: true, at: moment(2.25))
        jump.observe(61, playing: true, at: moment(3.25))
        precondition(jump.snapshot.secondsListened == 3 && jump.snapshot.details?.segments.count == 2,
                     "Exclude uncommanded jumps from listening time")

        let localData = try JSONEncoder().encode(library)
        precondition(!String(decoding: localData, as: UTF8.self).contains("driveSource"), "Older local tracks omit the Drive source")
        let restored = try JSONDecoder().decode(LibrarySnapshot.self, from: localData)
        precondition(restored == library, "The saved library should preserve plays and metadata")

        let csv = String(decoding: library.historyCSV(), as: UTF8.self)
        let rows = csv.components(separatedBy: "\r\n")
        precondition(rows.count == 4 && rows.last == "", "Export one CSV row per play plus a header")
        precondition(rows[1].hasPrefix("\(skip.id.uuidString),\"'=Example\",\"\",\"Walk, Then \"\"Run\"\"\",,100.00,0.00,false,"),
                     "Keep a missing start time blank and escape tags")
        precondition(rows[2].contains(",1970-01-01T00:00:00.500Z,100.00,20.00,true,"), "Preserve the original summary columns")
        let events = String(decoding: library.historyCSV(.events), as: UTF8.self)
        precondition(events.contains(",system_controls,scrubber,8.000,50.000,42.000,0.250,\(forward.uuidString)"))
        let segments = String(decoding: library.historyCSV(.segments), as: UTF8.self)
        precondition(segments.contains(",50.000,55.000,5.000\r\n"))

        var streamed = track
        streamed.driveSource = DriveSource(accountID: "account", fileID: "song", mimeType: "audio/mp4")
        streamed.duration = 0
        let legacy = ListeningPlay(id: UUID(), trackID: streamed.id, startedAt: date, secondsListened: 2)
        let legacyLibrary = LibrarySnapshot(tracks: [streamed], plays: [legacy])
        let streamedData = try JSONEncoder().encode(legacyLibrary)
        precondition(!String(decoding: streamedData, as: UTF8.self).contains("\"details\""))
        let restoredStream = try JSONDecoder().decode(LibrarySnapshot.self, from: streamedData)
        precondition(restoredStream == legacyLibrary, "Keep compatibility with earlier histories")
        precondition(restoredStream.favoriteTrackIDs.isEmpty, "Libraries saved before favorites have none")
        var favoritedLibrary = legacyLibrary
        favoritedLibrary.favoriteTrackIDs = [streamed.id]
        let favoritedData = try JSONEncoder().encode(favoritedLibrary)
        let decodedFavorites = try JSONDecoder().decode(LibrarySnapshot.self, from: favoritedData)
        precondition(decodedFavorites == favoritedLibrary, "Keep favorites when the library is saved")
        let streamedRow = String(decoding: restoredStream.historyCSV(), as: UTF8.self).components(separatedBy: "\r\n")[1]
        precondition(streamedRow.contains(",,2.00,false,"), "Omit unknown duration")

        checkDriveRanges()
        checkRides()
        checkRideAcceleration()
        try checkRideGraphs()
        try checkRideGPX()
        checkRideSummaryCSV()
        checkSpokenRideStatus()
        checkRouteRuns()
        checkRoadComparisons()
        checkRideReplay()
        print("Listening history, Drive range, and ride checks passed.")
    }

    private static func checkRideReplay() {
        let demo = RideDemo.sample
        let ride = demo.rides[0]
        let replay = RideReplay(ride: ride, history: demo.history)
        let firstSong = demo.history.tracks[0]
        let matched = RoadSongComparison.calculate(trackID: firstSong.id, rides: demo.rides, plays: demo.history.plays)
        precondition(matched.rides.count == 2 && matched.referenceRideCount == 2, "The demo needs comparable completed rides")
        precondition(abs((matched.typicalDifference ?? 0) - 2.25) < 0.001)

        let during = ride.points[15].time.timeIntervalSince(ride.startedAt)
        let pause = ride.points[27].time.timeIntervalSince(ride.startedAt)
        precondition(replay.song(at: during)?.trackID == firstSong.id)
        precondition(replay.song(at: pause) == nil && replay.location(at: pause) != nil, "A paused song leaves the GPS recording intact")
        precondition(replay.actions.contains { $0.title == "Rewound" && abs(($0.seekDistance ?? 0) - 8) < 0.001 })
        precondition(replay.speedRuns.count == 1)

        let start = Date(timeIntervalSince1970: 1_000)
        var interrupted = MotorcycleRide(startedAt: start)
        for (seconds, longitude) in [(0.0, 0.0), (2.0, 0.0002), (40.0, 0.0004), (42.0, 0.0006)] {
            interrupted.append(RidePoint(time: start.addingTimeInterval(seconds), latitude: 0, longitude: longitude,
                                         horizontalAccuracy: 3, speed: 10))
        }
        let interruptedReplay = RideReplay(ride: interrupted, history: LibrarySnapshot())
        precondition(interruptedReplay.location(at: 20) == nil && interruptedReplay.speedRuns.count == 2,
                     "Keep missing GPS intervals blank in replay")
        let halfway = interruptedReplay.location(at: 1)
        precondition(halfway?.pointIndex == 0 && halfway?.fraction == 0.5 && halfway?.speed == 10)

        // A long ride's speed chart is thinned, but still reaches the top speed, wherever in the ride it was.
        var long = MotorcycleRide(startedAt: start)
        for second in 0..<3_000 {
            long.append(RidePoint(time: start.addingTimeInterval(Double(second)), latitude: 0, longitude: 0,
                                  horizontalAccuracy: 3, speed: second == 1_001 ? 30 : 20))
        }
        let longRuns = RideReplay(ride: long, history: LibrarySnapshot()).speedRuns
        let longPoints = longRuns.joined()
        precondition(longRuns.count == 1 && longPoints.count <= 1_002 && longPoints.count < long.points.count,
                     "Thin a long ride's speed chart")
        precondition(longPoints.map(\.speed).max() == long.topSpeed && longPoints.first?.offset == 0
                     && longPoints.last?.offset == 2_999,
                     "Keep the top speed and both ends of the ride when thinning the speed chart")
    }

    private static func checkRoadComparisons() {
        func ride(at seconds: TimeInterval, speed: Double, latitude: Double = 40, reverse: Bool = false) -> MotorcycleRide {
            let start = Date(timeIntervalSince1970: seconds)
            var result = MotorcycleRide(startedAt: start)
            for index in 0...10 {
                let step = reverse ? 10 - index : index
                precondition(result.append(RidePoint(time: start.addingTimeInterval(Double(index) * 3), latitude: latitude,
                                                     longitude: -84 + Double(step) * 0.00025, horizontalAccuracy: 5, speed: speed)))
            }
            result.endedAt = start.addingTimeInterval(30)
            return result
        }

        let song = UUID()
        let target = ride(at: 100, speed: 18)
        let reference = ride(at: 200, speed: 14)
        let opposite = ride(at: 300, speed: 32, reverse: true)
        let parallel = ride(at: 400, speed: 28, latitude: 40.0007)
        let start = target.startedAt.addingTimeInterval(5)
        let end = target.startedAt.addingTimeInterval(25)
        let segment = ListenedSegment(startedAt: start, endedAt: end, startPosition: 0, endPosition: 20)
        let details = ListeningDetails(requestedAt: start, lastRecordedAt: end, lastPosition: 20, duration: 180, segments: [segment])
        let play = ListeningPlay(id: UUID(), trackID: song, startedAt: start, secondsListened: 20, details: details)
        let result = RoadSongComparison.calculate(trackID: song, rides: [target, reference, opposite, parallel], plays: [play])
        precondition(result.rides.count == 1 && result.referenceRideCount == 1)
        precondition(result.rides[0].referenceRideIDs == [reference.id], "Reject opposite and parallel routes")
        precondition(abs(result.matchedSeconds - 20) < 0.001, "Count only matched time during play")
        precondition(abs((result.typicalDifference ?? 0) - 4) < 0.001, "Recover the known paired speed difference")

        let noReference = RoadSongComparison.calculate(trackID: song, rides: [target, opposite, parallel], plays: [play])
        precondition(noReference.rides.isEmpty && noReference.typicalDifference == nil)
    }

    private static func checkRides() {
        let origin = Date(timeIntervalSince1970: 0)
        func time(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
        func fix(_ seconds: TimeInterval, _ longitude: Double, _ speed: Double = 10) -> RidePoint {
            RidePoint(time: time(seconds), latitude: 0, longitude: longitude, horizontalAccuracy: 4, speed: speed)
        }
        var ride = MotorcycleRide(startedAt: time(100))
        precondition(!ride.append(fix(99, 0)), "Ignore cached fixes from before the ride")
        precondition(ride.append(fix(100, 0)))
        precondition(ride.append(fix(110, 0.001)))
        precondition(ride.append(fix(151, 0.005, 12)))
        precondition(!ride.append(fix(152, 1)), "Reject implausible position jumps")
        ride.endedAt = time(160)
        precondition(!ride.append(fix(161, 0.006)), "Stop accepting fixes after finishing")
        precondition((110...112).contains(ride.distance) && ride.movingTime == 10 && ride.topSpeed == 12,
                     "Use recorded movement and avoid filling gaps with inferred distance")

        var details = ListeningDetails(requestedAt: time(95), lastRecordedAt: time(165), lastPosition: 20, duration: 100)
        details.segments = [
            ListenedSegment(startedAt: time(95), endedAt: time(105), startPosition: 0, endPosition: 10),
            ListenedSegment(startedAt: time(155), endedAt: time(165), startPosition: 10, endPosition: 20)
        ]
        let play = ListeningPlay(id: UUID(), trackID: UUID(), startedAt: time(95), secondsListened: 20, details: details)
        let music = ride.musicPlays(from: [play], through: time(999))
        precondition(music.count == 1 && music[0].id == play.id && music[0].seconds == 10,
                     "Count only the portions of each listening segment inside the ride")
        precondition(music[0].windows == [DateInterval(start: time(100), end: time(105)),
                                         DateInterval(start: time(155), end: time(160))])

        var sampledRide = MotorcycleRide(startedAt: time(100))
        precondition(sampledRide.append(fix(100, 0, 8)))
        precondition(sampledRide.append(fix(110, 0.001, 16)))
        precondition(sampledRide.append(fix(120, 0.002, 16)))
        precondition(sampledRide.append(fix(160, 0.006, 24)))
        let comparison = sampledRide.compareSpeed(during: [
            DateInterval(start: time(105), end: time(112)),
            DateInterval(start: time(110), end: time(115)),
            DateInterval(start: time(130), end: time(145))
        ])
        precondition(comparison.routeSections.count == 2 && comparison.matchedRouteSeconds == 10,
                     "Clip route sections at playback boundaries and exclude GPS gaps")
        precondition(comparison.routeSections[0].startFraction == 0.5 && comparison.routeSections[1].endFraction == 0.5)
        precondition(comparison.averageDuringSong == 15 && comparison.averageElsewhere == 13,
                     "Time-weight speeds over the matching route and its complement")
    }

    private static func checkRideAcceleration() {
        let origin = Date(timeIntervalSince1970: 0)
        func time(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
        /// A ride along the equator with one fix at each listed second, placed to match its speeds.
        func ride(_ fixes: [(seconds: TimeInterval, speed: Double)]) -> MotorcycleRide {
            var result = MotorcycleRide(startedAt: time(0))
            var meters = 0.0
            for (index, fix) in fixes.enumerated() {
                if index > 0 {
                    let previous = fixes[index - 1]
                    meters += (fix.seconds - previous.seconds) * (fix.speed + previous.speed) / 2
                }
                precondition(result.append(RidePoint(time: time(fix.seconds), latitude: 0, longitude: meters / 111_194.93,
                                                     horizontalAccuracy: 4, speed: fix.speed)))
            }
            return result
        }
        func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.000001 } ?? false }

        // Cruise, brake at 4 m/s², cruise, speed up at 2 m/s², a 5 s gap in GPS, then a 6 m/s² stop.
        let speeds: [(TimeInterval, Double)] = [
            (0, 20), (1, 20), (2, 20), (3, 20), (4, 20), (5, 16), (6, 12), (7, 8), (8, 4), (9, 4), (10, 4), (11, 4),
            (12, 4), (13, 6), (14, 8), (15, 10), (16, 12),
            (21, 30), (22, 30), (23, 30), (24, 30), (25, 24), (26, 18), (27, 12), (28, 12), (29, 12)
        ]
        let acceleration = RideAcceleration(ride: ride(speeds))
        let whole = acceleration.summary()
        precondition(near(whole.hardestBraking?.acceleration, -6) && whole.hardestBraking?.time == time(25.5),
                     "Find the hardest braking and when it happened")
        precondition(near(whole.hardestAcceleration?.acceleration, 2),
                     "Measure across at least 3 seconds and never across a gap in GPS speed")
        precondition(whole.hardBrakingCount == 2 && whole.hardAccelerationCount == 0,
                     "Count each hard stop once and leave out gentler speed changes")

        let song = [DateInterval(start: time(5), end: time(7))]
        let duringSong = acceleration.summary { sample in song.contains { $0.contains(sample.time) } }
        let restOfRide = acceleration.summary { sample in !song.contains { $0.contains(sample.time) } }
        precondition(near(duringSong.hardestBraking?.acceleration, -4) && duringSong.hardBrakingCount == 1,
                     "Measure braking centered inside the song's windows")
        precondition(near(restOfRide.hardestBraking?.acceleration, -6) && restOfRide.hardBrakingCount == 1,
                     "Measure braking outside the song's windows separately")
        precondition(near(acceleration.acceleration(at: time(5.5)), -4) && acceleration.acceleration(at: time(19)) == nil,
                     "Look up the value around a moment, and none inside a GPS gap")

        let glitch = RideAcceleration(ride: ride([(0, 40), (1, 40), (2, 40), (3, 40), (4, 0), (5, 0), (6, 0)]))
        precondition(glitch.samples.count == 1 && glitch.summary().hardestBraking == nil,
                     "Leave out speed changes faster than a motorcycle can brake")
        precondition(RideAcceleration(ride: ride([(0, 10), (1, 10)])).summary().readingCount == 0,
                     "Report no readings when the speeds don't span 3 seconds")
    }

    private static func checkRideGraphs() throws {
        let origin = Date(timeIntervalSince1970: 0)
        func time(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
        func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.001 } ?? false }

        // Riding a 100 m circle at `speed`, with a fix at each listed second.
        let metersPerDegree = 6_371_000 * Double.pi / 180
        func circle(clockwise: Bool, speed: Double = 15, seconds: [Int] = Array(0...20)) -> MotorcycleRide {
            var ride = MotorcycleRide(startedAt: time(0))
            for second in seconds {
                let angle = speed / 100 * Double(second) * (clockwise ? 1 : -1)
                precondition(ride.append(RidePoint(time: time(Double(second)), latitude: 100 * cos(angle) / metersPerDegree,
                                                   longitude: 100 * sin(angle) / metersPerDegree, horizontalAccuracy: 4,
                                                   speed: speed)))
            }
            return ride
        }
        let right = RideCornering(ride: circle(clockwise: true))
        precondition(right.samples.count == 17 && right.samples.allSatisfy { near($0.lateral, 2.25) },
                     "Turning right around a 100 m circle at 15 m/s is 2.25 m/s² of cornering, skipping fixes near the ends")
        precondition(right.corners.count == 1 && near(right.corners.first?.leanAngle, atan(2.25 / 9.80665) * 180 / .pi),
                     "One steady turn is one corner, with the lean that balances it")
        let left = RideCornering(ride: circle(clockwise: false))
        precondition(left.samples.allSatisfy { near($0.lateral, -2.25) } && (left.corners.first?.leanAngle ?? 0) < 0,
                     "Left turns are negative")
        precondition(RideCornering(ride: circle(clockwise: true, speed: 4)).samples.isEmpty,
                     "Leave out cornering below 5 m/s, where GPS direction is too noisy")
        let interrupted = RideCornering(ride: circle(clockwise: true, seconds: Array(0...8) + Array(14...22)))
        precondition(interrupted.samples.count == 10 && interrupted.corners.count == 2,
                     "Never measure a direction across a gap in GPS")

        // 10 m/s, a 13 s stop, 10 m/s, a 6 s stop, then 10 m/s again.
        let speeds = Array(repeating: 10.0, count: 5) + Array(repeating: 0.0, count: 13) + Array(repeating: 10.0, count: 5)
            + Array(repeating: 0.0, count: 6) + Array(repeating: 10.0, count: 4)
        var errands = MotorcycleRide(startedAt: time(0))
        var meters = 0.0
        for (second, speed) in speeds.enumerated() {
            if second > 0 { meters += (speeds[second - 1] + speed) / 2 }
            precondition(errands.append(RidePoint(time: time(Double(second)), latitude: 0, longitude: meters / metersPerDegree,
                                                  horizontalAccuracy: 4, speed: speed)))
        }
        precondition(errands.stops(minimumDuration: 10) == [DateInterval(start: time(4), end: time(17))],
                     "Find stops by the moving-time rule and leave out short ones")
        precondition(errands.secondsAtSpeeds(bandWidth: 5, bandCount: 3) == [17, 4, 11],
                     "Add each stretch's time to the band of its average speed, with faster speeds in the last band")
        var gap = MotorcycleRide(startedAt: time(0))
        gap.append(RidePoint(time: time(0), latitude: 0, longitude: 0, horizontalAccuracy: 4, speed: 10))
        gap.append(RidePoint(time: time(12), latitude: 0, longitude: 120 / metersPerDegree, horizontalAccuracy: 4, speed: 10))
        precondition(gap.points.count == 2 && gap.speed(afterFix: 0) == nil && gap.secondsAtSpeeds(bandWidth: 5, bandCount: 3) == [0, 0, 0],
                     "Leave time between GPS speeds more than 10 s apart uncounted")

        let demo = RideDemo.sample
        let ride = demo.rides[0]
        precondition(ride.musicPauses(from: demo.history.plays, through: ride.lastRecordedAt)
                        == [DateInterval(start: ride.points[23].time, end: ride.points[31].time)],
                     "Find a pause during the ride and when the song resumed")

        var hills = MotorcycleRide(startedAt: time(0))
        let altitudes = [100.0, 105, 112, 120, 118, 121, 110, 100, 95, 100, 108, 90]
        for (second, altitude) in altitudes.enumerated() {
            hills.append(RidePoint(time: time(Double(second)), latitude: 0, longitude: Double(second) * 10 / metersPerDegree,
                                   horizontalAccuracy: 4, speed: 10, altitude: altitude))
        }
        precondition(hills.points.count == altitudes.count && hills.climb() == 34,
                     "Add up climbs of 10 m or more, ignoring smaller wobbles")
        precondition(errands.climb() == nil, "Report no climb without saved elevation")

        let songSpeeds = RideSongSpeed.ranked(rides: demo.rides, plays: demo.history.plays, minimumSeconds: 1)
        precondition(songSpeeds.count == 2 && songSpeeds.allSatisfy { $0.rideCount == 2 }
                        && songSpeeds[0].averageSpeed >= songSpeeds[1].averageSpeed,
                     "Rank each song by its speed across the rides it played on")
        precondition(RideSongSpeed.ranked(rides: demo.rides, plays: demo.history.plays, minimumSeconds: 100_000).isEmpty,
                     "Leave out songs with too little moving time")

        var weekCalendar = Calendar(identifier: .gregorian)
        weekCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        weekCalendar.firstWeekday = 1
        // The demo rides start on Monday through Thursday of one week, at noon UTC.
        let totals = RideTotals(rides: demo.rides)
        let demoDistance = demo.rides.reduce(0) { $0 + $1.distance }
        precondition(totals.rideCount == 4 && abs(totals.distance - demoDistance) < 0.001
                        && totals.longestRide?.distance == demo.rides.map(\.distance).max(),
                     "Add up every ride")
        let weeks = RideTotals.weeklyDistance(of: demo.rides, weeks: 2, through: demo.rides[0].startedAt, calendar: weekCalendar)
        precondition(weeks.count == 2 && weeks[0].distance == 0 && abs(weeks[1].distance - demoDistance) < 0.001
                        && weeks[1].start == time(1_767_484_800 - 7 * 86_400),
                     "Group distance by the week each ride started in, oldest week first")
        // That week runs from 2025 into 2026.
        let newYear = time(1_767_225_600)
        let distance2026 = demo.rides.filter { $0.startedAt >= newYear }.reduce(0) { $0 + $1.distance }
        let counted2026 = RideTotals.yearDistance(of: demo.rides, through: newYear.addingTimeInterval(86_400), calendar: weekCalendar)
        let counted2025 = RideTotals.yearDistance(of: demo.rides, through: newYear.addingTimeInterval(-1), calendar: weekCalendar)
        precondition(distance2026 > 0 && distance2026 < demoDistance && abs(counted2026 - distance2026) < 0.001
                        && abs(counted2025 - (demoDistance - distance2026)) < 0.001,
                     "Count a year's distance from the rides that started in it")

        let saved = RidePoint(time: time(0), latitude: 1, longitude: 2, horizontalAccuracy: 3, speed: 4, altitude: 120)
        let reloaded = try JSONDecoder().decode(RidePoint.self, from: JSONEncoder().encode(saved))
        let older = try JSONDecoder().decode(RidePoint.self, from: Data(#"{"time":0,"latitude":1,"longitude":2,"horizontalAccuracy":3,"speed":4}"#.utf8))
        precondition(reloaded == saved && older.altitude == nil, "Save altitude, and still open rides saved without it")
    }

    private static func checkRideSummaryCSV() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var ride = MotorcycleRide(startedAt: start)
        for (seconds, latitude) in [(0.0, 40.0), (10.0, 40.001), (20.0, 40.002)] {
            ride.append(RidePoint(time: start.addingTimeInterval(seconds), latitude: latitude, longitude: -75,
                                  horizontalAccuracy: 4, speed: 11, altitude: nil))
        }
        ride.endedAt = start.addingTimeInterval(30)
        ride.name = #"=Quote "run""#
        let csv = String(decoding: MotorcycleRide.summaryCSV([ride], in: .miles), as: UTF8.self)
        let lines = csv.components(separatedBy: "\r\n")
        precondition(lines.count == 3 && lines[2].isEmpty && lines[0].hasPrefix("ride_id,name,started_at_utc,"),
                     "Write a header and one row per ride")
        let expected = ride.id.uuidString
            + #","'=Quote ""run""",2023-11-14T22:13:20Z,2023-11-14T22:13:50Z,0.14,30,20,24.9,24.6,3"#
        precondition(lines[1] == expected, "Write a ride's name safely, its times in UTC, and its distance and speeds in miles")
        let metric = String(decoding: MotorcycleRide.summaryCSV([ride], in: .kilometers), as: UTF8.self).components(separatedBy: "\r\n")
        precondition(metric[0].contains(",distance_km,") && metric[0].contains(",average_moving_kmh,top_gps_kmh,")
                     && metric[1].hasSuffix(",0.22,30,20,40.0,39.6,3"),
                     "Name the columns for kilometers, and write the distance and speeds in them")
    }

    private static func checkRouteRuns() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var ride = MotorcycleRide(startedAt: start)
        // A GPS gap between the fourth and fifth fixes.
        for seconds in [0.0, 1, 2, 3, 40, 41] {
            ride.append(RidePoint(time: start.addingTimeInterval(seconds), latitude: 40, longitude: -75,
                                  horizontalAccuracy: 4, speed: 0, altitude: nil))
        }
        precondition(ride.points.count == 6, "Keep every fix for the route check")
        precondition(ride.routeRuns(legLevels: [0, 0, 1, nil, 1])
                        == [RouteRun(level: 0, points: 0...2), RouteRun(level: 1, points: 2...3), RouteRun(level: 1, points: 4...5)],
                     "Join stretches of one color, and start a new line after a GPS gap")
        precondition(ride.routeRuns(legLevels: [0, 0, 1, nil, nil], maximumRuns: 2)
                        == [RouteRun(level: 0, points: 0...3), RouteRun(level: nil, points: 4...5)],
                     "Cut a long route into fewer pieces, each colored by its middle stretch")
        precondition(ride.routeRuns(legLevels: [0]).isEmpty, "Draw nothing when the levels don't match the route")
        precondition(ride.pointIndex(nearest: start.addingTimeInterval(-5)) == 0
                        && ride.pointIndex(nearest: start.addingTimeInterval(2.4)) == 2
                        && ride.pointIndex(nearest: start.addingTimeInterval(25)) == 4
                        && ride.pointIndex(nearest: start.addingTimeInterval(99)) == 5
                        && MotorcycleRide(startedAt: start).pointIndex(nearest: start) == nil,
                     "Find the fix closest in time")
    }

    private static func checkSpokenRideStatus() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var ride = MotorcycleRide(startedAt: start)
        precondition(ride.spokenStatus(at: start.addingTimeInterval(5), in: .miles) == "0.0 miles in under a minute. Waiting for GPS.",
                     "Say the ride is waiting for GPS before its first fix")
        for (seconds, latitude) in [(0.0, 40.0), (10.0, 40.001), (20.0, 40.002)] {
            ride.append(RidePoint(time: start.addingTimeInterval(seconds), latitude: latitude, longitude: -75,
                                  horizontalAccuracy: 4, speed: 11, altitude: nil))
        }
        precondition(ride.spokenStatus(at: start.addingTimeInterval(25), in: .miles) == "0.1 miles in under a minute. Top speed 25 miles per hour.",
                     "Say the distance, time and top speed in words")
        precondition(ride.spokenStatus(at: start.addingTimeInterval(3_920), in: .miles)
                     == "0.1 miles in 1 hour 5 minutes. Top speed 25 miles per hour. No GPS fix for 1 hour 5 minutes.",
                     "Say hours and minutes, and how long the GPS has been silent")
        precondition(ride.spokenMilestone(1, .miles, at: start.addingTimeInterval(130)) == "1 mile in 2 minutes."
                     && ride.spokenMilestone(10, .miles, at: start.addingTimeInterval(7_200)) == "10 miles in 2 hours."
                     && ride.spokenMilestone(1, .kilometers, at: start.addingTimeInterval(130)) == "1 kilometer in 2 minutes.",
                     "Say a distance passed and the time it took")
        precondition(ride.spokenStatus(at: start.addingTimeInterval(25), in: .kilometers)
                     == "0.2 kilometers in under a minute. Top speed 40 kilometers per hour.",
                     "Say the distance and top speed in kilometers when they're chosen")
        ride.endedAt = start.addingTimeInterval(130)
        precondition(ride.spokenSummary(at: start.addingTimeInterval(9_999), in: .miles) == "0.1 miles in 2 minutes. Top speed 25 miles per hour.",
                     "Sum up a finished ride up to when it finished")
    }

    private static func checkRideGPX() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var ride = MotorcycleRide(startedAt: start)
        for (seconds, longitude) in [(0.0, 0.0), (1.0, 0.0001), (60.0, 0.0002)] {
            ride.append(RidePoint(time: start.addingTimeInterval(seconds), latitude: 40, longitude: longitude,
                                  horizontalAccuracy: 4, speed: 10, altitude: seconds == 0 ? 250 : nil))
        }
        let data = ride.gpx(named: "Errands & coffee")
        let gpx = String(decoding: data, as: UTF8.self)
        precondition(ride.points.count == 3 && XMLParser(data: data).parse(), "Write well-formed GPX")
        precondition(gpx.components(separatedBy: "<trkseg>").count == 3 && gpx.components(separatedBy: "<trkpt ").count == 4,
                     "Start a new track segment after a gap in GPS")
        precondition(gpx.contains(#"<trkpt lat="40.0000000" lon="0.0000000"><ele>250.0</ele><time>2023-11-14T22:13:20Z</time></trkpt>"#),
                     "Write each fix's position, elevation when saved, and UTC time")
        precondition(gpx.contains("<name>Errands &amp; coffee</name>"), "Escape the ride's name")

        var named = ride
        named.name = "Errands & coffee"
        let saved = try JSONEncoder().encode(named)
        let reopened = try JSONDecoder().decode(MotorcycleRide.self, from: saved)
        var fields = try JSONSerialization.jsonObject(with: saved) as? [String: Any] ?? [:]
        fields.removeValue(forKey: "name")
        let older = try JSONDecoder().decode(MotorcycleRide.self, from: JSONSerialization.data(withJSONObject: fields))
        precondition(reopened == named && older.name == nil && older.id == ride.id,
                     "Save a ride's name, and still open rides saved without one")
    }

    private static func checkDriveRanges() {
        let range = DriveByteRange(offset: 900, before: 10_000, maxLength: 512)!
        precondition(range.header == "bytes=900-1411", "Limit each request to the chunk size")
        let finalChunk = DriveContentRange(header: "bytes 900-999/1000", requested: range)
        precondition(finalChunk?.resourceLength == 1_000 && finalChunk?.byteCount == 100,
                     "Accept a response that ends at the end of the file")
        precondition(DriveContentRange(header: "bytes 899-999/1000", requested: range) == nil,
                     "Reject a response with the wrong starting offset")
        precondition(DriveContentRange(header: "bytes 900-1500/2000", requested: range) == nil,
                     "Reject a response larger than requested")
        precondition(DriveContentRange.lengthAtEnd(header: "bytes */1000", requestedOffset: 1_000) == 1_000,
                     "Recognize an EOF response when the player reads past the file")
        precondition(DriveContentRange.lengthAtEnd(header: "bytes */1000", requestedOffset: 900) == nil,
                     "Reject EOF while audio bytes should remain")
        precondition(DriveByteRange(offset: Int64.max - 2, before: Int64.max, maxLength: 512)?.end == Int64.max - 1,
                     "Cap the range without overflowing at large offsets")
    }
}
