import SwiftUI

func rideSeconds(_ seconds: TimeInterval) -> String {
    seconds >= 60 ? playbackTime(seconds) : seconds.formatted(.number.precision(.fractionLength(1))) + " s"
}

extension EnvironmentValues {
    /// The units rides are shown in, chosen in Settings › Appearance.
    var distanceUnit: DistanceUnit {
        get { self[DistanceUnitKey.self] }
        set { self[DistanceUnitKey.self] = newValue }
    }
}

private struct DistanceUnitKey: EnvironmentKey {
    static var defaultValue: DistanceUnit { .regionDefault }
}

func rideDistance(_ meters: Double, _ unit: DistanceUnit) -> String {
    unit.distanceText(meters)
}

func rideSpeed(_ metersPerSecond: Double?, _ unit: DistanceUnit) -> String {
    guard let metersPerSecond else { return "Unavailable" }
    return unit.speedText(metersPerSecond)
}

let rideAccelerationNote = "Worked out from GPS speed changes over about 3 seconds, so short, sharp stops read "
    + "lower than they felt. Hard means 0.3 g or more."

/// Acceleration or braking as a positive number of g.
func rideAcceleration(_ metersPerSecondSquared: Double) -> String {
    (abs(metersPerSecondSquared) / RideAcceleration.gravity).formatted(.number.precision(.fractionLength(2))) + " g"
}

/// A hardest value from `summary`, telling no GPS speed data apart from none of that kind.
func rideAccelerationPeak(_ sample: RideAccelerationSample?, of summary: RideAccelerationSummary) -> String {
    guard summary.readingCount > 0 else { return "Unavailable" }
    return sample.map { rideAcceleration($0.acceleration) } ?? "None"
}

func replayAcceleration(_ metersPerSecondSquared: Double?) -> String {
    guard let metersPerSecondSquared else { return "Unavailable" }
    if abs(metersPerSecondSquared) < 0.02 * RideAcceleration.gravity { return "Steady" }
    return (metersPerSecondSquared < 0 ? "Braking " : "Speeding up ") + rideAcceleration(metersPerSecondSquared)
}

/// An elevation or climb in feet or meters, from meters.
func rideHeight(_ meters: Double, _ unit: DistanceUnit) -> String {
    unit.heightText(meters)
}

/// A lean as a positive number of degrees.
func rideDegrees(_ degrees: Double) -> String {
    abs(degrees).formatted(.number.precision(.fractionLength(0))) + "°"
}

/// Colors for music states and playback actions on the graphs.
func musicColor(_ name: String) -> Color {
    switch name {
    case "Playing": .teal
    case "Paused": .orange
    case "Skipped": .red
    case "Rewound": .purple
    case "Sought forward": .blue
    default: .gray.opacity(0.3)
    }
}

/// From blue when slow to red at `fraction` 1, the fastest part of the ride.
func routeSpeedColor(_ fraction: Double) -> Color {
    Color(hue: 0.6 * (1 - min(max(fraction, 0), 1)), saturation: 0.85, brightness: 0.9)
}

/// From pale yellow for gentle cornering or lean to deep red at `fraction` 1.
func routeCorneringColor(_ fraction: Double) -> Color {
    let fraction = min(max(fraction, 0), 1)
    return Color(hue: 0.14 * (1 - fraction), saturation: 0.35 + 0.6 * fraction, brightness: 0.95)
}

/// From green at the ride's lowest point to brown at its highest.
func routeElevationColor(_ fraction: Double) -> Color {
    let fraction = min(max(fraction, 0), 1)
    return Color(hue: 0.33 - 0.25 * fraction, saturation: 0.75, brightness: 0.8 - 0.25 * fraction)
}

/// Orange for braking and teal for speeding up, strongest at 0.3 g or more.
func routeAccelerationColor(_ metersPerSecondSquared: Double) -> Color {
    let strength = min(1, abs(metersPerSecondSquared) / RideAcceleration.hardThreshold)
    return (metersPerSecondSquared < 0 ? Color.orange : Color.teal).opacity(0.2 + 0.8 * strength)
}

func rideTimes(_ count: Int) -> String {
    switch count {
    case 0: "None"
    case 1: "Once"
    default: "\(count.formatted()) times"
    }
}

func signedRideSpeed(_ speed: Double?, _ unit: DistanceUnit) -> String {
    guard let speed else { return "Unavailable" }
    return (speed > 0 ? "+" : "") + rideSpeed(speed, unit)
}
