import Foundation

@MainActor
final class PlaylistViewModel: ObservableObject {
    let store: LibraryStore

    init(store: LibraryStore) {
        self.store = store
    }

    func tracks(for playlist: Playlist) -> [AudioTrack] {
        // One dictionary instead of a linear search per entry: O(n) rather than O(n·m).
        let tracksByID = Dictionary(store.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playlist.trackIDs.compactMap { tracksByID[$0] }
    }

    func add(_ track: AudioTrack, to playlist: Playlist) {
        var ids = playlist.trackIDs
        ids.append(track.id)
        store.setTrackIDs(ids, for: playlist)
    }

    func remove(at offsets: IndexSet, from playlist: Playlist) {
        var ids = playlist.trackIDs
        ids.remove(atOffsets: offsets)
        store.setTrackIDs(ids, for: playlist)
    }

    func move(from source: IndexSet, to destination: Int, in playlist: Playlist) {
        var ids = playlist.trackIDs
        ids.move(fromOffsets: source, toOffset: destination)
        store.setTrackIDs(ids, for: playlist)
    }

    // MARK: - Cleanup

    func shuffleOrder(of playlist: Playlist) {
        store.setTrackIDs(playlist.trackIDs.shuffled(), for: playlist)
    }

    func reverseOrder(of playlist: Playlist) {
        store.setTrackIDs(playlist.trackIDs.reversed(), for: playlist)
    }

    /// Removes repeated entries, keeping the first: the same track added twice, or the
    /// same file imported twice as two tracks (same `sourceFingerprint`).
    /// Returns how many entries were removed.
    @discardableResult
    func removeDuplicates(from playlist: Playlist) -> Int {
        let tracksByID = Dictionary(store.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seenKeys = Set<String>()
        var kept: [UUID] = []
        for id in playlist.trackIDs {
            let key = tracksByID[id]?.sourceFingerprint ?? id.uuidString
            if seenKeys.insert(key).inserted {
                kept.append(id)
            }
        }
        let removedCount = playlist.trackIDs.count - kept.count
        if removedCount > 0 {
            store.setTrackIDs(kept, for: playlist)
        }
        return removedCount
    }

    /// Removes these tracks from the playlist only; they stay in the library.
    func removeTracks(withIDs ids: Set<UUID>, from playlist: Playlist) {
        store.setTrackIDs(playlist.trackIDs.filter { !ids.contains($0) }, for: playlist)
    }
}
