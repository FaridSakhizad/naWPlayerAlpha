import Combine
import Foundation

@MainActor
final class AudioPlayerService: ObservableObject {
    @Published private(set) var currentTrack: AudioTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var playbackState: PlaybackState = .idle
    @Published var queue: [AudioTrack] = []
    @Published var currentIndex: Int?
    /// "Play Next" tracks, in the order they will play.
    @Published private(set) var upNext: [AudioTrack] = []
    /// When the current song ends, stop instead of going on (Winamp's "Stop after
    /// current"). Clears itself once it has fired.
    @Published var stopsAfterCurrent = false
    @Published var repeatMode: RepeatMode = .off
    @Published var shuffleEnabled = false {
        didSet {
            guard shuffleEnabled != oldValue else { return }
            playbackQueue.resetShuffle()
        }
    }
    @Published var equalizerEnabled = true {
        didSet { updateEQBypass() }
    }
    @Published var eqPreset: EQPreset = .flat
    @Published var eqGains: [Float] = EQPreset.flat.gains
    @Published var playbackError: String?
    @Published private(set) var playbackFailureReason: PlaybackFailureReason?
    /// Codec, sample rate etc. of the current track. Changes once per track.
    @Published private(set) var currentFormat: AudioFormatInfo?

    /// Position is published on its own object (see `PlaybackProgress`) so the
    /// 2 Hz position updates don't re-render every view that observes the player.
    let progress = PlaybackProgress()

    /// Last known playback position. Not `@Published` — observe `progress` instead.
    var elapsed: TimeInterval {
        progress.elapsed
    }

    private let audioEngineService = AudioEngineService()
    private let audioSessionService = AudioSessionService()
    private let nowPlayingService = NowPlayingService()
    private let remoteCommandService = RemoteCommandService()
    private let settingsStore = PlayerSettingsStore()
    private lazy var trackPlaybackScheduler = TrackPlaybackScheduler(audioEngineService: audioEngineService)
    private var timer: AnyCancellable?
    private var store: LibraryStore?
    private var playbackQueue = PlaybackQueue()
    private var playbackToken = UUID()
    private var wasPlayingBeforeInterruption = false

    init() {
        configureAudioSession()
        configureEngineObservers()
        configureRemoteCommands()
        loadEQSettings()
        resetEngineVolume()
        startTimer()
    }

    deinit {
        timer?.cancel()
        audioSessionService.tearDown()
        audioEngineService.tearDown()
        remoteCommandService.removeTargets()
    }

    func attachStore(_ store: LibraryStore) {
        self.store = store
    }

    func play(track: AudioTrack, in tracks: [AudioTrack]) {
        clearPlaybackFailure()
        playbackQueue.setTracks(tracks, startingAt: tracks.firstIndex(where: { $0.id == track.id }))
        syncPublishedQueueState()
        startCurrentTrack()
    }

    /// Called when the app comes back to the foreground. If nothing is playing, the
    /// system may have taken our audio session while we were suspended, so the next
    /// play activates it again instead of trusting the cached flag.
    func appDidBecomeActive() {
        if !isPlaying {
            audioSessionService.markInactive()
        }
    }

    /// Starts `track`, or keeps it going if it is already the current track: a double
    /// tap must never restart the song that is playing.
    func playOrContinue(_ track: AudioTrack, in tracks: [AudioTrack]) {
        if track.id == currentTrack?.id {
            if !isPlaying {
                resume()
            }
        } else {
            play(track: track, in: tracks)
        }
    }

    func playQueue(_ tracks: [AudioTrack], startingAt index: Int = 0) {
        guard tracks.indices.contains(index) else { return }
        clearPlaybackFailure()
        playbackQueue.setTracks(tracks, startingAt: index)
        syncPublishedQueueState()
        startCurrentTrack()
    }

    // MARK: - Up Next

    /// Queues `track` to play after the current song (after earlier Play Next picks).
    func playNext(_ track: AudioTrack) {
        playbackQueue.addToUpNext(track)
        syncPublishedQueueState()
    }

