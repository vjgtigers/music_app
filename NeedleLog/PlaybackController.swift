import AVFoundation
import Combine
import Foundation
import MediaPlayer

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isBuffering = false
    @Published var playbackIssue: String?

    private let library: MusicLibrary
    private let drive: GoogleDriveConnection
    private let audioSession = AVAudioSession.sharedInstance()
    private let commandCenter = MPRemoteCommandCenter.shared()
    private let audio = AVPlayer()
    private var driveLoader: DriveResourceLoader?
    private var queue: [Track] = []
    private var queueIndex = 0
    private var listeningSession: ListeningSession?
    private var playbackAnchor: TimeInterval = 0
    private var pendingSeek: UUID?
    private var restartAtBeginning = false
    private var retryNeeded = false
    private var lastCheckpoint = -Double.infinity
    private var timeObserver: Any?
    private var rateObserver: NSKeyValueObservation?
    private var itemObservers: [NSKeyValueObservation] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var tagTask: Task<Void, Never>?
    private var notificationTokens: [NSObjectProtocol] = []
    private var commandTargets: [(MPRemoteCommand, Any)] = []

    var hasNext: Bool { queue.indices.contains(queueIndex + 1) }

    init(library: MusicLibrary, drive: GoogleDriveConnection) {
        self.library = library
        self.drive = drive
        timeObserver = audio.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        rateObserver = audio.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updatePlayerState() }
        }
        registerSystemControls()
        observeAudioSession()
    }

    deinit {
        if let timeObserver { audio.removeTimeObserver(timeObserver) }
        for token in notificationTokens + itemNotifications {
            NotificationCenter.default.removeObserver(token)
        }
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
    }

    func play(_ track: Track, in tracks: [Track]) {
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        start(at: index, in: tracks)
    }

    func togglePlayback() {
        if isPlaying { pause() } else { resume() }
    }

    func playNext() {
        guard hasNext else { return }
        start(at: queueIndex + 1, in: queue)
    }

    func playPrevious() {
        if position > 3 || queueIndex == 0 {
            seek(to: 0)
        } else {
            start(at: queueIndex - 1, in: queue)
        }
    }

    func seek(to requestedPosition: TimeInterval) {
        guard let item = audio.currentItem, item.status == .readyToPlay, requestedPosition.isFinite else { return }
        captureProgress()
        let nextPosition = min(max(requestedPosition, 0), duration)
        let seek = UUID()
        pendingSeek = seek
        restartAtBeginning = false
        audio.pause()
        item.cancelPendingSeeks()
        position = nextPosition
        let time = CMTime(seconds: nextPosition, preferredTimescale: 600)
        audio.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in self?.completeSeek(seek) }
        }
        updatePlayerState()
    }

    func checkpoint() {
        captureProgress()
        saveProgress()
    }

    func stopDrivePlayback() {
        guard currentTrack?.driveSource != nil else { return }
        detachItem()
        queue = []
        queueIndex = 0
        currentTrack = nil
        position = 0
        duration = 0
        isBuffering = false
        playbackIssue = nil
        releaseAudioSession()
        updateNowPlaying()
    }

    private func start(at index: Int, in tracks: [Track]) {
        let selected = tracks[index]
        let asset: AVURLAsset
        let loader: DriveResourceLoader?
        if let source = selected.driveSource {
            guard source.accountID == drive.account?.id else {
                playbackIssue = DriveError.signInRequired.localizedDescription
                if !isPlaying { releaseAudioSession() }
                return
            }
            let remote = DriveResourceLoader(source: source, fileName: selected.fileName, connection: drive)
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

        detachItem()
        let track = library.resolve(selected)
        queue = tracks
        queueIndex = index
        currentTrack = track
        position = 0
        playbackAnchor = 0
        duration = track.duration
        restartAtBeginning = false
        retryNeeded = false
        driveLoader = loader

        let item = AVPlayerItem(asset: asset)
        audio.replaceCurrentItem(with: item)
        observe(item)
        resume()
    }

    private func resume() {
        guard let item = audio.currentItem, let currentTrack, !isPlaying else { return }
        if retryNeeded {
            start(at: queueIndex, in: queue)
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
                seek(to: 0)
            } else if pendingSeek == nil {
                audio.play()
            }
        } catch {
            playbackIssue = "Couldn’t start audio playback for \(currentTrack.title)."
            releaseAudioSession()
        }
        updatePlayerState()
    }

    private func pause() {
        guard isPlaying else { return }
        audio.pause()
        captureProgress()
        isPlaying = false
        saveProgress()
        updatePlayerState()
    }

    private func completeSeek(_ seek: UUID) {
        guard seek == pendingSeek else { return }
        pendingSeek = nil
        if let playbackPosition { position = playbackPosition }
        playbackAnchor = position
        listeningSession?.seek(to: position)
        if isPlaying { audio.play() }
        updatePlayerState()
    }

    private var playbackPosition: TimeInterval? {
        let seconds = audio.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    private func captureProgress(endingAt end: TimeInterval? = nil) {
        guard isPlaying, !restartAtBeginning, pendingSeek == nil,
              let currentTrack, let elapsed = end ?? playbackPosition else { return }
        position = elapsed
        if listeningSession == nil, elapsed > playbackAnchor || audio.timeControlStatus == .playing {
            listeningSession = ListeningSession(trackID: currentTrack.id, position: playbackAnchor)
            lastCheckpoint = -Double.infinity
        }
        listeningSession?.advance(to: position)
    }

    private func saveProgress() {
        if let play = listeningSession?.play, let currentTrack { library.record(play, for: currentTrack) }
        library.savePendingPlays()
        lastCheckpoint = ProcessInfo.processInfo.systemUptime
    }

    private func tick() {
        guard isPlaying else { return }
        captureProgress()
        if listeningSession != nil, ProcessInfo.processInfo.systemUptime - lastCheckpoint >= 10 { saveProgress() }
    }

    private func detachItem() {
        audio.pause()
        checkpoint()
        isPlaying = false
        listeningSession = nil
        pendingSeek = nil
        tagTask?.cancel()
        tagTask = nil
        itemObservers.removeAll()
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        itemNotifications.removeAll()
        audio.currentItem?.cancelPendingSeeks()
        audio.currentItem?.asset.cancelLoading()
        audio.replaceCurrentItem(with: nil)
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
            currentTrack?.duration = seconds
        }
        if item.status == .readyToPlay, driveLoader != nil, tagTask == nil { loadDriveTags(item) }
        updatePlayerState()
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
            currentTrack = track
            updateNowPlaying()
        }
    }

    private func endPlayback(_ item: AVPlayerItem, reachedEnd: Bool) {
        guard item === audio.currentItem, !retryNeeded, !restartAtBeginning else { return }
        if reachedEnd && (!isPlaying || pendingSeek != nil) { return }
        audio.pause()
        captureProgress(endingAt: reachedEnd && duration > 0 ? duration : nil)
        if reachedEnd {
            listeningSession?.finish(at: position)
        } else {
            retryNeeded = true
            pendingSeek = nil
            item.cancelPendingSeeks()
            playbackIssue = driveLoader?.failure?.localizedDescription ?? "The audio stopped before the end of the track."
            driveLoader?.invalidate()
        }
        saveProgress()
        listeningSession = nil
        isPlaying = false
        restartAtBeginning = reachedEnd
        updatePlayerState()

        if reachedEnd && hasNext { playNext() } else { releaseAudioSession() }
    }

    private func updatePlayerState() {
        captureProgress()
        let buffering = isPlaying && (pendingSeek != nil || audio.timeControlStatus != .playing)
        if isBuffering != buffering { isBuffering = buffering }
        updateNowPlaying()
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
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        updateCommandAvailability()
    }

    private func updateCommandAvailability() {
        let hasTrack = currentTrack != nil
        commandCenter.playCommand.isEnabled = hasTrack && !isPlaying
        commandCenter.pauseCommand.isEnabled = isPlaying
        commandCenter.togglePlayPauseCommand.isEnabled = hasTrack
        commandCenter.nextTrackCommand.isEnabled = hasNext
        commandCenter.previousTrackCommand.isEnabled = hasTrack
        commandCenter.changePlaybackPositionCommand.isEnabled = audio.currentItem?.status == .readyToPlay && duration > 0
    }

    private func registerSystemControls() {
        register(commandCenter.playCommand) { $0.resume() }
        register(commandCenter.pauseCommand) { $0.pause() }
        register(commandCenter.togglePlayPauseCommand) { $0.togglePlayback() }
        register(commandCenter.nextTrackCommand) { $0.playNext() }
        register(commandCenter.previousTrackCommand) { $0.playPrevious() }

        let seekCommand = commandCenter.changePlaybackPositionCommand
        let target = seekCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in self.seek(to: position) }
            return .success
        }
        commandTargets.append((seekCommand, target))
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

    private func observeAudioSession() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: audioSession, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else {
                return
            }
            Task { @MainActor [weak self] in self?.pause() }
        })

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: audioSession, queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else {
                return
            }
            Task { @MainActor [weak self] in self?.pause() }
        })
    }
}
