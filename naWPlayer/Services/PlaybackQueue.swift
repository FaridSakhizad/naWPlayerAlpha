import Foundation

struct PlaybackQueue {
    private(set) var tracks: [AudioTrack] = []
    private(set) var currentIndex: Int?
    /// Play order used while shuffle is on. Indices into `tracks`; the current
    /// track's position in this array is the shuffle "cursor".
    private var shuffledOrder: [Int] = []

    var currentTrack: AudioTrack? {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    var isEmpty: Bool {
        tracks.isEmpty
    }

    /// Replaces the queue. Resets the shuffle order.
    mutating func setTracks(_ newTracks: [AudioTrack], startingAt index: Int?) {
        tracks = newTracks
        currentIndex = index.flatMap { newTracks.indices.contains($0) ? $0 : nil }
        shuffledOrder = []
    }

    /// Moves the cursor within the existing queue. Keeps the shuffle order intact.
    mutating func moveTo(index: Int) {
        guard tracks.indices.contains(index) else { return }
        currentIndex = index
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
        tracks.move(fromOffsets: source, toOffset: destination)
        if let currentTrack {
            currentIndex = tracks.firstIndex(where: { $0.id == currentTrack.id })
        }
        shuffledOrder = []
    }

    mutating func removeItems(at offsets: IndexSet) -> Bool {
        let activeTrack = currentTrack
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
        return removedCurrent
    }

    mutating func removeTracks(withIDs ids: Set<AudioTrack.ID>) -> Bool {
        guard !ids.isEmpty else { return false }
        let activeTrack = currentTrack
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
        return removedCurrent
    }

    mutating func clear() {
        tracks.removeAll()
        currentIndex = nil
        shuffledOrder = []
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
