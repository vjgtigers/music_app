import AVFoundation
import Combine
import Foundation
import MediaPlayer

@MainActor
final class PlaybackController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published var playbackIssue: String?

    private let library: MusicLibrary
    private let audioSession = AVAudioSession.sharedInstance()
    private let commandCenter = MPRemoteCommandCenter.shared()
    private var audio: AVAudioPlayer?
    private var queue: [Track] = []
    private var queueIndex = 0
    private var listeningSession: ListeningSession?
    private var restartAtBeginning = false
    private var timer: Timer?
    private var lastCheckpoint = -Double.infinity
    private var notificationTokens: [NSObjectProtocol] = []
    private var commandTargets: [(MPRemoteCommand, Any)] = []

    var duration: TimeInterval { audio?.duration ?? 0 }
    var hasNext: Bool { queue.indices.contains(queueIndex + 1) }

    init(library: MusicLibrary) {
        self.library = library
        super.init()
        registerSystemControls()
        observeAudioSession()
    }

    deinit {
        timer?.invalidate()
        for token in notificationTokens {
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
        guard let audio, requestedPosition.isFinite else { return }
        if isPlaying { sample(audio) }

        let nextPosition = min(max(requestedPosition, 0), audio.duration)
        audio.currentTime = nextPosition
        position = audio.currentTime
        listeningSession?.seek(to: position)
        restartAtBeginning = false
        updateNowPlaying()
    }

    func checkpoint() {
        if let audio, isPlaying { sample(audio) }
        saveProgress()
    }

    private func start(at index: Int, in tracks: [Track]) {
        let track = tracks[index]

        do {
            guard let url = library.url(for: track) else { throw CocoaError(.fileReadNoSuchFile) }
            let nextAudio = try AVAudioPlayer(contentsOf: url)

            if let audio {
                if isPlaying {
                    audio.pause()
                    sample(audio)
                }
                audio.stop()
            }
            saveProgress()
            listeningSession = nil
            stopTimer()

            nextAudio.delegate = self
            audio = nextAudio
            queue = tracks
            queueIndex = index
            currentTrack = track
            position = 0
            restartAtBeginning = false
            isPlaying = false
            resume()
        } catch {
            playbackIssue = "Couldn’t play \(track.title). Check that the audio file is available and supported."
            if !isPlaying { releaseAudioSession() }
        }
    }

    private func resume() {
        guard let audio, let currentTrack, !isPlaying else { return }

        do {
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)
            if restartAtBeginning {
                audio.currentTime = 0
                position = 0
                restartAtBeginning = false
            }

            let startingPosition = audio.currentTime
            let startedAt = Date.now
            guard audio.play() else {
                throw CocoaError(.fileReadCorruptFile)
            }

            if listeningSession == nil {
                listeningSession = ListeningSession(
                    trackID: currentTrack.id, startedAt: startedAt, position: startingPosition
                )
                lastCheckpoint = -Double.infinity
            }
            isPlaying = true
            startTimer()
        } catch {
            playbackIssue = "Couldn’t start audio playback for \(currentTrack.title)."
            releaseAudioSession()
        }
        updateNowPlaying()
    }

    private func pause() {
        guard let audio, isPlaying else { return }
        audio.pause()
        sample(audio)
        isPlaying = false
        stopTimer()
        saveProgress()
        updateNowPlaying()
    }

    private func sample(_ audio: AVAudioPlayer) {
        position = audio.currentTime
        listeningSession?.advance(to: position)
    }

    private func saveProgress() {
        if let play = listeningSession?.play { library.record(play) }
        library.savePendingPlays()
        lastCheckpoint = ProcessInfo.processInfo.systemUptime
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let audio, isPlaying, audio.isPlaying else { return }
        sample(audio)
        if ProcessInfo.processInfo.systemUptime - lastCheckpoint >= 10 {
            saveProgress()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully finished: Bool) {
        guard player === audio, listeningSession != nil else { return }
        endPlayback(player, reachedEnd: finished)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard player === audio, listeningSession != nil else { return }
        endPlayback(player, reachedEnd: false)
    }

    private func endPlayback(_ player: AVAudioPlayer, reachedEnd: Bool) {
        if reachedEnd {
            // AVAudioPlayer can reset its position before delivering the finish callback.
            listeningSession?.finish(at: player.duration)
            position = player.duration
        } else {
            sample(player)
            player.stop()
            playbackIssue = "The audio stopped before the end of the track."
        }
        saveProgress()
        listeningSession = nil
        isPlaying = false
        restartAtBeginning = true
        stopTimer()
        updateNowPlaying()

        if reachedEnd && hasNext { playNext() } else { releaseAudioSession() }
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
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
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
        commandCenter.changePlaybackPositionCommand.isEnabled = hasTrack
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
