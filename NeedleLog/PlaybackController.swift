import AppIntents
import AVFoundation
import Combine
import Foundation
import MediaPlayer

@MainActor
final class PlaybackController: ObservableObject {
    static let maxPlaylistPreloadCount = 3
    /// The app's player, for shortcuts, which run outside the app's views.
    private(set) static weak var current: PlaybackController?

    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var showsBuffering = false
    @Published var playbackIssue: String?
    /// When the sleep timer pauses playback, or nil when no timed sleep timer is set.
    @Published private(set) var sleepTimerEnd: Date?
    /// True when the sleep timer stops playback as the current song ends.
    @Published private(set) var sleepsAtEndOfSong = false
    /// Whether the queue or the current song plays again when it ends. Kept between launches.
    @Published private(set) var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: repeatModeKey) ?? "") ?? .off

    enum RepeatMode: String {
        case off, all, one
    }

    static let repeatModeKey = "repeatMode"

    private let library: MusicLibrary
    private let drive: GoogleDriveConnection
    private let artwork: TrackArtworkStore
    private let audioSession = AVAudioSession.sharedInstance()
    private let commandCenter = MPRemoteCommandCenter.shared()
    // `standardPlayer` is the original single-song player. `gaplessPlayer` is only used while Gapless Playback is on.
    private let standardPlayer: AVPlayer
    private let gaplessPlayer = AVQueuePlayer()
    private var audio: AVPlayer
    private let drivePreloader: DrivePreloader
    private var driveLoader: DriveResourceLoader?
    private(set) var queue: [Track] = []
    private var queueIndex = 0
    private var isPlaylistQueue = false
    private var playlistPreloadCount = 0
    private var listeningSession: ListeningSession?
    private var pendingSeek: UUID?
    private var restartAtBeginning = false
    private var retryNeeded = false
    private var lastCheckpoint = -Double.infinity
    private var timeObserver: Any?
    private var rateObserver: NSKeyValueObservation?
    private var itemObservers: [NSKeyValueObservation] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var bufferingIndicatorTask: Task<Void, Never>?
    private var tagTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var notificationTokens: [NSObjectProtocol] = []
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var timeObserverPlayer: AVPlayer?
    private var gaplessEnabled = false
    private var gaplessNext: GaplessNext?
    private var gaplessAttemptedIndex: Int?
    private var playingItem: AVPlayerItem?
    private var skipSilenceEnabled = false
    private var silenceTrims: [String: SongSilence] = [:]
    private var silenceTasks: [String: Task<Void, Never>] = [:]
    private var silenceFailures: Set<String> = []
    private var didApplyLeadingTrim = false
    private var artworkSubscription: AnyCancellable?
    private var removalSubscription: AnyCancellable?
    private var nowPlayingArtworkLookup: TrackArtworkKey?
    private var resumeEnabled = false
    private var attemptedResume = false
    /// Where the current song starts once its audio is ready, for a song restored from the last session.
    /// While it is set and the audio is loading, `pendingSeek` holds playback back.
    private var startPosition: TimeInterval?
    /// True while playback is paused by an audio interruption, such as a call, that it may come back from.
    private var pausedByInterruption = false
    private var sleepTask: Task<Void, Never>?
    /// The sleep timer's fade, from 1 down to 0.
    private var fadeLevel: Float = 1
    /// Lowered while a song's title is read out.
    private var duckLevel: Float = 1
    private let announcer = SongAnnouncer()
    private var lastAnnouncedTrackID: UUID?

    private static let silenceTrimsKey = "songSilenceTrims"

    /// The next song, already queued behind the current one so playback continues without a pause.
    private struct GaplessNext {
        let index: Int
        let item: AVPlayerItem
        let loader: DriveResourceLoader?
    }

    /// Start preparing the next song this many seconds before the current one ends.
    private static let gaplessLeadTime: TimeInterval = 15
    /// How long the timed sleep timer takes to fade the music out before pausing.
    private static let sleepFadeDuration: TimeInterval = 10
    /// The setting, in Rides, that reads out each new song while a ride records.
    static let announcesSongsKey = "announcesSongsDuringRides"
    /// How loud the music stays, as a fraction, while a song's title is read out.
    private static let announcementMusicLevel: Float = 0.3

    var hasNext: Bool { queue.indices.contains(queueIndex + 1) }
    /// True when Next has somewhere to go: the next song, or back to the first while the queue repeats.
    var canPlayNext: Bool { hasNext || (repeatMode == .all && !queue.isEmpty) }
    /// True when at least two songs follow the current one.
    var canShuffleUpcoming: Bool { queue.count - queueIndex > 2 }
    var currentQueueIndex: Int? { queue.indices.contains(queueIndex) ? queueIndex : nil }
    var recordingPlayID: UUID? { listeningSession?.id }

    /// The silence found at the edges of the current song, once its offline file has been scanned.
    private var currentTrim: SongSilence? {
        guard skipSilenceEnabled, let currentTrack else { return nil }
        return silenceTrims[currentTrack.id.uuidString]
    }

    private var trimStart: TimeInterval { currentTrim?.leading ?? 0 }

    private var usesGaplessPlayer: Bool { gaplessEnabled && audio === gaplessPlayer }

    /// True from the moment the queue player moves on until the finished song's end is processed.
    private var isMidTransition: Bool { gaplessNext != nil && audio.currentItem !== playingItem }

    init(library: MusicLibrary, drive: GoogleDriveConnection, artwork: TrackArtworkStore) {
        self.library = library
        self.drive = drive
        self.artwork = artwork
        drivePreloader = DrivePreloader(connection: drive)
        let standard = AVPlayer()
        standardPlayer = standard
        audio = standard
        // Without a queued next song, the queue player pauses at the end of a song like the standard player.
        gaplessPlayer.actionAtItemEnd = .pause
        attachObservers(to: standard)
        silenceTrims = Self.loadSilenceTrims()
        artworkSubscription = artwork.updates.sink { [weak self] key in
            MainActor.assumeIsolated { self?.artworkUpdated(key) }
        }
        removalSubscription = library.trackRemovals.sink { [weak self] ids in
            MainActor.assumeIsolated { self?.tracksRemoved(ids) }
        }
        registerSystemControls()
        observeAudioSession()
        Self.current = self
    }

    /// Starts music for a ride that just began: what was paused carries on, or with nothing queued, the library shuffles.
    func playForRide() {
        guard !isPlaying else { return }
        if currentTrack != nil {
            togglePlayback()
        } else {
            shuffleLibrary(favoritesOnly: false)
        }
    }

    /// Adds the playing song to favorites, for the shortcut. Returns false when nothing is playing or it wasn't saved.
    func favoriteCurrentTrack() -> Bool {
        guard let currentTrack else { return false }
        return library.isFavorite(currentTrack) || library.setFavorite(currentTrack, to: true)
    }

    /// Plays every playable song, or only favorites, shuffled as a new queue. Returns how many songs were queued.
    @discardableResult
    func shuffleLibrary(favoritesOnly: Bool) -> Int {
        let favorites = Set(library.snapshot.favoriteTrackIDs)
        let tracks = library.snapshot.tracks
            .filter { (!favoritesOnly || favorites.contains($0.id)) && $0.canPlay(inDriveAccount: drive.account?.id) }
            .shuffled()
        guard let first = tracks.first else { return 0 }
        play(first, in: tracks)
        return tracks.count
    }

    deinit {
        sleepTask?.cancel()
        bufferingIndicatorTask?.cancel()
        artworkTask?.cancel()
        if let timeObserver, let timeObserverPlayer { timeObserverPlayer.removeTimeObserver(timeObserver) }
        for token in notificationTokens + itemNotifications {
            NotificationCenter.default.removeObserver(token)
        }
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
    }

    func play(_ track: Track, in tracks: [Track], fromPlaylist: Bool = false) {
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        let sameTrack = track.id == currentTrack?.id || (track.driveSource != nil && track.driveSource == currentTrack?.driveSource)
        start(at: index, in: tracks, fromPlaylist: fromPlaylist, cause: sameTrack ? .replay : .selection, origin: .app)
    }

    func setPlaylistPreloadCount(_ count: Int) {
        playlistPreloadCount = min(max(count, 0), Self.maxPlaylistPreloadCount)
        updatePlaylistPreloading()
    }

    /// Takes effect from the next song the person starts. Turning it off returns to the original player.
    func setGaplessPlayback(_ enabled: Bool) {
        gaplessEnabled = enabled
        if !enabled { discardGaplessNext() }
        selectPlayer()
    }

    var silenceScanCount: Int { silenceTrims.count }

    var silenceScanBytes: Int { (try? JSONEncoder().encode(silenceTrims).count) ?? 0 }

    /// Forgets every saved silence scan. Songs are scanned again when they next play with Skip Silence on.
    func clearSilenceScans() {
        for task in silenceTasks.values { task.cancel() }
        silenceTasks.removeAll()
        silenceFailures.removeAll()
        silenceTrims.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.silenceTrimsKey)
    }

    /// At launch, brings back the last queue and song, paused at the saved spot. Turning it off forgets the saved session.
    func setResumeLastSession(_ enabled: Bool) {
        resumeEnabled = enabled
        if !enabled {
            ResumeStore.clear()
        } else if attemptedResume {
            saveResumeState(includingQueue: true)
        } else {
            restoreLastSession()
        }
        attemptedResume = true
    }

    /// Skips the silent stretches at the start and end of offline songs.
    func setSkipSilence(_ enabled: Bool) {
        skipSilenceEnabled = enabled
        guard enabled else { return }
        prepareSilenceTrims()
        applyLeadingTrimIfNeeded()
    }

    /// Pauses playback after `duration`, replacing any sleep timer already set. The music fades out over the last
    /// few seconds instead of stopping abruptly.
    func setSleepTimer(after duration: TimeInterval) {
        cancelSleepTimer()
        sleepTimerEnd = .now.addingTimeInterval(duration)
        sleepTask = Task { [weak self] in
            let fade = min(Self.sleepFadeDuration, duration)
            try? await Task.sleep(for: .seconds(duration - fade))
            let steps = 20
            for step in 1...steps {
                // Cancelling the timer puts the volume back.
                guard !Task.isCancelled else { return }
                self?.setFadeLevel(1 - Float(step) / Float(steps))
                try? await Task.sleep(for: .seconds(fade / Double(steps)))
            }
            guard !Task.isCancelled else { return }
            self?.sleepTimerEnded()
        }
    }

    private func setFadeLevel(_ level: Float) {
        fadeLevel = level
        applyVolume()
    }

    /// Sets both players' volume, since either may be the one playing, from the sleep fade and any announcement.
    private func applyVolume() {
        let volume = fadeLevel * duckLevel
        standardPlayer.volume = volume
        gaplessPlayer.volume = volume
    }

    /// Reads out a new song's title and artist while a ride records, when that's turned on in Rides, with the
    /// music lowered so the words can be heard in a helmet.
    private func announceIfRiding(_ track: Track, cause: ListeningCause) {
        guard UserDefaults.standard.bool(forKey: Self.announcesSongsKey), RideRecorder.current?.activeRide != nil else { return }
        // Repeating one song plays it again and again; its title is read out once.
        guard cause != .autoplay || track.id != lastAnnouncedTrackID else { return }
        lastAnnouncedTrackID = track.id
        announce([track.title, track.artist.map { "by " + $0 }].compactMap { $0 }.joined(separator: " "))
    }

    /// Reads short text aloud, such as a song's title or a ride's distance, with the music lowered meanwhile.
    func announce(_ text: String) {
        announcer.speak(text) { [weak self] speaking in
            self?.duckLevel = speaking ? Self.announcementMusicLevel : 1
            self?.applyVolume()
        }
    }

    /// Steps through repeat off, the whole queue, and the current song.
    func cycleRepeatMode() {
        switch repeatMode {
        case .off: setRepeatMode(.all)
        case .all: setRepeatMode(.one)
        case .one: setRepeatMode(.off)
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.repeatModeKey)
        updateRepeatCommand()
        updateCommandAvailability()
        // As with the sleep timer, a song the queue player has lined up would otherwise play instead of the repeat.
        if mode == .one, !isMidTransition {
            discardGaplessNext()
            gaplessAttemptedIndex = nil
        }
    }

    /// Shows the repeat setting to Lock Screen and car controls that offer one.
    private func updateRepeatCommand() {
        commandCenter.changeRepeatModeCommand.currentRepeatType = switch repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
    }

    /// Stops playback when the current song ends, replacing any sleep timer already set.
    func setSleepTimerToEndOfSong() {
        cancelSleepTimer()
        sleepsAtEndOfSong = true
        // The queue player would go straight on to a song it has already lined up. Once it has started that song,
        // the timer applies to it instead.
        if !isMidTransition {
            discardGaplessNext()
            gaplessAttemptedIndex = nil
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
        sleepsAtEndOfSong = false
        setFadeLevel(1)
    }

    private func sleepTimerEnded() {
        sleepTask = nil
        sleepTimerEnd = nil
        pause(origin: .system)
        setFadeLevel(1)
    }

    /// Pauses when a ride finishes, with that turned on in Rides.
    func pauseAfterRide() {
        pause(origin: .app)
    }

    func togglePlayback(origin: ListeningOrigin = .app) {
        if isPlaying { pause(origin: origin) } else { resume(origin: origin) }
    }

    func playNext(origin: ListeningOrigin = .app) {
        guard canPlayNext else { return }
        start(at: hasNext ? queueIndex + 1 : 0, in: queue, fromPlaylist: isPlaylistQueue, cause: .next, origin: origin)
    }

    func playQueuedTrack(at index: Int) {
        guard queue.indices.contains(index), index != queueIndex else { return }
        start(at: index, in: queue, fromPlaylist: isPlaylistQueue, cause: .selection, origin: .app)
    }

    /// Moves a song to a new place in the queue. The current song keeps playing; only the order around it changes.
    func moveQueuedTrack(from source: Int, to destination: Int) {
        guard source != destination, queue.indices.contains(source), queue.indices.contains(destination) else { return }

        func movedIndex(_ index: Int) -> Int {
            if index == source { return destination }
            if source < index && index <= destination { return index - 1 }
            if destination <= index && index < source { return index + 1 }
            return index
        }

        queue.insert(queue.remove(at: source), at: destination)
        queueIndex = movedIndex(queueIndex)
        if let next = gaplessNext {
            gaplessNext = GaplessNext(index: movedIndex(next.index), item: next.item, loader: next.loader)
            // A song already queued for gapless playback is let go once it no longer follows the current one.
            // While the queue player is already moving on to it, it is kept so the hand-over still finds it.
            if movedIndex(next.index) != queueIndex + 1 && !isMidTransition { discardGaplessNext() }
        }
        gaplessAttemptedIndex = gaplessNext?.index
        queueChanged()
    }

    /// Takes the song at `index` out of the queue. The playing song stays.
    func removeQueuedTrack(at index: Int) {
        guard queue.indices.contains(index), index != queueIndex else { return }
        if let next = gaplessNext {
            if next.index == index {
                // The queue player is already playing it, so it stays until the hand-over.
                guard !isMidTransition else { return }
                discardGaplessNext()
            } else if next.index > index {
                gaplessNext = GaplessNext(index: next.index - 1, item: next.item, loader: next.loader)
            }
        }
        queue.remove(at: index)
        if index < queueIndex { queueIndex -= 1 }
        gaplessAttemptedIndex = gaplessNext?.index
        queueChanged()
    }

    /// True when the playing song can be taken out of the queue, with another song to move on to.
    var canRemoveCurrentTrack: Bool { queue.count > 1 && canPlayNext }

    /// Takes the playing song out of the queue and plays the next one, or the first while the queue repeats.
    /// Moving on counts as a skip in History.
    func removeCurrentTrack() {
        guard canRemoveCurrentTrack, !isMidTransition else { return }
        let removed = queueIndex
        playNext()
        // Moving on can fail, such as for a Google Drive song whose account is signed out. The song then stays.
        guard queueIndex != removed else { return }
        removeQueuedTrack(at: removed)
    }

    /// Removes every song after the current one.
    func clearUpcoming() {
        guard hasNext, !isMidTransition else { return }
        discardGaplessNext()
        queue.removeSubrange((queueIndex + 1)...)
        gaplessAttemptedIndex = nil
        queueChanged()
    }

    /// Shuffles the songs after the current one.
    func shuffleUpcoming() {
        // While the queue player is moving on to the next song, that song stays where it is.
        let first = (isMidTransition ? gaplessNext?.index ?? queueIndex : queueIndex) + 1
        guard first < queue.count - 1 else { return }
        if !isMidTransition {
            discardGaplessNext()
            gaplessAttemptedIndex = nil
        }
        queue[first...].shuffle()
        queueChanged()
    }

    /// Saves and shows a queue whose songs were added, removed or moved.
    private func queueChanged() {
        prepareSilenceTrims()
        saveResumeState(includingQueue: true)
        objectWillChange.send()
        updatePlaylistPreloading()
        updateNowPlaying()
    }

    /// Puts songs right after the current one. With nothing queued, they start playing.
    func playAfterCurrent(_ tracks: [Track]) {
        // While the queue player is moving on to the next song, that song is the one to follow.
        let playingIndex = isMidTransition ? gaplessNext?.index ?? queueIndex : queueIndex
        insertIntoQueue(tracks, at: playingIndex + 1)
    }

    /// Adds songs to the end of the queue. With nothing queued, they start playing.
    func addToQueue(_ tracks: [Track]) {
        insertIntoQueue(tracks, at: queue.count)
    }

    private func insertIntoQueue(_ tracks: [Track], at index: Int) {
        guard !tracks.isEmpty else { return }
        guard currentTrack != nil, !queue.isEmpty else {
            start(at: 0, in: tracks, fromPlaylist: false, cause: .selection, origin: .app)
            return
        }
        let index = min(max(index, queueIndex + 1), queue.count)
        queue.insert(contentsOf: tracks, at: index)
        if let next = gaplessNext, next.index >= index {
            let shifted = next.index + tracks.count
            gaplessNext = GaplessNext(index: shifted, item: next.item, loader: next.loader)
            // A song already lined up for gapless playback is let go once it no longer follows the current one.
            // While the queue player is already moving on to it, it is kept so the hand-over still finds it.
            if shifted != queueIndex + 1 && !isMidTransition { discardGaplessNext() }
        }
        gaplessAttemptedIndex = gaplessNext?.index
        queueChanged()
    }

    func playPrevious(origin: ListeningOrigin = .app) {
        // While the queue repeats, going back from the first song goes to the last.
        let wraps = queueIndex == 0 && repeatMode == .all && queue.count > 1
        if position > 3 || (queueIndex == 0 && !wraps) {
            seek(to: 0, origin: origin, cause: .previous)
        } else {
            start(at: wraps ? queue.count - 1 : queueIndex - 1, in: queue, fromPlaylist: isPlaylistQueue,
                  cause: .previous, origin: origin)
        }
    }

    func seek(to requestedPosition: TimeInterval) {
        seek(to: requestedPosition, origin: .app, cause: .scrubber)
    }

    private func seek(to requestedPosition: TimeInterval, origin: ListeningOrigin, cause: ListeningCause?) {
        // A restored song that hasn't been played yet only moves the spot it will start from.
        if audio.currentItem == nil, startPosition != nil, requestedPosition.isFinite {
            let target = max(requestedPosition, 0)
            startPosition = duration > 0 ? min(target, duration) : target
            position = startPosition ?? 0
            saveResumeState(includingQueue: false)
            updateNowPlaying()
            return
        }
        guard let item = audio.currentItem, item.status == .readyToPlay, requestedPosition.isFinite else { return }
        let moment = PlaybackMoment.now
        captureProgress(at: moment)
        let nextPosition = min(max(requestedPosition, 0), duration)
        let seek = UUID()
        if let cause {
            if listeningSession == nil {
                beginSession(at: playbackPosition ?? position, cause: .replay, origin: origin, moment: moment)
            }
            listeningSession?.requestSeek(to: nextPosition, id: seek, origin: origin, cause: cause, at: moment)
        }
        pendingSeek = seek
        restartAtBeginning = false
        audio.pause()
        item.cancelPendingSeeks()
        position = nextPosition
        let time = CMTime(seconds: nextPosition, preferredTimescale: 600)
        audio.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in self?.completeSeek(seek, finished: finished) }
        }
        saveProgress()
        updatePlayerState()
    }

    func checkpoint() {
        captureProgress(at: .now)
        saveProgress()
        // Also catches song details, such as Drive tags, learned since the queue was last saved.
        saveResumeState(includingQueue: true)
    }

    func stopDrivePlayback() {
        discardGaplessNext()
        drivePreloader.clear()
        guard currentTrack?.driveSource != nil else { return }
        detachItem(cause: .signedOut, origin: .app)
        queue = []
        queueIndex = 0
        isPlaylistQueue = false
        currentTrack = nil
        position = 0
        duration = 0
        playbackIssue = nil
        releaseAudioSession()
        saveResumeState(includingQueue: true)
        updateNowPlaying()
    }

    /// Starts a song. `startAt` begins it partway through, holding playback until the audio has moved there.
    private func start(at index: Int, in tracks: [Track], fromPlaylist: Bool, cause: ListeningCause, origin: ListeningOrigin,
                       from startAt: TimeInterval = 0) {
        let requested = PlaybackMoment.now
        let selected = tracks[index]
        let asset: AVURLAsset
        let loader: DriveResourceLoader?
        if let source = selected.driveSource {
            guard source.accountID == drive.account?.id else {
                playbackIssue = DriveError.signInRequired.localizedDescription
                if !isPlaying { releaseAudioSession() }
                return
            }
            let bufferedStart = fromPlaylist ? drivePreloader.bufferedStart(for: source) : nil
            let remote = DriveResourceLoader(source: source, fileName: selected.fileName, connection: drive,
                                             bufferedStart: bufferedStart)
            asset = remote.makeAsset(fileName: selected.fileName)
            loader = remote
        } else if let url = library.url(for: selected), FileManager.default.fileExists(atPath: url.path) {
            asset = AVURLAsset(url: url)
            loader = nil
        } else {
            playbackIssue = "Couldn’t play \(selected.title). Check that the audio file is available and supported."
            if !isPlaying { releaseAudioSession() }
            return
        }

        detachItem(cause: cause, origin: origin)
        selectPlayer()
        let track = library.resolve(selected)
        let queueChanged = tracks != queue || fromPlaylist != isPlaylistQueue
        queue = tracks
        queueIndex = index
        isPlaylistQueue = fromPlaylist
        updateCurrentTrack(track)
        if queueChanged { saveResumeState(includingQueue: true) }
        position = startAt
        duration = track.duration
        restartAtBeginning = false
        retryNeeded = false
        driveLoader = loader
        didApplyLeadingTrim = false
        prepareSilenceTrims()

        let item = AVPlayerItem(asset: asset)
        replaceItem(with: item)
        playingItem = item
        if startAt > 0 {
            startPosition = startAt
            pendingSeek = UUID()
        }
        observe(item)
        beginSession(at: startAt, cause: cause, origin: origin, moment: requested)
        resume(origin: origin)
    }

    private func updateCurrentTrack(_ track: Track) {
        queue[queueIndex] = track
        currentTrack = track
    }

    private func beginSession(at position: TimeInterval, cause: ListeningCause, origin: ListeningOrigin, moment: PlaybackMoment) {
        guard let currentTrack else { return }
        listeningSession = ListeningSession(trackID: currentTrack.id, duration: duration, position: position,
                                            origin: origin, cause: cause, at: moment)
        saveProgress()
        // A song picked or moved to, not a replay or one restored from the last session.
        if [.selection, .next, .previous, .autoplay].contains(cause) { announceIfRiding(currentTrack, cause: cause) }
    }

    private func resume(origin: ListeningOrigin) {
        // Playing again by any means settles an interruption, so its end won't start playback a second time.
        pausedByInterruption = false
        // A timer that ran out while the app was suspended could otherwise pause the playback starting now.
        if let sleepTimerEnd, sleepTimerEnd <= .now { cancelSleepTimer() }
        // A song restored from the last session loads its audio, at the saved spot, the first time it is played.
        if audio.currentItem == nil, currentTrack != nil, !isPlaying, let startPosition {
            start(at: queueIndex, in: queue, fromPlaylist: isPlaylistQueue, cause: .resumedSession, origin: origin,
                  from: startPosition)
            return
        }
        guard let item = audio.currentItem, let currentTrack, !isPlaying else { return }
        if retryNeeded {
            // A restored song that failed before reaching its saved spot tries that spot again.
            start(at: queueIndex, in: queue, fromPlaylist: isPlaylistQueue, cause: .retry, origin: origin,
                  from: startPosition ?? 0)
            return
        }
        if item.status == .failed {
            endPlayback(item, reachedEnd: false)
            return
        }

        do {
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)
            isPlaying = true
            if restartAtBeginning {
                beginSession(at: 0, cause: .replay, origin: origin, moment: .now)
                seek(to: trimStart, origin: origin, cause: nil)
            } else {
                listeningSession?.requestResume(origin: origin, at: .now)
                saveProgress()
                if pendingSeek == nil { audio.play() }
            }
        } catch {
            endPlayback(item, reachedEnd: false)
            playbackIssue = "Couldn’t start audio playback for \(currentTrack.title)."
        }
        updatePlayerState()
    }

    private func pause(origin: ListeningOrigin, cause: ListeningCause? = nil) {
        guard isPlaying else { return }
        let moment = PlaybackMoment.now
        audio.pause()
        captureProgress(at: moment)
        listeningSession?.pause(origin: origin, cause: cause, at: moment)
        isPlaying = false
        saveProgress()
        updatePlayerState()
    }

    private func completeSeek(_ seek: UUID, finished: Bool) {
        guard seek == pendingSeek else { return }
        pendingSeek = nil
        let reported = playbackPosition
        position = reported ?? listeningSession?.currentPosition ?? position
        listeningSession?.completeSeek(to: position, finished: finished && reported != nil, at: .now)
        saveProgress()
        if isPlaying { audio.play() }
        updatePlayerState()
    }

    private var playbackPosition: TimeInterval? {
        let seconds = audio.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    private func captureProgress(at moment: PlaybackMoment, endingAt end: TimeInterval? = nil) {
        guard isPlaying, !restartAtBeginning, pendingSeek == nil, end != nil || !isMidTransition,
              let elapsed = end ?? playbackPosition else { return }
        position = elapsed
        listeningSession?.observe(elapsed, playing: audio.timeControlStatus == .playing, at: moment)
    }

    private func saveProgress() {
        if let play = listeningSession?.snapshot, let currentTrack { library.record(play, for: currentTrack) }
        library.savePendingPlays()
        saveResumeState(includingQueue: false)
        lastCheckpoint = PlaybackMoment.now.uptime
    }

    /// Saves the spot for Resume Where You Left Off, and the queue when it may have changed.
    private func saveResumeState(includingQueue: Bool) {
        guard resumeEnabled else { return }
        guard currentTrack != nil, queue.indices.contains(queueIndex) else {
            ResumeStore.clear()
            return
        }
        if includingQueue { ResumeStore.save(ResumeStore.SavedQueue(tracks: queue, fromPlaylist: isPlaylistQueue)) }
        // A finished song starts over, as pressing play would.
        ResumeStore.save(ResumeStore.Spot(trackID: queue[queueIndex].id, index: queueIndex,
                                          position: restartAtBeginning ? 0 : position))
    }

    /// Brings back the last queue and song, paused at the saved spot. Its audio loads when it is played.
    private func restoreLastSession() {
        guard currentTrack == nil, let saved = ResumeStore.load() else { return }
        let libraryTracks = Dictionary(uniqueKeysWithValues: library.snapshot.tracks.map { ($0.id, $0) })

        // Offline songs deleted since are left out. Google Drive songs stay and play once you're signed in.
        var tracks: [Track] = []
        var index: Int?
        for (savedIndex, track) in saved.queue.tracks.enumerated() {
            guard let current = track.driveSource == nil ? libraryTracks[track.id] : library.resolve(track) else { continue }
            if track.id == saved.spot.trackID && (index == nil || savedIndex == saved.spot.index) { index = tracks.count }
            tracks.append(current)
        }
        // Nothing comes back if the song that was playing is gone.
        guard let index else {
            ResumeStore.clear()
            return
        }

        queue = tracks
        queueIndex = index
        isPlaylistQueue = saved.queue.fromPlaylist
        updateCurrentTrack(tracks[index])
        duration = tracks[index].duration
        let spot = max(saved.spot.position, 0)
        // A spot in the last second starts the song over rather than at its very end.
        position = duration > 0 && spot >= duration - 1 ? 0 : spot
        startPosition = position
        updateNowPlaying()
    }

    private func tick() {
        guard isPlaying else { return }
        observeProgress()
        skipTrailingSilenceIfNeeded()
        prepareGaplessNextIfNeeded()
    }

    private func detachItem(cause: ListeningCause, origin: ListeningOrigin) {
        discardGaplessNext()
        playingItem = nil
        gaplessAttemptedIndex = nil
        audio.pause()
        finishSession(cause: cause, origin: origin)
        isPlaying = false
        listeningSession = nil
        pendingSeek = nil
        startPosition = nil
        pausedByInterruption = false
        updateBufferingIndicator(waiting: false)
        tagTask?.cancel()
        tagTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        itemObservers.removeAll()
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        itemNotifications.removeAll()
        audio.currentItem?.cancelPendingSeeks()
        audio.currentItem?.asset.cancelLoading()
        replaceItem(with: nil)
        driveLoader?.invalidate()
        driveLoader = nil
    }

    private func observe(_ item: AVPlayerItem) {
        itemObservers.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in self?.itemChanged(item) }
        })
        itemObservers.append(item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in self?.itemChanged(item) }
        })
        let center = NotificationCenter.default
        for name in [NSNotification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime] {
            itemNotifications.append(center.addObserver(forName: name, object: item, queue: .main) { [weak self, weak item] _ in
                Task { @MainActor [weak self, weak item] in
                    guard let item else { return }
                    self?.endPlayback(item, reachedEnd: name == .AVPlayerItemDidPlayToEndTime)
                }
            })
        }
    }

    private func itemChanged(_ item: AVPlayerItem) {
        guard item === audio.currentItem else { return }
        if item.status == .failed {
            endPlayback(item, reachedEnd: false)
            return
        }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0, seconds != duration {
            duration = seconds
            if var track = currentTrack {
                track.duration = seconds
                updateCurrentTrack(track)
            }
            listeningSession?.updateDuration(seconds)
        }
        if item.status == .readyToPlay, driveLoader != nil, tagTask == nil { loadDriveTags(item) }
        if item.status == .readyToPlay { moveToStartPosition(item) }
        if item.status == .readyToPlay { applyLeadingTrimIfNeeded() }
        updatePlayerState()
    }

    /// Moves a song started partway through to its spot once its audio is ready. Playback begins when the move ends.
    private func moveToStartPosition(_ item: AVPlayerItem) {
        guard let target = startPosition, let seek = pendingSeek, item === playingItem else { return }
        startPosition = nil
        let time = CMTime(seconds: target, preferredTimescale: 600)
        audio.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in self?.completeSeek(seek, finished: finished) }
        }
    }

    private func loadDriveTags(_ item: AVPlayerItem) {
        tagTask = Task { [weak self, weak item] in
            guard let item, let metadata = try? await item.asset.load(.commonMetadata), !metadata.isEmpty else { return }
            let title = await audioTag(.commonIdentifierTitle, from: metadata)
            let artist = await audioTag(.commonIdentifierArtist, from: metadata)
            let album = await audioTag(.commonIdentifierAlbumName, from: metadata)
            guard let self, !Task.isCancelled, item === audio.currentItem, var track = currentTrack else { return }
            track.title = title ?? track.title
            track.artist = artist ?? track.artist
            track.album = album ?? track.album
            updateCurrentTrack(track)
            updateNowPlaying()
        }
    }

    private func endPlayback(_ item: AVPlayerItem, reachedEnd: Bool) {
        if reachedEnd, gaplessNext != nil, item === playingItem {
            advanceGapless()
            return
        }
        if !reachedEnd, item === audio.currentItem { discardGaplessNext() }
        guard item === audio.currentItem, !retryNeeded, !restartAtBeginning else { return }
        if reachedEnd && (!isPlaying || pendingSeek != nil) { return }
        audio.pause()
        finishSession(cause: reachedEnd ? .finished : .playbackError, origin: .system,
                      endingAt: reachedEnd && duration > 0 ? duration : nil)
        if !reachedEnd {
            retryNeeded = true
            if let source = currentTrack?.driveSource { drivePreloader.discard(source) }
            pendingSeek = nil
            item.cancelPendingSeeks()
            playbackIssue = driveLoader?.failure?.localizedDescription ?? "The audio stopped before the end of the track."
            driveLoader?.invalidate()
        }
        isPlaying = false
        restartAtBeginning = reachedEnd
        saveResumeState(includingQueue: false)
        updatePlayerState()

        let sleeps = reachedEnd && sleepsAtEndOfSong
        if sleeps { sleepsAtEndOfSong = false }
        let repeatsSong = repeatMode == .one && queue.indices.contains(queueIndex)
        if reachedEnd && !sleeps && repeatsSong {
            start(at: queueIndex, in: queue, fromPlaylist: isPlaylistQueue, cause: .autoplay, origin: .system)
        } else if reachedEnd && hasNext && !sleeps {
            start(at: queueIndex + 1, in: queue, fromPlaylist: isPlaylistQueue, cause: .autoplay, origin: .system)
        } else if reachedEnd && !sleeps && repeatMode == .all && !queue.isEmpty {
            start(at: 0, in: queue, fromPlaylist: isPlaylistQueue, cause: .autoplay, origin: .system)
        } else {
            releaseAudioSession()
        }
    }

    private func finishSession(cause: ListeningCause, origin: ListeningOrigin, endingAt end: TimeInterval? = nil) {
        let moment = PlaybackMoment.now
        captureProgress(at: moment, endingAt: end)
        listeningSession?.finish(cause: cause, origin: origin, at: moment)
        saveProgress()
        listeningSession = nil
    }

    private func observeProgress() {
        let moment = PlaybackMoment.now
        let previousCount = listeningSession?.eventCount
        captureProgress(at: moment)
        let waiting = isPlaying && pendingSeek == nil && audio.timeControlStatus == .waitingToPlayAtSpecifiedRate
        listeningSession?.setBuffering(waiting, at: moment)
        if listeningSession?.eventCount != previousCount || (isPlaying && moment.uptime - lastCheckpoint >= 10) {
            saveProgress()
        }
    }

    private var isWaitingForAudio: Bool {
        pendingSeek != nil || (isPlaying && audio.timeControlStatus != .playing)
    }

    private func updateBufferingIndicator(waiting: Bool) {
        guard waiting else {
            bufferingIndicatorTask?.cancel()
            bufferingIndicatorTask = nil
            if showsBuffering { showsBuffering = false }
            return
        }

        guard !showsBuffering, bufferingIndicatorTask == nil else { return }
        bufferingIndicatorTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            bufferingIndicatorTask = nil
            if isWaitingForAudio { showsBuffering = true }
        }
    }

    private func updatePlayerState() {
        observeProgress()
        let waiting = isWaitingForAudio
        updateBufferingIndicator(waiting: waiting)
        if isPlaying, !waiting, artworkTask == nil, let track = currentTrack, let asset = audio.currentItem?.asset {
            let key = TrackArtworkKey(track: track)
            artworkTask = Task { [artwork] in
                await artwork.captureIfNeeded(for: key, from: asset)
            }
        }
        updatePlaylistPreloading()
        updateNowPlaying()
    }

    private func updatePlaylistPreloading() {
        guard isPlaylistQueue, playlistPreloadCount > 0, let accountID = drive.account?.id else {
            drivePreloader.clear()
            return
        }

        var nearbySources: [DriveSource] = []
        var included: Set<DriveSource> = []
        let currentSource = currentTrack?.driveSource
        for distance in 1...playlistPreloadCount {
            for index in [queueIndex + distance, queueIndex - distance] {
                guard queue.indices.contains(index), let source = queue[index].driveSource,
                      source.accountID == accountID, source != currentSource,
                      included.insert(source).inserted else { continue }
                nearbySources.append(source)
            }
        }
        drivePreloader.update(sources: nearbySources, keeping: currentSource, canFetch: isPlaying && !isWaitingForAudio)
    }

    private func attachObservers(to player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        timeObserverPlayer = player
        rateObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updatePlayerState() }
        }
    }

    private func detachObservers() {
        if let timeObserver, let timeObserverPlayer { timeObserverPlayer.removeTimeObserver(timeObserver) }
        timeObserver = nil
        timeObserverPlayer = nil
        rateObserver = nil
    }

    /// Chooses the player for the current setting. It only switches while idle, so a song is never interrupted.
    private func selectPlayer() {
        let wanted: AVPlayer = gaplessEnabled ? gaplessPlayer : standardPlayer
        guard wanted !== audio, audio.currentItem == nil else { return }
        detachObservers()
        audio = wanted
        attachObservers(to: wanted)
    }

    private func replaceItem(with item: AVPlayerItem?) {
        if audio === gaplessPlayer {
            gaplessPlayer.removeAllItems()
            if let item { gaplessPlayer.insert(item, after: nil) }
        } else {
            audio.replaceCurrentItem(with: item)
        }
    }

    /// Queues the next song behind the current one shortly before the current one ends.
    private func prepareGaplessNextIfNeeded() {
        guard usesGaplessPlayer, gaplessNext == nil, hasNext, gaplessAttemptedIndex != queueIndex + 1, !sleepsAtEndOfSong,
              repeatMode != .one,
              isPlaying, pendingSeek == nil, !restartAtBeginning, !retryNeeded,
              let current = audio.currentItem, current === playingItem, current.status == .readyToPlay,
              duration > 0, duration - position <= Self.gaplessLeadTime else { return }

        let index = queueIndex + 1
        gaplessAttemptedIndex = index
        let selected = queue[index]
        let asset: AVURLAsset
        let loader: DriveResourceLoader?
        if let source = selected.driveSource {
            guard source.accountID == drive.account?.id else { return }
            let bufferedStart = isPlaylistQueue ? drivePreloader.bufferedStart(for: source) : nil
            let remote = DriveResourceLoader(source: source, fileName: selected.fileName, connection: drive,
                                             bufferedStart: bufferedStart)
            asset = remote.makeAsset(fileName: selected.fileName)
            loader = remote
        } else if let url = library.url(for: selected), FileManager.default.fileExists(atPath: url.path) {
            asset = AVURLAsset(url: url)
            loader = nil
        } else {
            // A song that can't be prepared is reported normally when it is reached.
            return
        }

        let item = AVPlayerItem(asset: asset)
        gaplessPlayer.insert(item, after: nil)
        gaplessPlayer.actionAtItemEnd = .advance
        gaplessNext = GaplessNext(index: index, item: item, loader: loader)
    }

    private func discardGaplessNext() {
        guard let next = gaplessNext else { return }
        gaplessNext = nil
        if audio === gaplessPlayer {
            gaplessPlayer.remove(next.item)
            gaplessPlayer.actionAtItemEnd = .pause
        }
        next.loader?.invalidate()
        next.item.asset.cancelLoading()
    }

    /// Hands the session over to the song the queue player has already started, without stopping playback.
    private func advanceGapless() {
        guard let next = gaplessNext, isPlaying, pendingSeek == nil, queue.indices.contains(next.index) else { return }
        finishSession(cause: .finished, origin: .system, endingAt: duration > 0 ? duration : nil)
        gaplessNext = nil

        tagTask?.cancel()
        tagTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        itemObservers.removeAll()
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        itemNotifications.removeAll()
        driveLoader?.invalidate()
        driveLoader = next.loader

        // The queue player moves on by itself; this only covers it not having done so yet.
        if audio.currentItem !== next.item { gaplessPlayer.advanceToNextItem() }
        gaplessPlayer.actionAtItemEnd = .pause
        gaplessAttemptedIndex = nil
        playingItem = next.item

        queueIndex = next.index
        let track = library.resolve(queue[next.index])
        updateCurrentTrack(track)
        position = 0
        duration = track.duration
        restartAtBeginning = false
        retryNeeded = false
        didApplyLeadingTrim = false
        prepareSilenceTrims()
        observe(next.item)
        beginSession(at: 0, cause: .autoplay, origin: .system, moment: .now)
        audio.play()
        updatePlayerState()
    }

    private static func loadSilenceTrims() -> [String: SongSilence] {
        guard let data = UserDefaults.standard.data(forKey: silenceTrimsKey),
              let trims = try? JSONDecoder().decode([String: SongSilence].self, from: data) else { return [:] }
        return trims
    }

    private func saveSilenceTrims() {
        guard let data = try? JSONEncoder().encode(silenceTrims) else { return }
        UserDefaults.standard.set(data, forKey: Self.silenceTrimsKey)
    }

    /// Scans the current and next offline songs so their silence is known before they are needed.
    private func prepareSilenceTrims() {
        guard skipSilenceEnabled else { return }
        if let currentTrack { requestSilenceAnalysis(for: currentTrack) }
        if queue.indices.contains(queueIndex + 1) { requestSilenceAnalysis(for: queue[queueIndex + 1]) }
    }

    private func requestSilenceAnalysis(for track: Track) {
        let key = track.id.uuidString
        guard silenceTrims[key] == nil, silenceTasks[key] == nil, !silenceFailures.contains(key) else { return }

        let asset: AVURLAsset
        let loader: DriveResourceLoader?
        if let source = track.driveSource {
            guard source.accountID == drive.account?.id else { return }
            // A Drive song is scanned once, with its own loader that reads only the first and last seconds.
            let remote = DriveResourceLoader(source: source, fileName: track.fileName, connection: drive)
            asset = remote.makeAsset(fileName: track.fileName)
            loader = remote
        } else if let url = library.url(for: track), FileManager.default.fileExists(atPath: url.path) {
            asset = AVURLAsset(url: url)
            loader = nil
        } else {
            return
        }

        silenceTasks[key] = Task { [weak self] in
            let result = await SilenceAnalyzer.analyze(asset)
            loader?.invalidate()
            guard !Task.isCancelled else { return }
            // A network failure is retried the next time the app runs; any other result is saved.
            let networkFailed = result == nil && loader?.failure != nil
            guard let self else { return }
            silenceTasks[key] = nil
            if networkFailed {
                silenceFailures.insert(key)
            } else {
                // A song that can't be read is stored as untrimmed so it isn't scanned again.
                silenceTrims[key] = result ?? SongSilence(leading: 0, trailing: 0)
                saveSilenceTrims()
            }
            if currentTrack?.id == track.id { applyLeadingTrimIfNeeded() }
        }
    }

    /// Jumps past the silence at the start of the current song, once, as soon as both the scan and the audio are ready.
    private func applyLeadingTrimIfNeeded() {
        guard !didApplyLeadingTrim, let trim = currentTrim, trim.leading > 0,
              let item = audio.currentItem, item === playingItem, item.status == .readyToPlay,
              isPlaying, pendingSeek == nil, !restartAtBeginning else { return }
        didApplyLeadingTrim = true
        if position < trim.leading { seek(to: trim.leading, origin: .system, cause: nil) }
    }

    /// Treats the silence at the end of the song as the end, so the next song starts without it.
    private func skipTrailingSilenceIfNeeded() {
        guard let trim = currentTrim, trim.trailing > 0, isPlaying, pendingSeek == nil, !restartAtBeginning,
              let item = audio.currentItem, item === playingItem,
              duration > 0, position >= duration - trim.trailing else { return }
        endPlayback(item, reachedEnd: true)
    }

    private func releaseAudioSession() {
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            updateCommandAvailability()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: audio.timeControlStatus == .playing ? 1.0 : 0.0
        ]
        if let artist = track.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        // Lets players that show it, such as some car stereos, show where the song is in the queue, like 3 of 12.
        if let index = currentQueueIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        }

        let artworkKey = TrackArtworkKey(track: track)
        if let image = artwork.cachedImage(for: artworkKey) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        } else if nowPlayingArtworkLookup != artworkKey {
            // Artwork saved on an earlier play loads from disk once, then the Lock Screen is refreshed.
            nowPlayingArtworkLookup = artworkKey
            Task { [weak self, artwork] in
                guard await artwork.image(for: artworkKey) != nil else { return }
                self?.artworkUpdated(artworkKey)
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        updateCommandAvailability()
    }

    private func artworkUpdated(_ key: TrackArtworkKey) {
        guard let currentTrack, TrackArtworkKey(track: currentTrack) == key else { return }
        updateNowPlaying()
    }

    /// Lets go of songs that were just deleted: stops them if one is playing, otherwise drops them from the queue.
    private func tracksRemoved(_ ids: Set<UUID>) {
        guard queue.contains(where: { ids.contains($0.id) }) else { return }
        discardGaplessNext()
        gaplessAttemptedIndex = nil

        if let playing = currentTrack, ids.contains(playing.id) {
            detachItem(cause: .removed, origin: .app)
            queue = []
            queueIndex = 0
            isPlaylistQueue = false
            currentTrack = nil
            position = 0
            duration = 0
            playbackIssue = nil
            releaseAudioSession()
            saveResumeState(includingQueue: true)
            updateNowPlaying()
            return
        }

        let playingID = currentTrack?.id
        queue.removeAll { ids.contains($0.id) }
        queueIndex = playingID.flatMap { id in queue.firstIndex { $0.id == id } } ?? 0
        saveResumeState(includingQueue: true)
        objectWillChange.send()
        updateNowPlaying()
    }

    private func updateCommandAvailability() {
        let hasTrack = currentTrack != nil
        commandCenter.playCommand.isEnabled = hasTrack && !isPlaying
        commandCenter.pauseCommand.isEnabled = isPlaying
        commandCenter.togglePlayPauseCommand.isEnabled = hasTrack
        commandCenter.nextTrackCommand.isEnabled = canPlayNext
        commandCenter.previousTrackCommand.isEnabled = hasTrack
        commandCenter.changePlaybackPositionCommand.isEnabled = audio.currentItem?.status == .readyToPlay && duration > 0
    }

    private func registerSystemControls() {
        register(commandCenter.playCommand) { $0.resume(origin: .remote) }
        register(commandCenter.pauseCommand) { $0.pause(origin: .remote) }
        register(commandCenter.togglePlayPauseCommand) { $0.togglePlayback(origin: .remote) }
        register(commandCenter.nextTrackCommand) { $0.playNext(origin: .remote) }
        register(commandCenter.previousTrackCommand) { $0.playPrevious(origin: .remote) }

        let seekCommand = commandCenter.changePlaybackPositionCommand
        let target = seekCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in self.seek(to: position, origin: .remote, cause: .scrubber) }
            return .success
        }
        commandTargets.append((seekCommand, target))

        let repeatCommand = commandCenter.changeRepeatModeCommand
        let repeatTarget = repeatCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = switch event.repeatType {
            case .one: .one
            case .all: .all
            default: .off
            }
            Task { @MainActor in self.setRepeatMode(mode) }
            return .success
        }
        commandTargets.append((repeatCommand, repeatTarget))
        updateRepeatCommand()
        updateCommandAvailability()
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (PlaybackController) -> Void) {
        let target = command.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in action(self) }
            return .success
        }
        commandTargets.append((command, target))
    }

    /// Pauses for a call, Siri or an alarm, and plays again once it ends if iOS says playback should continue.
    /// Nothing restarts if playback wasn't playing beforehand, or if the person played or changed songs meanwhile.
    private func handleInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        switch type {
        case .began:
            pausedByInterruption = isPlaying
            pause(origin: .system, cause: .interrupted)
        case .ended:
            let resumes = pausedByInterruption && shouldResume && !isPlaying && audio.currentItem != nil
            pausedByInterruption = false
            if resumes { resume(origin: .system) }
        @unknown default:
            break
        }
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: audioSession, queue: .main
        ) { [weak self] note in
            guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            Task { @MainActor [weak self] in self?.handleInterruption(type, shouldResume: shouldResume) }
        })

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: audioSession, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else {
                return
            }
            Task { @MainActor [weak self] in self?.pause(origin: .system, cause: .routeLost) }
        })
    }
}

