import ActivityKit
import Foundation

/// Shows the ride being recorded as a Live Activity on the Lock Screen and in the Dynamic Island,
/// drawn by the NeedleLogWidgets extension. It can be turned off in the iPhone's Settings › Needle Log.
@MainActor
final class RideActivityController {
    /// Updates go out at most this often. The elapsed time counts up on its own in between.
    private static let minimumUpdateGap: Duration = .seconds(5)
    /// Even when nothing shown has changed, an update goes out this often, so the activity doesn't go stale.
    private static let heartbeat: Duration = .seconds(20)
    /// Without an update for this long, the activity shows that there's been no recent GPS fix.
    private static let staleAfter: TimeInterval = 45
    /// A finished ride's summary stays on the Lock Screen this long, unless it's swiped away.
    private static let finishedRideShownFor: TimeInterval = 15 * 60

    private var activity: Activity<RideActivityAttributes>?
    private var lastState: RideActivityAttributes.ContentState?
    private var lastUpdate = ContinuousClock.now

    /// Ends activities left by a ride that wasn't finished, such as when the app was closed while recording.
    /// The app doesn't continue such a ride, so the activity would only show it frozen.
    static func endLeftovers() {
        for activity in Activity<RideActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Starts the activity for a new ride. This needs the app in the foreground, as it is when a ride starts.
    func start(_ ride: MotorcycleRide) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = Self.state(of: ride)
        activity = try? Activity.request(attributes: RideActivityAttributes(startedAt: ride.startedAt),
                                         content: Self.content(state), pushType: nil)
        lastState = state
        lastUpdate = .now
    }

    /// Sends the ride's latest figures, when something shown has changed or the heartbeat is due.
    func update(_ ride: MotorcycleRide) {
        guard let activity else { return }
        let sinceLast = lastUpdate.duration(to: .now)
        guard sinceLast >= Self.minimumUpdateGap else { return }
        let state = Self.state(of: ride)
        guard sinceLast >= Self.heartbeat || !Self.looksTheSame(state, lastState) else { return }
        lastState = state
        lastUpdate = .now
        Task { await activity.update(Self.content(state)) }
    }

    /// Shows the saved ride's distance and time for a while, then removes the activity.
    func end(_ ride: MotorcycleRide) {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        let content = ActivityContent(state: Self.state(of: ride), staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: .after(.now + Self.finishedRideShownFor)) }
    }

    private static func state(of ride: MotorcycleRide) -> RideActivityAttributes.ContentState {
        let player = PlaybackController.current
        return .init(distance: ride.distance, speed: ride.points.last?.usableSpeed, topSpeed: ride.topSpeed,
                     lastFixAt: ride.points.last?.time, song: player?.isPlaying == true ? player?.currentTrack?.title : nil,
                     endedAt: ride.endedAt, unit: .current)
    }

    private static func content(_ state: RideActivityAttributes.ContentState) -> ActivityContent<RideActivityAttributes.ContentState> {
        ActivityContent(state: state, staleDate: .now + staleAfter)
    }

    /// Whether two states would look alike: the same units, distance to a hundredth, speed to the whole number,
    /// song, and GPS state.
    private static func looksTheSame(_ state: RideActivityAttributes.ContentState,
                                     _ other: RideActivityAttributes.ContentState?) -> Bool {
        guard let other else { return false }
        let unit = state.unit
        func distance(_ meters: Double) -> Int { Int((unit.distance(meters) * 100).rounded()) }
        func speed(_ metersPerSecond: Double?) -> Int? { metersPerSecond.map { Int(unit.speed($0).rounded()) } }
        return unit == other.unit && distance(state.distance) == distance(other.distance)
            && speed(state.speed) == speed(other.speed) && speed(state.topSpeed) == speed(other.topSpeed)
            && state.song == other.song
            && (state.lastFixAt == nil) == (other.lastFixAt == nil)
    }
}
