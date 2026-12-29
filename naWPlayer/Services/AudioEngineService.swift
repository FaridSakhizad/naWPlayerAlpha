import AVFoundation

enum AudioEngineServiceError: LocalizedError {
    case emptyFile
    /// AVAudioEngine refused to start — almost always because our audio session is
    /// not (or no longer) active. Not a problem with the file.
    case engineStartFailed(Error)

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            "The audio file has no playable samples."
        case .engineStartFailed(let underlying):
            "The audio engine could not start: \(underlying.localizedDescription)"
        }
    }
}

final class AudioEngineService {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let eqNode = AVAudioUnitEQ(numberOfBands: EQPreset.bandFrequencies.count)
    private var audioFile: AVAudioFile?
    private var currentEngineFormat: AVAudioFormat?
    private var segmentStartTime: TimeInterval = 0
    private var configurationObserver: NSObjectProtocol?

    /// Called (on an arbitrary thread) when the system stops the engine because the
    /// audio hardware configuration changed (e.g. headphones / Bluetooth connected).
    var onConfigurationChange: (() -> Void)?

    var volume: Float {
        get { playerNode.volume }
        set { playerNode.volume = newValue }
    }

    var isEngineRunning: Bool {
        engine.isRunning
    }

    /// Current playback position of the scheduled segment, measured by the render clock.
    /// Returns nil when the player node isn't rendering (stopped, or engine not running).
    var currentTime: TimeInterval? {
        guard
            engine.isRunning,
            let nodeTime = playerNode.lastRenderTime,
            nodeTime.isSampleTimeValid,
            let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
            playerTime.sampleRate > 0
        else {
            return nil
        }
        return segmentStartTime + max(0, Double(playerTime.sampleTime) / playerTime.sampleRate)
    }

    init() {
        configureEngine()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.onConfigurationChange?()
        }
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    /// Starts the engine if the system stopped it (interruption, route/config change),
    /// then resumes the player node. Calling `playerNode.play()` on a stopped engine
    /// raises an Objective-C exception, so the engine must always be running first.
    func play() throws {
        try startEngineIfNeeded()
        playerNode.play()
    }

    func pause() {
        playerNode.pause()
    }

    func stop() {
        playerNode.stop()
    }

    func tearDown() {
        playerNode.stop()
        engine.stop()
    }

    func schedule(
        file: AVAudioFile,
        format: AVAudioFormat,
        startTime: TimeInterval,
        startsPlayback: Bool,
        completion: @escaping () -> Void
    ) throws {
        audioFile = file
        playerNode.stop()
        try prepareEngineIfNeeded(for: format)

        let sampleRate = format.sampleRate
        let startFrame = AVAudioFramePosition(startTime * sampleRate)
        let availableFrames = max(0, file.length - startFrame)
        let frameCount = AVAudioFrameCount(min(Int64(UInt32.max), availableFrames))

        guard frameCount > 0 else {
            throw AudioEngineServiceError.emptyFile
        }

        segmentStartTime = Double(startFrame) / sampleRate

        // .dataPlayedBack fires when the audio has actually been heard, not merely read
        // from the file, so the end of the track isn't cut off.
        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: frameCount,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { _ in
            completion()
        }

        try startEngineIfNeeded()
        if startsPlayback {
            playerNode.play()
        }
    }

    private func startEngineIfNeeded() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw AudioEngineServiceError.engineStartFailed(error)
        }
    }

    func applyEQ(gains: [Float], isEnabled: Bool) {
        for (index, band) in eqNode.bands.enumerated() where gains.indices.contains(index) {
            band.gain = gains[index]
        }
        setEQEnabled(isEnabled)
    }

    func setEQEnabled(_ isEnabled: Bool) {
        for band in eqNode.bands {
            band.bypass = !isEnabled
        }
    }

    private func configureEngine() {
        engine.attach(playerNode)
        engine.attach(eqNode)
        for (index, band) in eqNode.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = EQPreset.bandFrequencies[index]
            band.bandwidth = 0.8
            band.bypass = false
        }
    }

    private func prepareEngineIfNeeded(for format: AVAudioFormat) throws {
        let needsReconnect =
            currentEngineFormat?.sampleRate != format.sampleRate ||
            currentEngineFormat?.channelCount != format.channelCount

        if needsReconnect {
            engine.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.disconnectNodeOutput(eqNode)
            engine.connect(playerNode, to: eqNode, format: format)
            engine.connect(eqNode, to: engine.mainMixerNode, format: format)
            currentEngineFormat = format
        }
    }
}
