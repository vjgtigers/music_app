import ActivityKit
import Foundation

/// What a ride's Live Activity shows on the Lock Screen and in the Dynamic Island.
/// Both the app, which starts and updates it, and the NeedleLogWidgets extension, which draws it, compile this file.
struct RideActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Meters recorded so far.
        var distance: Double
        /// The latest GPS speed in meters per second, if there is one.
        var speed: Double?
        /// The fastest GPS speed so far in meters per second.
        var topSpeed: Double?
        /// When the latest GPS fix arrived. Nil while waiting for the first one.
        var lastFixAt: Date?
        /// The title of the song playing, if music is playing.
        var song: String?
        /// Set once the ride is finished and saved.
        var endedAt: Date?
        /// The units chosen in the app, which the extension can't read itself.
        var unit: DistanceUnit
    }

    let startedAt: Date

    /// Opens the Rides tab when the Live Activity is tapped. The app registers the needlelog scheme for it.
    static let rideURL = URL(string: "needlelog://ride")!
}
