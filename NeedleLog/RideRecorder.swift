import AppIntents
import Combine
import CoreLocation
import UIKit

// Core Location calls the delegate on the run loop where its manager was created.
@MainActor
final class RideRecorder: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    /// The setting that keeps the screen from locking while a ride is recorded.
    static let keepsScreenOnKey = "keepsScreenOnDuringRides"
    /// The setting that opens Ride Controls when recording starts.
    static let opensRideControlsKey = "opensRideControlsOnStart"
    /// The setting that starts music when recording starts.
    static let startsMusicKey = "startsMusicWithRides"
    /// The setting that pauses the music when a ride finishes.
    static let pausesMusicKey = "pausesMusicAfterRides"
    /// The setting that reads out the distance every so many miles or kilometers while recording. 0 turns it off.
    /// It's stored under its name from when it only counted miles, so the choice is kept.
    static let announcedDistanceKey = "announcedMilesDuringRides"

    @Published private(set) var activeRide: MotorcycleRide?
    @Published private(set) var rides: [MotorcycleRide] = []
    @Published private(set) var isStarting = false
    @Published private(set) var locationIssue: String?
    @Published private(set) var storageIssue: String?
    /// Set when a ride starts with the Ride Controls setting on; the Rides screen opens them and clears it.
    /// Kept here because a ride can start before that screen exists, such as from a shortcut.
    @Published var opensRideControls = false
    /// Counts runs of the Start Ride and Open Ride Controls shortcuts, and taps on the ride's Live Activity.
    /// The app shows the Rides tab for each one, so you can see the ride, including a run that launched the app
    /// before its tabs existed.
    @Published private(set) var ridesTabRequests = 0
    /// Counts runs of the Open Ride Controls shortcut; the Rides screen opens them for each one.
    @Published private(set) var rideControlsRequests = 0

    /// The app's recorder, for the Start Ride shortcut, which runs outside the app's views.
    private(set) static weak var current: RideRecorder?
    /// Set when the Start Ride shortcut runs before the app has made its recorder, which then starts the ride.
    static var startsWhenCreated = false

    private let manager = CLLocationManager()
    private var store: RideFiles?
    private var unsaved: [UUID: MotorcycleRide] = [:]
    private var lastSave = ContinuousClock.now
    /// The distance setting, the unit, and how many of its steps the ride had passed at the last GPS fix.
    private var announcedDistance: (interval: Int, unit: DistanceUnit, steps: Int)?
    private let liveActivity = RideActivityController()

    override init() {
        super.init()
        do {
            let store = try RideFiles()
            self.store = store
            let archive = try store.load()
            rides = archive.rides.sorted { $0.startedAt > $1.startedAt }
            if archive.unreadable { storageIssue = "Some saved rides couldn’t be opened." }
        } catch {
            storageIssue = "Couldn’t open ride history. Check your available device storage."
        }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        Self.current = self
        RideActivityController.endLeftovers()
        if Self.startsWhenCreated {
            Self.startsWhenCreated = false
            startFromShortcut()
        }
    }

    /// Starts a ride for the Start Ride shortcut and brings up the Rides tab, even when a ride is already going.
    func startFromShortcut() {
        ridesTabRequests += 1
        start()
    }

    /// Brings up the Rides tab, for a tap on the ride's Live Activity.
    func showRidesTab() {
        ridesTabRequests += 1
    }

    /// Brings up the Rides tab and opens Ride Controls, for the Open Ride Controls shortcut.
    func openRideControlsFromShortcut() {
        ridesTabRequests += 1
        rideControlsRequests += 1
    }

    func start() {
        guard activeRide == nil, !isStarting else { return }
        isStarting = true
        locationIssue = nil
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            applyAuthorization()
        }
    }

    func finish() {
        guard var ride = activeRide else { return }
        opensRideControls = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        ride.endedAt = max(.now, ride.lastRecordedAt)
        liveActivity.end(ride)
        activeRide = nil
        rides.insert(ride, at: 0)
        persist(ride)
        updateScreenLock()
        if UserDefaults.standard.bool(forKey: Self.pausesMusicKey) { PlaybackController.current?.pauseAfterRide() }
        // Saves how far into the playing song you are, so the ride's song list includes it however the ride ended:
        // in the app, from Siri, or because location access was turned off.
        PlaybackController.current?.checkpoint()
    }

    /// Keeps the screen on during a ride when the setting asks for it, and lets it lock again otherwise.
    /// True while Ride Controls is open, which keeps the screen on whatever the setting.
    var showsRideControls = false {
        didSet { updateScreenLock() }
    }

    func updateScreenLock() {
        UIApplication.shared.isIdleTimerDisabled = showsRideControls
            || (activeRide != nil && UserDefaults.standard.bool(forKey: Self.keepsScreenOnKey))
    }

    func cancelStart() { isStarting = false }

    /// Deletes every finished ride. A ride that is still being recorded is kept.
    func deleteFinishedRides() {
        guard let store else { return }
        var remaining: [MotorcycleRide] = []
        for ride in rides {
            if store.remove(ride) {
                unsaved.removeValue(forKey: ride.id)
            } else {
                remaining.append(ride)
            }
        }
        rides = remaining
    }

    /// Names a saved ride, or clears its name when `name` is blank.
    func rename(_ ride: MotorcycleRide, to name: String) {
        guard let index = rides.firstIndex(where: { $0.id == ride.id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        rides[index].name = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
        persist(rides[index])
    }

    /// Deletes one saved ride. The ride being recorded can't be deleted.
    func delete(_ ride: MotorcycleRide) {
        guard ride.id != activeRide?.id, let store else { return }
        if store.remove(ride) {
            unsaved.removeValue(forKey: ride.id)
            rides.removeAll { $0.id == ride.id }
        } else {
            storageIssue = "Couldn’t delete the ride. Try again."
        }
    }

    func checkpoint() {
        if let activeRide { unsaved[activeRide.id] = activeRide }
        for ride in Array(unsaved.values) { persist(ride) }
    }

    func becameActive() {
        applyAuthorization()
        checkpoint()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        applyAuthorization()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard var ride = activeRide else { return }
        let awaitingFirstFix = ride.points.isEmpty
        var accepted = false
        for location in locations {
            let speed = (0...4).contains(location.speedAccuracy) && location.speed >= 0 ? location.speed : nil
            // A negative vertical accuracy means the altitude is unknown.
            let altitude = location.verticalAccuracy > 0 && location.verticalAccuracy <= 30 ? location.altitude : nil
            let point = RidePoint(time: location.timestamp, latitude: location.coordinate.latitude,
                                  longitude: location.coordinate.longitude, horizontalAccuracy: location.horizontalAccuracy,
                                  speed: speed, altitude: altitude)
            if ride.append(point) { accepted = true }
        }
        guard accepted else { return }
        activeRide = ride
        liveActivity.update(ride)
        locationIssue = nil
        announceDistanceIfDue(ride)
        if awaitingFirstFix || lastSave.duration(to: .now) >= .seconds(10) { persist(ride) }
    }

    /// Reads out the distance and time each time the ride passes another step of the chosen number of miles
    /// or kilometers.
    private func announceDistanceIfDue(_ ride: MotorcycleRide) {
        let interval = UserDefaults.standard.integer(forKey: Self.announcedDistanceKey)
        guard interval > 0 else {
            announcedDistance = nil
            return
        }
        let unit = DistanceUnit.current
        let steps = Int(unit.distance(ride.distance)) / interval
        // Turning the setting on or changing it or the units mid-ride counts from where the ride is, rather than
        // announcing a distance already passed.
        if let last = announcedDistance, last.interval == interval, last.unit == unit, steps > last.steps {
            PlaybackController.current?.announce(ride.spokenMilestone(steps * interval, unit, at: .now))
        }
        announcedDistance = (interval, unit, steps)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard activeRide != nil else { return }
        if (error as? CLError)?.code == .denied {
            finish()
            locationIssue = "Location access ended during the ride."
        } else {
            locationIssue = "Waiting for GPS. Recording will continue when a fix is available."
        }
    }

    private func applyAuthorization() {
        let authorized = manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
        if activeRide != nil {
            if !authorized || manager.accuracyAuthorization != .fullAccuracy {
                finish()
                locationIssue = "Precise Location access ended during the ride."
            }
            return
        }
        guard isStarting, manager.authorizationStatus != .notDetermined else { return }
        guard authorized else {
            isStarting = false
            locationIssue = "Allow location access while using Needle Log to record a ride."
            return
        }
        guard manager.accuracyAuthorization == .fullAccuracy else {
            isStarting = false
            locationIssue = "Turn on Precise Location for Needle Log to record your route."
            return
        }
        // Foreground start keeps this explicit session eligible for background location delivery.
        guard UIApplication.shared.applicationState == .active else { return }
        isStarting = false
        let ride = MotorcycleRide()
        do {
            guard let store else { throw CocoaError(.fileWriteUnknown) }
            try store.save(ride)
        } catch {
            storageIssue = "Couldn’t start a saved ride. Check available device storage."
            return
        }
        lastSave = .now
        activeRide = ride
        liveActivity.start(ride)
        announcedDistance = nil
        opensRideControls = UserDefaults.standard.bool(forKey: Self.opensRideControlsKey)
        if UserDefaults.standard.bool(forKey: Self.startsMusicKey) { PlaybackController.current?.playForRide() }
        updateScreenLock()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    private func persist(_ ride: MotorcycleRide) {
        do {
            guard let store else { throw CocoaError(.fileWriteUnknown) }
            try store.save(ride)
            lastSave = .now
            unsaved.removeValue(forKey: ride.id)
            if unsaved.isEmpty { storageIssue = nil }
        } catch {
            unsaved[ride.id] = ride
            storageIssue = "Ride data couldn’t be saved. Check available device storage."
        }
    }
}

private struct RideFiles {
    private let folder: URL

    init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        folder = support.appendingPathComponent("NeedleLog", isDirectory: true).appendingPathComponent("Rides", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func load() throws -> (rides: [MotorcycleRide], unreadable: Bool) {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        let decoder = JSONDecoder()
        var rides: [MotorcycleRide] = []
        var unreadable = false
        for url in urls where url.pathExtension == "json" {
            do {
                rides.append(try decoder.decode(MotorcycleRide.self, from: Data(contentsOf: url)))
            } catch {
                unreadable = true
            }
        }
        return (rides, unreadable)
    }

    /// Returns whether the ride's file is gone.
    func remove(_ ride: MotorcycleRide) -> Bool {
        let url = folder.appendingPathComponent(ride.id.uuidString).appendingPathExtension("json")
        try? FileManager.default.removeItem(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }

    func save(_ ride: MotorcycleRide) throws {
        let url = folder.appendingPathComponent(ride.id.uuidString).appendingPathExtension("json")
        try JSONEncoder().encode(ride).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Starts recording a ride from Siri, the Shortcuts app, or the Action Button.
struct StartRideIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Ride"
    static let description = IntentDescription("Starts recording a ride in Needle Log.")
    // Location permission can only be asked for, and recording only started, with the app open.
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if let recorder = RideRecorder.current {
            recorder.startFromShortcut()
        } else {
            RideRecorder.startsWhenCreated = true
        }
        return .result()
    }
}

/// Stops recording and saves the ride, after asking, since a finished ride can't be continued.
struct FinishRideIntent: AppIntent {
    static let title: LocalizedStringResource = "Finish Ride"
    static let description = IntentDescription("Stops recording the current ride in Needle Log and saves it.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard RideRecorder.current?.activeRide != nil else {
            return .result(dialog: "No ride is being recorded.")
        }
        // Asking first needs iOS 18. Earlier, the ride is finished in the app, where Finish Ride asks.
        guard #available(iOS 18, *) else {
            return .result(dialog: "Finish the ride from the Rides tab in Needle Log.")
        }
        try await requestConfirmation(dialog: "Finish this ride? A finished ride can’t be continued.")
        // The ride may have been finished in the app while the question was up.
        guard let recorder = RideRecorder.current, recorder.activeRide != nil else {
            return .result(dialog: "No ride is being recorded.")
        }
        let finishedID = recorder.activeRide?.id
        recorder.finish()
        guard let ride = recorder.rides.first(where: { $0.id == finishedID }) else {
            return .result(dialog: "Ride saved.")
        }
        return .result(dialog: "Ride saved. \(ride.spokenSummary(at: .now, in: .current))")
    }
}

/// Siri runs a shortcut only when what's said matches one of its phrases, nearly word for word
/// unless the build includes flexible-matching assets, so each one lists the likely wordings.
/// Opens Ride Controls, the very large playback buttons for riding, such as from the Action Button.
struct OpenRideControlsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Ride Controls"
    static let description = IntentDescription("Opens Ride Controls in Needle Log: very large playback buttons, and Start or Finish Ride.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        // When the shortcut launches the app, its recorder is made a moment later.
        for _ in 0..<30 where RideRecorder.current == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        RideRecorder.current?.openRideControlsFromShortcut()
        return .result()
    }
}

/// Tells you how the ride being recorded is going, hands-free. It runs without opening the app.
struct RideStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Ride Status"
    static let description = IntentDescription("Tells you the distance, time and top speed of the ride Needle Log is recording.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let ride = RideRecorder.current?.activeRide else {
            return .result(dialog: "No ride is being recorded.")
        }
        return .result(dialog: "\(ride.spokenStatus(at: .now, in: .current))")
    }
}