/// The queue and spot kept for Resume Where You Left Off. The queue can be long and changes rarely, so it is a file.
/// The spot changes every few seconds while playing, so it is a small record in user defaults.
private enum ResumeStore {
    struct SavedQueue: Codable {
        let tracks: [Track]
        let fromPlaylist: Bool
    }

    struct Spot: Codable {
        let trackID: UUID
        let index: Int
        let position: TimeInterval
    }

    private static let spotKey = "resumeSpot"

    private static var queueFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NeedleLog", isDirectory: true)
            .appendingPathComponent("ResumeQueue.json")
    }

    static func load() -> (queue: SavedQueue, spot: Spot)? {
        guard let queueFile, let queueData = try? Data(contentsOf: queueFile),
              let queue = try? JSONDecoder().decode(SavedQueue.self, from: queueData),
              let spotData = UserDefaults.standard.data(forKey: spotKey),
              let spot = try? JSONDecoder().decode(Spot.self, from: spotData) else { return nil }
        return (queue, spot)
    }

    static func save(_ queue: SavedQueue) {
        guard let queueFile, let data = try? JSONEncoder().encode(queue) else { return }
        try? data.write(to: queueFile, options: .atomic)
    }

    static func save(_ spot: Spot) {
        guard let data = try? JSONEncoder().encode(spot) else { return }
        UserDefaults.standard.set(data, forKey: spotKey)
    }

    static func clear() {
        if let queueFile { try? FileManager.default.removeItem(at: queueFile) }
        UserDefaults.standard.removeObject(forKey: spotKey)
    }
}

