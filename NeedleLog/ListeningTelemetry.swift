import Foundation

enum ListeningOrigin: String, Codable {
    case app
    case remote = "system_controls"
    case system
}

enum ListeningCause: String, Codable {
    case selection, next, previous, autoplay, replay, retry, scrubber, finished
    case signedOut = "signed_out"
    case interrupted = "audio_interruption"
    case routeLost = "audio_route_lost"
    case playbackError = "playback_error"
    case removed = "song_removed"
    case resumedSession = "resumed_session"

    var isSkip: Bool { self == .next || self == .previous }
}

enum ListeningEventKind: String, Codable {
    case requested, started, paused, resumed, ended
    case resumeRequested = "resume_requested"
    case pauseEnded = "pause_ended"
    case seekRequested = "seek_requested"
    case seekCompleted = "seek_completed"
    case seekCancelled = "seek_cancelled"
    case bufferingStarted = "buffering_started"
    case bufferingEnded = "buffering_ended"
    case positionJumped = "position_jumped"
}

struct ListeningEvent: Codable, Equatable {
    let kind: ListeningEventKind
    let time: Date
    let position: TimeInterval
    let origin: ListeningOrigin
    var cause: ListeningCause? = nil
    var destination: TimeInterval? = nil
    var elapsed: TimeInterval? = nil
    var actionID: UUID? = nil
}

struct ListenedSegment: Codable, Equatable {
    let startedAt: Date
    var endedAt: Date
    let startPosition: TimeInterval
    var endPosition: TimeInterval
}

struct ListeningDetails: Codable, Equatable {
    let requestedAt: Date
    var lastRecordedAt: Date
    var lastPosition: TimeInterval
    var duration: TimeInterval?
    var events: [ListeningEvent] = []
    var segments: [ListenedSegment] = []

    var end: ListeningEvent? { events.last.flatMap { $0.kind == .ended ? $0 : nil } }

    var totals: ListeningTotals {
        var result = ListeningTotals()
        for event in events {
            switch event.kind {
            case .started: result.startupSeconds = event.elapsed
            case .seekRequested: result.seekRequests += 1
            case .seekCompleted:
                let delta = (event.destination ?? event.position) - event.position
                if delta > 0 {
                    result.forwardCount += 1
                    result.forwardSeconds += delta
                } else if delta < 0 {
                    result.rewindCount += 1
                    result.rewindSeconds -= delta
                }
            case .paused: result.pauseCount += 1
            case .resumeRequested, .pauseEnded: result.pausedSeconds += event.elapsed ?? 0
            case .bufferingStarted: result.bufferCount += 1
            case .bufferingEnded: result.bufferSeconds += event.elapsed ?? 0
            default: break
            }
        }

        var coveredThrough = 0.0
        for segment in segments.sorted(by: { $0.startPosition < $1.startPosition }) {
            result.uniqueSeconds += max(0, segment.endPosition - max(segment.startPosition, coveredThrough))
            coveredThrough = max(coveredThrough, segment.endPosition)
        }
        return result
    }
}

struct ListeningTotals {
    var seekRequests = 0
    var forwardCount = 0
    var forwardSeconds = 0.0
    var rewindCount = 0
    var rewindSeconds = 0.0
    var pauseCount = 0
    var pausedSeconds = 0.0
    var bufferCount = 0
    var bufferSeconds = 0.0
    var uniqueSeconds = 0.0
    var startupSeconds: TimeInterval?
}

struct PlaybackMoment {
    let date: Date
    let uptime: TimeInterval

    private static let epoch = ContinuousClock.now

    static var now: Self {
        let interval = epoch.duration(to: ContinuousClock.now).components
        return Self(date: .now, uptime: Double(interval.seconds) + Double(interval.attoseconds) / 1e18)
    }

    func since(_ earlier: Self) -> TimeInterval { max(0, uptime - earlier.uptime) }
}

struct ListeningSession {
    private var play: ListeningPlay
    private var details: ListeningDetails
    private var position: TimeInterval
    private let request: PlaybackMoment
    private var lastSample: PlaybackMoment
    private var segmentOpen = false
    private var pausedAt: PlaybackMoment?
    private var resumedFrom: ListeningOrigin?
    private var bufferingAt: PlaybackMoment?
    private var pendingSeek: (id: UUID, origin: ListeningOrigin, cause: ListeningCause, at: PlaybackMoment)?

    init(trackID: UUID, duration: TimeInterval, position: TimeInterval, origin: ListeningOrigin,
         cause: ListeningCause, at moment: PlaybackMoment = .now) {
        play = ListeningPlay(id: UUID(), trackID: trackID, startedAt: nil)
        details = ListeningDetails(requestedAt: moment.date, lastRecordedAt: moment.date, lastPosition: position,
                                   duration: duration > 0 ? duration : nil)
        request = moment
        lastSample = moment
        self.position = position
        append(.requested, at: moment, origin: origin, cause: cause)
    }

    var snapshot: ListeningPlay {
        var result = play
        result.details = details
        return result
    }

    var id: UUID { play.id }
    var eventCount: Int { details.events.count }
    var currentPosition: TimeInterval { position }

    mutating func updateDuration(_ duration: TimeInterval) {
        if duration.isFinite && duration > 0 { details.duration = duration }
    }