struct NeedleLogShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRideIntent(),
            phrases: [
                "Start a ride in \(.applicationName)",
                "Start a ride with \(.applicationName)",
                "Start my ride in \(.applicationName)",
                "Start recording a ride with \(.applicationName)",
                "Record a ride in \(.applicationName)",
            ],
            shortTitle: "Start Ride",
            systemImageName: "location.fill"
        )
        AppShortcut(
            intent: RideStatusIntent(),
            phrases: [
                "How's my ride in \(.applicationName)",
                "How is my ride going in \(.applicationName)",
                "How far have I ridden in \(.applicationName)",
                "How long have I been riding in \(.applicationName)",
                "Ride status in \(.applicationName)",
            ],
            shortTitle: "Ride Status",
            systemImageName: "speedometer"
        )
        AppShortcut(
            intent: OpenRideControlsIntent(),
            phrases: [
                "Open Ride Controls in \(.applicationName)",
                "Show Ride Controls in \(.applicationName)",
                "Open Ride Controls with \(.applicationName)",
                "Ride Controls in \(.applicationName)",
            ],
            shortTitle: "Ride Controls",
            systemImageName: "hand.tap"
        )
        AppShortcut(
            intent: ShuffleSongsIntent(),
            phrases: [
                "Shuffle \(\.$songs) in \(.applicationName)",
                "Shuffle \(\.$songs) with \(.applicationName)",
                "Shuffle my \(\.$songs) in \(.applicationName)",
                "Shuffle my \(\.$songs) with \(.applicationName)",
                "Shuffle \(.applicationName)",
            ],
            shortTitle: "Shuffle Songs",
            systemImageName: "shuffle"
        )
        AppShortcut(
            intent: FavoriteCurrentSongIntent(),
            phrases: [
                "Favorite this song in \(.applicationName)",
                "Favorite the song in \(.applicationName)",
                "Favorite song in \(.applicationName)",
                "Favorite this in \(.applicationName)",
                "Like this song in \(.applicationName)",
                "Love this song in \(.applicationName)",
                "Add this song to favorites in \(.applicationName)",
                "Add this song to my favorites in \(.applicationName)",
            ],
            shortTitle: "Favorite Song",
            systemImageName: "heart"
        )
        AppShortcut(
            intent: CurrentSongIntent(),
            phrases: [
                "What's playing in \(.applicationName)",
                "What song is this in \(.applicationName)",
                "What song is playing in \(.applicationName)",
                "What's this song in \(.applicationName)",
                "What am I listening to in \(.applicationName)",
            ],
            shortTitle: "What’s Playing",
            systemImageName: "music.note"
        )
        AppShortcut(
            intent: FinishRideIntent(),
            phrases: [
                "Finish my ride in \(.applicationName)",
                "Finish the ride in \(.applicationName)",
                "End my ride in \(.applicationName)",
                "Stop my ride in \(.applicationName)",
                "Stop recording my ride with \(.applicationName)",
            ],
            shortTitle: "Finish Ride",
            systemImageName: "flag.checkered"
        )
    }
}