/// How much silence sits at the start and end of an offline song, in seconds.
struct SongSilence: Codable, Equatable {
    var leading: TimeInterval
    var trailing: TimeInterval
}

/// Finds quiet stretches at the start and end of a song by decoding a few seconds of each edge.
private enum SilenceAnalyzer {
    private static let sampleRate = 8_000.0
    private static let scanWindow: TimeInterval = 10
    private static let minimumSongLength: TimeInterval = 20
    /// About 50 dB below full scale for 16-bit audio.
    private static let loudnessThreshold: Int32 = 100
    private static let maxTrim: TimeInterval = 8
    private static let minTrim: TimeInterval = 0.5
    private static let startMargin: TimeInterval = 0.15
    private static let endMargin: TimeInterval = 0.25

    /// Lets the asset cross to the background task; it is only used there until the task finishes.
    private struct AssetBox: @unchecked Sendable {
        let asset: AVURLAsset
    }

    static func analyze(_ asset: AVURLAsset) async -> SongSilence? {
        let box = AssetBox(asset: asset)
        return await Task.detached(priority: .utility) { await measure(box.asset) }.value
    }

    private static func measure(_ asset: AVURLAsset) async -> SongSilence? {
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration >= minimumSongLength,
              let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }

        let window = min(scanWindow, duration)
        let head = loudRange(in: asset, track: track, from: 0, length: window)
        let tail = loudRange(in: asset, track: track, from: duration - window, length: window)
        // A stretch with no loud sample at all is left alone instead of trimmed.
        let leading = head.map { min(max($0.first - startMargin, 0), maxTrim) } ?? 0
        let trailing = tail.map { min(max(duration - $0.last - endMargin, 0), maxTrim) } ?? 0
        return SongSilence(leading: leading >= minTrim ? leading : 0, trailing: trailing >= minTrim ? trailing : 0)
    }

    /// The times of the first and last loud sample in part of the song, or nil if it is all quiet or unreadable.
    private static func loudRange(in asset: AVURLAsset, track: AVAssetTrack, from start: TimeInterval,
                                  length: TimeInterval) -> (first: TimeInterval, last: TimeInterval)? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: length, preferredTimescale: 600))
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var index = 0
        var first: Int?
        var last: Int?
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let sampleCount = CMBlockBufferGetDataLength(block) / 2
            guard sampleCount > 0 else { continue }
            var samples = [Int16](repeating: 0, count: sampleCount)
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: sampleCount * 2, destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { return nil }
            for (offset, sample) in samples.enumerated() where abs(Int32(sample)) > loudnessThreshold {
                if first == nil { first = index + offset }
                last = index + offset
            }
            index += sampleCount
        }
        guard reader.status == .completed, let first, let last else { return nil }
        return (start + Double(first) / sampleRate, start + Double(last) / sampleRate)
    }
}

