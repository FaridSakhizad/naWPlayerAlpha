import MediaPlayer
import UIKit

@MainActor
final class NowPlayingService {
    private var cachedArtworkTrackID: AudioTrack.ID?
    private var cachedArtworkFileName: String?
    private var cachedArtwork: MPMediaItemArtwork?

    /// Call on state changes (track change, play/pause, seek) only. The system
    /// extrapolates the position from `PlaybackRate`, so periodic updates aren't needed.
    func update(track: AudioTrack?, isPlaying: Bool, elapsed: TimeInterval, store: LibraryStore?) {
        guard let track else {
            clear()
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        if let artwork = artwork(for: track, store: store) {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        cachedArtworkTrackID = nil
        cachedArtworkFileName = nil
        cachedArtwork = nil
    }

    /// Artwork is decoded from disk once per track instead of on every update.
    private func artwork(for track: AudioTrack, store: LibraryStore?) -> MPMediaItemArtwork? {
        if track.id == cachedArtworkTrackID, track.artworkFileName == cachedArtworkFileName {
            return cachedArtwork
        }

        cachedArtworkTrackID = track.id
        cachedArtworkFileName = track.artworkFileName
        cachedArtwork = nil

        guard
            let store,
            let artworkURL = store.artworkURL(for: track),
            let image = UIImage(contentsOfFile: artworkURL.path)
        else {
            return nil
        }

        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        cachedArtwork = artwork
        return artwork
    }
}
