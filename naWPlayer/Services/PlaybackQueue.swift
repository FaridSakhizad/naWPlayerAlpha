import Foundation

struct PlaybackQueue {
    private(set) var tracks: [AudioTrack] = []
    private(set) var currentIndex: Int?
    /// Play order used while shuffle is on. Indices into `tracks`; the current
    /// track's position in this array is the shuffle "cursor".
    private var shuffledOrder: [Int] = []
    /// "Play Next" tracks, first in, first out (like Winamp's queue). They play before
    /// the list continues. While one plays, `currentIndex` stays on the list track that
    /// was playing before, so the list resumes right after it.
    private(set) var upNext: [AudioTrack] = []
    /// The Up Next track playing now. While set, it is `currentTrack`.
    private(set) var upNextCurrent: AudioTrack?

    var currentTrack: AudioTrack? {
        upNextCurrent ?? contextTrack
    }

    /// The list track at the cursor, ignoring Up Next.
    private var contextTrack: AudioTrack? {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    var isPlayingUpNext: Bool {
        upNextCurrent != nil
    }

    var isEmpty: Bool {
        tracks.isEmpty
    }

    /// Replaces the queue. Resets the shuffle order.
    /// Keeps Up Next: picking another song doesn't throw away what the user queued.
    mutating func setTracks(_ newTracks: [AudioTrack], startingAt index: Int?) {
        upNextCurrent = nil
        tracks = newTracks
        currentIndex = index.flatMap { newTracks.indices.contains($0) ? $0 : nil }
        shuffledOrder = []
    }

    /// Moves the cursor within the existing queue. Keeps the shuffle order intact.
    mutating func moveTo(index: Int) {
        guard tracks.indices.contains(index) else { return }
        upNextCurrent = nil
        currentIndex = index
    }

    // MARK: - Up Next

    mutating func addToUpNext(_ track: AudioTrack) {
        upNext.append(track)
    }

    mutating func removeFromUpNext(trackID: AudioTrack.ID) {
        upNext.removeAll { $0.id == trackID }
    }

    mutating func clearUpNext() {
        upNext.removeAll()
    }

    /// Moves to whatever plays next: the first Up Next track, otherwise the next list
    /// track. Returns false at the end of the list (nothing changes then).
    mutating func advance(shuffleEnabled: Bool, repeatMode: RepeatMode) -> Bool {
        if !upNext.isEmpty {
            upNextCurrent = upNext.removeFirst()
            return true
        }
        guard let next = nextIndex(shuffleEnabled: shuffleEnabled, repeatMode: repeatMode) else {
            return false
        }
        upNextCurrent = nil
        currentIndex = next
        return true
    }

    /// Stops treating the current Up Next track as current, so `currentTrack` is the
    /// list track again (used by Previous and when an Up Next file can't be played).
    mutating func leaveUpNext() {
        upNextCurrent = nil
    }

    mutating func setCurrentTrack(_ track: AudioTrack) {
        currentIndex = tracks.firstIndex(where: { $0.id == track.id })
    }

    mutating func resetShuffle() {
        shuffledOrder = []
    }

    mutating func nextIndex(shuffleEnabled: Bool, repeatMode: RepeatMode) -> Int? {
        guard !tracks.isEmpty else { return nil }
        if shuffleEnabled {
            return nextShuffleIndex(repeatMode: repeatMode)
        }
        if let currentIndex, currentIndex + 1 < tracks.count {
            return currentIndex + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    mutating func previousIndex(shuffleEnabled: Bool, repeatMode: RepeatMode) -> Int? {
        guard !tracks.isEmpty else { return nil }
        if shuffleEnabled {
            return previousShuffleIndex(repeatMode: repeatMode)
        }
        if let currentIndex, currentIndex > 0 {
            return currentIndex - 1
        }
        if repeatMode == .all {
            return tracks.count - 1
        }
        return currentIndex
    }

    mutating func moveItems(from source: IndexSet, to destination: Int, keeping currentTrack: AudioTrack?) {
        let anchor = contextTrack ?? currentTrack
        tracks.move(fromOffsets: source, toOffset: destination)
        if let anchor {
            currentIndex = tracks.firstIndex(where: { $0.id == anchor.id })
        }
        shuffledOrder = []
    }

    /// Returns true if the track that is playing was removed.
    mutating func removeItems(at offsets: IndexSet) -> Bool {
        let activeTrack = contextTrack
        let removedCurrent = offsets.contains { index in
            guard tracks.indices.contains(index), let currentIndex else { return false }
            return index == currentIndex
        }
        tracks.remove(atOffsets: offsets)
        if removedCurrent {
            currentIndex = tracks.isEmpty ? nil : min(currentIndex ?? 0, tracks.count - 1)
        } else if let activeTrack {
            currentIndex = tracks.firstIndex(where: { $0.id == activeTrack.id })
        }
        shuffledOrder = []
        // An Up Next track is playing: removing list items never removes it.
        return removedCurrent && upNextCurrent == nil
    }

    /// Removes the tracks from the list and from Up Next. Returns true if the track
    /// that is playing was removed.
    mutating func removeTracks(withIDs ids: Set<AudioTrack.ID>) -> Bool {
        guard !ids.isEmpty else { return false }
        upNext.removeAll { ids.contains($0.id) }
        if let upNextCurrent, ids.contains(upNextCurrent.id) {
            self.upNextCurrent = nil
            let anchor = contextTrack
            tracks.removeAll { ids.contains($0.id) }
            currentIndex = anchor.flatMap { anchor in tracks.firstIndex(where: { $0.id == anchor.id }) }
            shuffledOrder = []
            return true
        }
        let activeTrack = contextTrack
        let removedCurrent = activeTrack.map { ids.contains($0.id) } ?? false
        tracks.removeAll { ids.contains($0.id) }
        if removedCurrent {
            currentIndex = nil
        } else if let activeTrack {
            currentIndex = tracks.firstIndex(where: { $0.id == activeTrack.id })
        } else if tracks.isEmpty {
            currentIndex = nil
        } else {
            currentIndex = min(currentIndex ?? 0, tracks.count - 1)
        }
        shuffledOrder = []
        return removedCurrent && upNextCurrent == nil
    }

    mutating func clear() {
        tracks.removeAll()
        currentIndex = nil
        shuffledOrder = []
        upNext.removeAll()
        upNextCurrent = nil
    }

    // MARK: - Shuffle

    /// Makes sure `shuffledOrder` is a valid permutation of `tracks` that contains
    /// the current track. A fresh order starts with the current track, so the
    /// remaining tracks all play exactly once before the order runs out.
    private mutating func ensureShuffleOrder() {
        let isValid = shuffledOrder.count == tracks.count
            && Set(shuffledOrder) == Set(tracks.indices)
        guard !isValid else { return }
        shuffledOrder = Self.makeShuffleOrder(count: tracks.count, first: currentIndex)
    }

    private mutating func nextShuffleIndex(repeatMode: RepeatMode) -> Int? {
        ensureShuffleOrder()
        guard
            let currentIndex,
            let position = shuffledOrder.firstIndex(of: currentIndex)
        else {
            return shuffledOrder.first
        }
        if position + 1 < shuffledOrder.count {
            return shuffledOrder[position + 1]
        }
        guard repeatMode == .all else { return nil }
        // New round: reshuffle, but avoid repeating the track that just played.
        shuffledOrder = Self.makeShuffleOrder(count: tracks.count, first: nil)
        if shuffledOrder.count > 1, shuffledOrder.first == currentIndex {
            shuffledOrder.swapAt(0, shuffledOrder.count - 1)
        }
        return shuffledOrder.first
    }

    private mutating func previousShuffleIndex(repeatMode: RepeatMode) -> Int? {
        ensureShuffleOrder()
        guard
            let currentIndex,
            let position = shuffledOrder.firstIndex(of: currentIndex)
        else {
            return currentIndex
        }
        if position > 0 {
            return shuffledOrder[position - 1]
        }
        if repeatMode == .all {
            return shuffledOrder.last
        }
        return currentIndex
    }

    private static func makeShuffleOrder(count: Int, first: Int?) -> [Int] {
        var order = Array(0..<count).shuffled()
        if let first, let position = order.firstIndex(of: first) {
            order.swapAt(0, position)
        }
        return order
    }
}