/// Reads short text aloud over the music, and says when it starts and stops so the music can be lowered meanwhile.
@MainActor
private final class SongAnnouncer: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var onSpeakingChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, onSpeakingChanged: @escaping (Bool) -> Void) {
        self.onSpeakingChanged = onSpeakingChanged
        // A song skipped mid-announcement gives way to the next one.
        synthesizer.stopSpeaking(at: .immediate)
        onSpeakingChanged(true)
        synthesizer.speak(AVSpeechUtterance(string: text))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        // A newer announcement that's still to come keeps the music lowered.
        guard !synthesizer.isSpeaking else { return }
        onSpeakingChanged?(false)
    }
}

/// Favorites the playing song hands-free, such as from Siri during a ride. It runs without opening the app.
struct FavoriteCurrentSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorite Current Song"
    static let description = IntentDescription("Adds the song playing in Needle Log to your favorites.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = PlaybackController.current, let track = player.currentTrack else {
            return .result(dialog: "Nothing is playing in Needle Log.")
        }
        guard player.favoriteCurrentTrack() else {
            return .result(dialog: "Couldn’t save the favorite. Try again in Needle Log.")
        }
        return .result(dialog: "\(track.title) is in your favorites.")
    }
}

/// Tells you which song is playing, hands-free, such as during a ride. It runs without opening the app.
struct CurrentSongIntent: AppIntent {
    static let title: LocalizedStringResource = "What’s Playing"
    static let description = IntentDescription("Tells you which song is playing in Needle Log.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = PlaybackController.current, let track = player.currentTrack else {
            return .result(dialog: "Nothing is playing in Needle Log.")
        }
        let artist = track.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let song = artist.isEmpty ? track.title : "\(track.title) by \(artist)"
        return .result(dialog: "\(player.isPlaying ? "" : "Paused: ")\(song).")
    }
}

