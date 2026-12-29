import AVFoundation
import Combine
import Foundation

enum AudioSessionInterruption {
    case began
    case ended(shouldResume: Bool)
    case unknown
}

enum AudioRouteChange {
    case oldDeviceUnavailable
}

/// Owns the app's AVAudioSession.
///
/// The session is activated only when playback actually starts (activating it stops
/// other apps' audio, so merely opening the app must not do it), and never on the
/// main thread: `setActive` is a synchronous call into the system audio daemon that
/// can block for a long time, e.g. while another app's audio is being stopped.
/// Used from the main thread only.
final class AudioSessionService {
    private var observers: [AnyCancellable] = []
    private let activationQueue = DispatchQueue(label: "naWPlayer.audioSession", qos: .userInitiated)

    /// Whether we believe our session is active. Cleared when the system deactivates
    /// it (interruption began, media services reset). This is a cache, not the truth:
    /// while the app is suspended the system can take the session away without telling
    /// us, so callers also clear it when audio fails to start (see `markInactive`).
    private(set) var isActive = false

    /// Forget that the session is active, so the next playback activates it again.
    func markInactive() {
        isActive = false
    }

    func configure(
        onInterruption: @MainActor @escaping (AudioSessionInterruption) -> Void,
        onRouteChange: @MainActor @escaping (AudioRouteChange) -> Void
    ) throws {
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        configureObservers(onInterruption: onInterruption, onRouteChange: onRouteChange)
    }

    /// Activates the session off the main thread and reports back on the main actor.
    /// Callers check `isActive` first to skip the round trip when it's already active.
    /// (iOS 27 adds an asynchronous `activate(options:completionHandler:)`; a
    /// background queue does the same job on every version we support.)
    func activate(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        activationQueue.async { [weak self] in
            let result = Result { try AVAudioSession.sharedInstance().setActive(true) }
            Task { @MainActor in
                if case .success = result {
                    self?.isActive = true
                }
                completion(result)
            }
        }
    }

    func tearDown() {
        observers.removeAll()
    }

    private func configureObservers(
        onInterruption: @MainActor @escaping (AudioSessionInterruption) -> Void,
        onRouteChange: @MainActor @escaping (AudioRouteChange) -> Void
    ) {
        let center = NotificationCenter.default
        observers = [
            center.publisher(for: AVAudioSession.interruptionNotification)
                .sink { [weak self] notification in
                    let event = Self.interruption(from: notification)
                    Task { @MainActor in
                        if case .began = event {
                            // The system has deactivated us; play must activate again.
                            self?.isActive = false
                        }
                        onInterruption(event)
                    }
                },
            center.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        // The audio daemon restarted: the session is gone and its
                        // category must be set again.
                        self?.isActive = false
                        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
                    }
                },
            center.publisher(for: AVAudioSession.routeChangeNotification)
                .sink { notification in
                    guard let event = Self.routeChange(from: notification) else { return }
                    Task { @MainActor in onRouteChange(event) }
                }
        ]
    }

    private static func interruption(from notification: Notification) -> AudioSessionInterruption {
        guard
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else {
            return .unknown
        }

        switch type {
        case .began:
            return .began
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            let shouldResume = rawOptions.map {
                AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume)
            } ?? false
            return .ended(shouldResume: shouldResume)
        @unknown default:
            return .unknown
        }
    }

    private static func routeChange(from notification: Notification) -> AudioRouteChange? {
        guard
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else {
            return nil
        }

        return reason == .oldDeviceUnavailable ? .oldDeviceUnavailable : nil
    }
}
