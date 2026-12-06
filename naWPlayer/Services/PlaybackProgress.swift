import Foundation

/// Playback position, published separately from `AudioPlayerService` so that only
/// views which actually show the position (seek bar, timers) re-render while a
/// track is playing — not the whole view tree observing the player.
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published fileprivate(set) var elapsed: TimeInterval = 0

    func update(_ newValue: TimeInterval) {
        guard abs(newValue - elapsed) >= 0.01 else { return }
        elapsed = newValue
    }
}