/// One wording of a shortcut, shown in Settings › Siri & Shortcuts.
struct ShortcutPhraseExample: Identifiable {
    let title: String
    let phrase: String
    let systemImage: String
    var id: String { title }
}

extension NeedleLogShortcuts {
    // Each phrase must stay in its shortcut's phrase list above, with the app's name filled in.
    static let rideExamples = [
        ShortcutPhraseExample(title: "Start Ride", phrase: "Start a ride in Needle Log", systemImage: "location.fill"),
        ShortcutPhraseExample(title: "Ride Status", phrase: "How’s my ride in Needle Log", systemImage: "speedometer"),
        ShortcutPhraseExample(title: "Ride Controls", phrase: "Open Ride Controls in Needle Log", systemImage: "hand.tap"),
        ShortcutPhraseExample(title: "Finish Ride", phrase: "Finish my ride in Needle Log", systemImage: "flag.checkered"),
    ]
    static let musicExamples = [
        ShortcutPhraseExample(title: "Shuffle Songs", phrase: "Shuffle my favorites in Needle Log", systemImage: "shuffle"),
        ShortcutPhraseExample(title: "What’s Playing", phrase: "What’s playing in Needle Log", systemImage: "music.note"),
        ShortcutPhraseExample(title: "Favorite Song", phrase: "Favorite this song in Needle Log", systemImage: "heart"),
    ]
}