    func removeFromUpNext(_ track: AudioTrack) {
        playbackQueue.removeFromUpNext(trackID: track.id)
        syncPublishedQueueState()
    }

    /// Play Next if not queued yet, otherwise take it out of Up Next.
    func togglePlayNext(_ track: AudioTrack) {
        if upNextPosition(of: track.id) == nil {
            playNext(track)
        } else {
            removeFromUpNext(track)
        }
    }

    /// 1-based place of the track in Up Next.
    func upNextPosition(of trackID: AudioTrack.ID) -> Int? {
        upNext.firstIndex(where: { $0.id == trackID }).map { $0 + 1 }
    }

    func clearUpNext() {
        playbackQueue.clearUpNext()
        syncPublishedQueueState()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func dismissPlaybackError() {
        clearPlaybackFailure()
    }

    func pause() {
        guard isPlaying else { return }
        refreshElapsedFromEngine()
        audioEngineService.pause()
        transitionToPaused()
    }

    func resume() {
        guard currentTrack != nil else {
            if playbackQueue.isEmpty, !playbackQueue.upNext.isEmpty {
                // Nothing played yet, but songs were queued with Play Next.
                if playbackQueue.advance(shuffleEnabled: shuffleEnabled, repeatMode: repeatMode) {
                    startCurrentTrack()
                }
            } else if !playbackQueue.isEmpty {
                if currentIndex == nil {
                    playbackQueue.setTracks(playbackQueue.tracks, startingAt: 0)
                    syncPublishedQueueState()
                }
                startCurrentTrack()
            } else if let tracks = store?.tracks, !tracks.isEmpty {
                playQueue(tracks, startingAt: 0)
            } else {
                playbackState = .idle
            }
            return
        }
        guard let track = currentTrack else { return }
        withActiveSession { [weak self] in
            guard let self, self.currentTrack?.id == track.id else { return }
            // The system stops the engine on interruptions and hardware changes.
            // Resuming the player node on a stopped engine throws an ObjC exception
            // (crash), and the previously scheduled segment may be gone — so
            // reschedule from the last position.
            guard self.audioEngineService.isEngineRunning, self.playbackState == .paused else {
                self.schedule(track: track, startTime: self.elapsed, startsPlayback: true)
                return
            }
            do {
                try self.audioEngineService.play()
                self.transitionToPlaying()
            } catch {
                print("Engine restart failed: \(error)")
                // Most likely our session was taken away while we weren't looking.
                self.audioSessionService.markInactive()
                self.schedule(track: track, startTime: self.elapsed, startsPlayback: true)
            }
        }
    }

    func stop() {
        playbackToken = UUID()
        audioEngineService.stop()
        trackPlaybackScheduler.stopAccessingCurrentFile()
        progress.update(0)
        transitionToStopped()
    }

    func clearPlaybackContext() {
        stop()
        playbackQueue.clear()
        syncPublishedQueueState()
        currentTrack = nil
        currentFormat = nil
        progress.update(0)
        playbackState = .idle
        updateNowPlaying()
    }

    func next() {
        guard playbackQueue.advance(shuffleEnabled: shuffleEnabled, repeatMode: repeatMode) else {
            stop()
            return
        }
        syncPublishedQueueState()
        startCurrentTrack()
    }

    func previous() {
        guard !playbackQueue.isEmpty else { return }
        refreshElapsedFromEngine()
        if elapsed > 3 {
            seek(to: 0)
            return
        }
        if playbackQueue.isPlayingUpNext {
            // Back from a Play Next song to the list song that was playing before it.
            playbackQueue.leaveUpNext()
            if playbackQueue.currentTrack != nil {
                syncPublishedQueueState()
                startCurrentTrack()
            } else {
                seek(to: 0)
            }
            return
        }
        guard
            let previousIndex = playbackQueue.previousIndex(shuffleEnabled: shuffleEnabled, repeatMode: repeatMode),
            previousIndex != playbackQueue.currentIndex
        else {
            seek(to: 0)
            return
        }
        playbackQueue.moveTo(index: previousIndex)
        syncPublishedQueueState()
        startCurrentTrack()
    }

    func seek(to time: TimeInterval) {
        guard let track = currentTrack else { return }
        schedule(track: track, startTime: max(0, min(time, track.duration)), startsPlayback: isPlaying)
    }

    func moveQueueItems(from source: IndexSet, to destination: Int) {
        playbackQueue.moveItems(from: source, to: destination, keeping: currentTrack)
        syncPublishedQueueState()
    }

    func removeQueueItems(at offsets: IndexSet) {
        let removedCurrent = playbackQueue.removeItems(at: offsets)
        syncPublishedQueueState()
        if removedCurrent {
            playbackQueue.isEmpty ? stop() : startCurrentTrack()
        }
    }

    func removeTracks(withIDs ids: Set<AudioTrack.ID>) {
        let removedCurrent = playbackQueue.removeTracks(withIDs: ids)
        syncPublishedQueueState()

        if removedCurrent {
            currentTrack = nil
            currentFormat = nil
            stop()
            return
        }
        updateNowPlaying()
    }

    func applyPreset(_ preset: EQPreset) {
        eqPreset = preset
        if preset != .custom {
            eqGains = preset.gains
        }
        applyEQ()
        saveEQSettings()
    }

    func setGain(_ gain: Float, band index: Int) {
        guard eqGains.indices.contains(index) else { return }
        eqGains[index] = gain
        eqPreset = .custom
        applyEQ()
        saveEQSettings()
    }

    private func startCurrentTrack() {
        guard let track = playbackQueue.currentTrack else { return }
        currentTrack = track
        progress.update(0)
        syncPublishedQueueState()
        schedule(track: track, startTime: 0, startsPlayback: true)
    }

    private func schedule(
        track: AudioTrack,
        startTime: TimeInterval,
        startsPlayback: Bool = true,
        allowsCloudDownload: Bool = true
    ) {
        guard let store else {
            setPlaybackFailure(.missingStore)
            return
        }
        playbackState = .loading
        playbackToken = UUID()
        let token = playbackToken
        currentTrack = track
        withActiveSession { [weak self] in
            // Skipped if the user picked something else while the session activated.
            guard let self, self.playbackToken == token else { return }
            self.performSchedule(
                track: track,
                startTime: startTime,
                startsPlayback: startsPlayback,
                allowsCloudDownload: allowsCloudDownload,
                allowsSessionRetry: true,
                store: store,
                token: token
            )
        }
    }

    private func performSchedule(
        track: AudioTrack,
        startTime: TimeInterval,
        startsPlayback: Bool,
        allowsCloudDownload: Bool,
        allowsSessionRetry: Bool,
        store: LibraryStore,
        token: UUID
    ) {
        do {
            let format = try trackPlaybackScheduler.schedule(track: track, startTime: startTime, store: store, startsPlayback: startsPlayback) { [weak self] in
                Task { @MainActor in
                    self?.trackDidFinish(token: token)
                }
            }
            // Seeks reschedule the same file: only publish when it actually changed.
            if currentFormat != format {
                currentFormat = format
            }
            progress.update(startTime)
            clearPlaybackFailure()
            if startsPlayback {
                transitionToPlaying()
            } else {
                transitionToPaused()
            }
        } catch PlaybackError.needsDownload where allowsCloudDownload {
            downloadThenSchedule(track: track, startTime: startTime, startsPlayback: startsPlayback, token: token)
        } catch AudioEngineServiceError.engineStartFailed(let underlying) where allowsSessionRetry {
            // The engine can't start without an active session. Our "active" flag can be
            // stale (the system deactivates a suspended app's session without telling
            // it), so activate again and retry once before reporting an error.
            print("Engine start failed, reactivating the audio session: \(underlying)")
            audioSessionService.markInactive()
            withActiveSession { [weak self] in
                guard let self, self.playbackToken == token else { return }
                self.performSchedule(
                    track: track,
                    startTime: startTime,
                    startsPlayback: startsPlayback,
                    allowsCloudDownload: allowsCloudDownload,
                    allowsSessionRetry: false,
                    store: store,
                    token: token
                )
            }
        } catch {
            print("Playback failed: \(error)")
            playbackToken = UUID()
            isPlaying = false
            currentFormat = nil
            if PlaybackFailureMapper.shouldSilentlySkip(error) {
                skipUnavailableCurrentTrack()
                return
            }
            setPlaybackFailure(PlaybackFailureMapper.reason(for: error))
            updateNowPlaying()
        }
    }

    /// A linked track was evicted from the device by iOS: download it, then play.
    /// Abandoned if the user picks something else meanwhile (token changes).
    private func downloadThenSchedule(track: AudioTrack, startTime: TimeInterval, startsPlayback: Bool, token: UUID) {
        guard let store else { return }
        audioEngineService.stop()
        isPlaying = false
        playbackState = .loading
        currentFormat = nil
        progress.update(startTime)
        updateNowPlaying()

        let resolver = TrackFileResolver(store: store)
        Task { [weak self] in
            do {
                try await resolver.downloadIfNeeded(for: track)
                guard let self, self.playbackToken == token else { return }
                self.schedule(track: track, startTime: startTime, startsPlayback: startsPlayback, allowsCloudDownload: false)
            } catch {
                guard let self, self.playbackToken == token else { return }
                print("Cloud download failed: \(error)")
                self.playbackToken = UUID()
                self.setPlaybackFailure(.cloudDownloadFailed)
                self.updateNowPlaying()
            }
        }
    }

    private func skipUnavailableCurrentTrack() {
        if playbackQueue.isPlayingUpNext {
            // A Play Next file that can't be played: drop it and go on.
            playbackQueue.leaveUpNext()
            clearPlaybackFailure()
            next()
            return
        }
        if let currentIndex = playbackQueue.currentIndex {
            _ = playbackQueue.removeItems(at: IndexSet(integer: currentIndex))
            syncPublishedQueueState()
        }

        clearPlaybackFailure()
        guard !playbackQueue.isEmpty else {
            currentTrack = nil
            currentFormat = nil
            progress.update(0)
            playbackState = .idle
            updateNowPlaying()
            return
        }

        startCurrentTrack()
    }

    private func trackDidFinish(token: UUID) {
        guard isPlaying, token == playbackToken else { return }
        if stopsAfterCurrent {
            stopsAfterCurrent = false
            stopBeforeNextTrack()
            return
        }
        if repeatMode == .one, let track = currentTrack {
            schedule(track: track, startTime: 0, startsPlayback: true)
        } else {
            next()
        }
    }

    /// Stop after current: move on to the next song but don't start it, so Play
    /// continues the list from there. At the end of the list, just stop.
    private func stopBeforeNextTrack() {
        let advanced = repeatMode != .one
            && playbackQueue.advance(shuffleEnabled: shuffleEnabled, repeatMode: repeatMode)
        stop()
        guard advanced, let track = playbackQueue.currentTrack else { return }
        syncPublishedQueueState()
        currentTrack = track
        currentFormat = nil
        updateNowPlaying()
    }

    private func configureEngineObservers() {
        audioEngineService.onConfigurationChange = { [weak self] in
            Task { @MainActor in
                self?.handleEngineConfigurationChange()
            }
        }
    }

    /// The system stopped the engine because the output hardware changed
    /// (headphones, AirPods, CarPlay…). Reschedule from the last known position,
    /// keeping the play/pause state the user expects.
    private func handleEngineConfigurationChange() {
        guard
            let track = currentTrack,
            playbackState == .playing || playbackState == .paused
        else { return }
        schedule(track: track, startTime: elapsed, startsPlayback: isPlaying)
    }

    private func refreshElapsedFromEngine() {
        guard let time = audioEngineService.currentTime else { return }
        let duration = currentTrack?.duration ?? 0
        progress.update(duration > 0 ? min(time, duration) : time)
    }

    private func configureAudioSession() {
        do {
            try audioSessionService.configure(
                onInterruption: { [weak self] event in
                    self?.handleAudioSessionInterruption(event)
                },
                onRouteChange: { [weak self] event in
                    self?.handleAudioRouteChange(event)
                }
            )
        } catch {
            print("Audio session setup failed: \(error)")
        }
    }

    private func handleAudioSessionInterruption(_ event: AudioSessionInterruption) {
        switch event {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                pause()
            }
        case .ended(let shouldResume):
            // resume() reactivates the session (off the main thread) when needed.
            guard wasPlayingBeforeInterruption, shouldResume else {
                wasPlayingBeforeInterruption = false
                updateNowPlaying()
                return
            }
            wasPlayingBeforeInterruption = false
            resume()
        case .unknown:
            wasPlayingBeforeInterruption = false
        }
    }