    // Record actual forward motion. Large jumps outside a seek are discontinuities, not playback.
    mutating func observe(_ newPosition: TimeInterval, playing: Bool, at moment: PlaybackMoment) {
        guard pendingSeek == nil, newPosition.isFinite, newPosition >= 0 else { return }
        let delta = newPosition - position
        if delta < -0.05 || delta > moment.since(lastSample) + 0.75 {
            segmentOpen = false
            append(.positionJumped, at: moment, destination: newPosition)
            reposition(to: newPosition, at: moment)
            return
        }

        if playing || delta > 0 {
            if play.startedAt == nil {
                setBuffering(false, at: moment)
                play.startedAt = moment.date
                append(.started, at: moment, elapsed: moment.since(request))
            }
            if let origin = resumedFrom {
                append(.resumed, at: moment, origin: origin)
                resumedFrom = nil
            }
        }
        if delta > 0 {
            play.secondsListened += delta
            if segmentOpen {
                details.segments[details.segments.count - 1].endPosition = newPosition
                details.segments[details.segments.count - 1].endedAt = moment.date
            } else {
                let start = moment.date.addingTimeInterval(-min(delta, moment.since(lastSample)))
                details.segments.append(ListenedSegment(startedAt: start, endedAt: moment.date,
                                                        startPosition: position, endPosition: newPosition))
                segmentOpen = true
            }
            position = newPosition
            details.lastRecordedAt = moment.date
            details.lastPosition = newPosition
        }
        lastSample = moment
    }

    mutating func pause(origin: ListeningOrigin, cause: ListeningCause?, at moment: PlaybackMoment) {
        setBuffering(false, at: moment)
        resumedFrom = nil
        segmentOpen = false
        pausedAt = moment
        append(.paused, at: moment, origin: origin, cause: cause)
    }

    mutating func requestResume(origin: ListeningOrigin, at moment: PlaybackMoment) {
        guard let pausedAt else { return }
        append(.resumeRequested, at: moment, origin: origin, elapsed: moment.since(pausedAt))
        self.pausedAt = nil
        resumedFrom = origin
        lastSample = moment
    }

    @discardableResult
    mutating func setBuffering(_ buffering: Bool, at moment: PlaybackMoment) -> Bool {
        if buffering && bufferingAt == nil {
            segmentOpen = false
            bufferingAt = moment
            append(.bufferingStarted, at: moment)
            return true
        }
        if !buffering, let bufferingAt {
            append(.bufferingEnded, at: moment, elapsed: moment.since(bufferingAt))
            self.bufferingAt = nil
            return true
        }
        return false
    }

    mutating func requestSeek(to target: TimeInterval, id: UUID, origin: ListeningOrigin, cause: ListeningCause,
                              at moment: PlaybackMoment) {
        cancelSeek(at: moment)
        setBuffering(false, at: moment)
        segmentOpen = false
        pendingSeek = (id, origin, cause, moment)
        append(.seekRequested, at: moment, origin: origin, cause: cause, destination: target, actionID: id)
    }

    mutating func completeSeek(to actual: TimeInterval, finished: Bool, at moment: PlaybackMoment) {
        if let seek = pendingSeek {
            append(finished ? .seekCompleted : .seekCancelled, at: moment, origin: seek.origin, cause: seek.cause,
                   destination: actual, elapsed: moment.since(seek.at), actionID: seek.id)
            pendingSeek = nil
        }
        reposition(to: actual, at: moment)
    }

    mutating func finish(cause: ListeningCause, origin: ListeningOrigin, at moment: PlaybackMoment) {
        cancelSeek(at: moment)
        setBuffering(false, at: moment)
        if let pausedAt {
            append(.pauseEnded, at: moment, elapsed: moment.since(pausedAt))
            self.pausedAt = nil
        }
        play.reachedEnd = cause == .finished
        append(.ended, at: moment, origin: origin, cause: cause)
    }

    private mutating func cancelSeek(at moment: PlaybackMoment) {
        guard let seek = pendingSeek else { return }
        append(.seekCancelled, at: moment, origin: seek.origin, cause: seek.cause,
               elapsed: moment.since(seek.at), actionID: seek.id)
        pendingSeek = nil
    }

    private mutating func reposition(to newPosition: TimeInterval, at moment: PlaybackMoment) {
        position = newPosition
        segmentOpen = false
        lastSample = moment
        details.lastRecordedAt = moment.date
        details.lastPosition = newPosition
    }

    private mutating func append(_ kind: ListeningEventKind, at moment: PlaybackMoment, origin: ListeningOrigin = .system,
                                 cause: ListeningCause? = nil, destination: TimeInterval? = nil,
                                 elapsed: TimeInterval? = nil, actionID: UUID? = nil) {
        details.events.append(ListeningEvent(kind: kind, time: moment.date, position: position, origin: origin,
                                             cause: cause, destination: destination, elapsed: elapsed, actionID: actionID))
        details.lastRecordedAt = moment.date
    }
}

extension ListeningPlay {
    /// A play counts toward Most Played after this long, or once it reaches the end of the song.
    static let minimumPlaySeconds: TimeInterval = 30
    /// Pressing Next counts as a skip only before this fraction of the song has played.
    static let skipCutoff = 0.85

    var countsAsPlay: Bool { reachedEnd || secondsListened >= Self.minimumPlaySeconds }

    /// Skips are songs ended with Next, from the app or the Lock Screen, before they were mostly over.
    /// Going back, picking another song, and interruptions are left out because they don't say the song was unwanted.
    var countsAsSkip: Bool {
        guard let details, let end = details.end, end.cause == .next else { return false }
        if let duration = details.duration, duration > 0, end.position >= duration * Self.skipCutoff { return false }
        return true
    }
}