/// Which songs the Shuffle Songs shortcut plays.
enum ShuffledSongs: String, AppEnum {
    case allSongs
    case favorites

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Songs"
    // Siri matches the synonyms too, so "Shuffle songs" or "Shuffle my favorite songs" works.
    static let caseDisplayRepresentations: [ShuffledSongs: DisplayRepresentation] = [
        .allSongs: DisplayRepresentation(title: "All Songs", synonyms: ["Songs", "All My Songs", "My Songs", "Music", "My Music", "Everything"]),
        .favorites: DisplayRepresentation(title: "Favorites", synonyms: ["Favorite Songs", "My Favorite Songs", "Favourites", "Liked Songs"]),
    ]
}

/// Shuffles the library or favorites hands-free, such as from Siri before a ride.
struct ShuffleSongsIntent: AppIntent {
    static let title: LocalizedStringResource = "Shuffle Songs"
    static let description = IntentDescription("Shuffles all your songs, or only your favorites, in Needle Log.")
    // Playback is started from the app, which makes sure its player and library are loaded.
    static let openAppWhenRun = true

    @Parameter(title: "Songs", default: .allSongs)
    var songs: ShuffledSongs

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // When the shortcut launches the app, its player is made a moment later.
        for _ in 0..<30 where PlaybackController.current == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let player = PlaybackController.current else {
            return .result(dialog: "Needle Log isn’t ready yet. Try again in a moment.")
        }
        let count = player.shuffleLibrary(favoritesOnly: songs == .favorites)
        if count == 0 {
            return .result(dialog: songs == .favorites ? "You don’t have any favorites to play yet." : "There are no songs to play yet.")
        }
        return .result(dialog: "Shuffling \(SongCountFooter.text(for: count)).")
    }
}