    private func handleAudioRouteChange(_ event: AudioRouteChange) {
        if event == .oldDeviceUnavailable, isPlaying {
            pause()
        }
    }

    /// Runs `body` once the audio session is active. Usually it already is and `body`
    /// runs immediately; otherwise the session is activated off the main thread first.
    private func withActiveSession(_ body: @escaping () -> Void) {
        if audioSessionService.isActive {
            body()
            return
        }
        audioSessionService.activate { [weak self] result in
            switch result {
            case .success:
                body()
            case .failure(let error):
                print("Audio session activation failed: \(error)")
                guard let self else { return }
                self.isPlaying = false
                self.setPlaybackFailure(.audioSessionUnavailable)
                self.updateNowPlaying()
            }
        }
    }

    private func setPlaybackFailure(_ reason: PlaybackFailureReason) {
        playbackFailureReason = reason
        playbackError = reason.message
        playbackState = .failed
    }

    private func clearPlaybackFailure() {
        playbackFailureReason = nil
        playbackError = nil
    }

    private func transitionToPlaying() {
        isPlaying = true
        playbackState = .playing
        updateNowPlaying()
    }

    private func transitionToPaused() {
        isPlaying = false
        playbackState = .paused
        updateNowPlaying()
    }

    private func transitionToStopped() {
        isPlaying = false
        playbackState = .stopped
        updateNowPlaying()
    }

