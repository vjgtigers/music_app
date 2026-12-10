import Foundation

/// Whether rides are shown in miles, mph and feet, or kilometers, km/h and meters. Chosen in Settings › Appearance.
/// The app, the NeedleLogWidgets extension and the history checks all compile this file.
enum DistanceUnit: String, CaseIterable, Codable {
    case miles = "Miles"
    case kilometers = "Kilometers"

    static let storageKey = "distanceUnit"

    /// Kilometers where the region uses the metric system; miles in the US and the UK.
    static var regionDefault: DistanceUnit { Locale.current.measurementSystem == .metric ? .kilometers : .miles }

    /// The chosen unit, for code that runs outside the app's screens, such as Siri and spoken announcements.
    static var current: DistanceUnit {
        UserDefaults.standard.string(forKey: storageKey).flatMap(DistanceUnit.init(rawValue:)) ?? regionDefault
    }

    var metersPerUnit: Double { self == .miles ? 1_609.344 : 1_000 }

    /// Miles or kilometers, from meters.
    func distance(_ meters: Double) -> Double { meters / metersPerUnit }

    /// Miles or kilometers per hour, from meters per second.
    func speed(_ metersPerSecond: Double) -> Double { metersPerSecond * 3_600 / metersPerUnit }

    /// Meters per second, from miles or kilometers per hour.
    func metersPerSecond(_ speed: Double) -> Double { speed * metersPerUnit / 3_600 }

    /// Feet or meters, from meters, for elevation.
    func height(_ meters: Double) -> Double { self == .miles ? meters * 3.28084 : meters }

    var distanceSymbol: String { self == .miles ? "mi" : "km" }
    var speedSymbol: String { self == .miles ? "mph" : "km/h" }
    var heightSymbol: String { self == .miles ? "ft" : "m" }
    /// For chart axes, such as "Feet".
    var heightName: String { self == .miles ? "Feet" : "Meters" }

    /// Such as "12.34 mi".
    func distanceText(_ meters: Double, places: Int = 2) -> String {
        distance(meters).formatted(.number.precision(.fractionLength(places))) + " " + distanceSymbol
    }

    /// Such as "42.5 mph".
    func speedText(_ metersPerSecond: Double, places: Int = 1) -> String {
        speed(metersPerSecond).formatted(.number.precision(.fractionLength(places))) + " " + speedSymbol
    }

    /// Such as "1,250 ft".
    func heightText(_ meters: Double) -> String {
        height(meters).formatted(.number.precision(.fractionLength(0))) + " " + heightSymbol
    }

    /// The unit's spoken name for a whole number of them, such as "mile" for 1 and "miles" otherwise.
    func spokenName(count: Int) -> String {
        switch self {
        case .miles: count == 1 ? "mile" : "miles"
        case .kilometers: count == 1 ? "kilometer" : "kilometers"
        }
    }

    /// For a distance with a decimal part, such as "0.1 miles".
    var spokenPluralName: String { spokenName(count: 2) }

    var spokenSpeedName: String { self == .miles ? "miles per hour" : "kilometers per hour" }
}