    private func applyEQ() {
        audioEngineService.applyEQ(gains: eqGains, isEnabled: equalizerEnabled)
    }

    private func updateEQBypass() {
        audioEngineService.setEQEnabled(equalizerEnabled)
        settingsStore.saveEQEnabled(equalizerEnabled)
    }

    private func startTimer() {
        timer = Timer.publish(every: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self, self.isPlaying else { return }
                // Lock screen extrapolates the position from the playback rate, so
                // Now Playing is only refreshed on state changes and seeks.
                self.refreshElapsedFromEngine()
            }
    }

    private func syncPublishedQueueState() {
        queue = playbackQueue.tracks
        currentIndex = playbackQueue.currentIndex
        if upNext.map(\.id) != playbackQueue.upNext.map(\.id) {
            upNext = playbackQueue.upNext
        }
    }

    private func configureRemoteCommands() {
        remoteCommandService.configure(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            next: { [weak self] in self?.next() },
            previous: { [weak self] in self?.previous() },
            seek: { [weak self] position in self?.seek(to: position) }
        )
    }

    private func updateNowPlaying() {
        nowPlayingService.update(track: currentTrack, isPlaying: isPlaying, elapsed: elapsed, store: store)
    }

    private func loadEQSettings() {
        let settings = settingsStore.loadEQSettings()
        equalizerEnabled = settings.isEnabled
        eqPreset = settings.preset
        eqGains = settings.gains
        applyEQ()
    }

    private func saveEQSettings() {
        settingsStore.saveEQPreset(eqPreset, gains: eqGains)
    }

    /// There is no in-app volume: the phone's own volume (buttons, Control Center)
    /// is the only one, so the engine always plays at full level. Also clears a
    /// level saved by builds that had a volume slider.
    private func resetEngineVolume() {
        audioEngineService.volume = 1
        settingsStore.removeLegacyVolume()
    }
}
