import XCTest
@testable import naWPlayer

final class PlaybackQueueTests: XCTestCase {
    private func makeTracks(_ count: Int) -> [AudioTrack] {
        (0..<count).map { AudioTrack(title: "Track \($0)", storageLocation: .sandbox(fileName: "\($0).mp3")) }
    }

    /// Advances like `AudioPlayerService.next()` does and returns the indices played,
    /// starting with the current one.
    private func playThrough(_ queue: inout PlaybackQueue, shuffle: Bool, repeatMode: RepeatMode, limit: Int) -> [Int] {
        var played = [queue.currentIndex!]
        while played.count < limit, let next = queue.nextIndex(shuffleEnabled: shuffle, repeatMode: repeatMode) {
            queue.moveTo(index: next)
            played.append(next)
        }
        return played
    }

    // MARK: - Linear

    func testLinearNextStopsAtEndWithRepeatOff() {
        var queue = PlaybackQueue()
        queue.setTracks(makeTracks(3), startingAt: 0)
        XCTAssertEqual(playThrough(&queue, shuffle: false, repeatMode: .off, limit: 10), [0, 1, 2])
    }

    func testLinearNextWrapsWithRepeatAll() {
        var queue = PlaybackQueue()
        queue.setTracks(makeTracks(3), startingAt: 1)
        XCTAssertEqual(playThrough(&queue, shuffle: false, repeatMode: .all, limit: 5), [1, 2, 0, 1, 2])
    }

    func testPreviousAtStartWithRepeatOffStaysOnCurrent() {
        var queue = PlaybackQueue()
        queue.setTracks(makeTracks(3), startingAt: 0)
        XCTAssertEqual(queue.previousIndex(shuffleEnabled: false, repeatMode: .off), 0)
        XCTAssertEqual(queue.previousIndex(shuffleEnabled: false, repeatMode: .all), 2)
    }

    // MARK: - Shuffle

    func testShufflePlaysEveryTrackOnceThenStops() {
        for _ in 0..<50 {
            var queue = PlaybackQueue()
            queue.setTracks(makeTracks(6), startingAt: 2)
            let played = playThrough(&queue, shuffle: true, repeatMode: .off, limit: 20)
            XCTAssertEqual(played.first, 2, "the current track starts the shuffle order")
            XCTAssertEqual(played.count, 6, "repeat off must stop after one round")
            XCTAssertEqual(Set(played), Set(0..<6), "every track plays exactly once")
        }
    }

    func testShuffleRepeatAllStartsNewRoundWithoutRepeatingLastTrack() {
        for _ in 0..<50 {
            var queue = PlaybackQueue()
            queue.setTracks(makeTracks(5), startingAt: 0)
            let firstRound = playThrough(&queue, shuffle: true, repeatMode: .all, limit: 5)
            XCTAssertEqual(Set(firstRound), Set(0..<5))

            let next = queue.nextIndex(shuffleEnabled: true, repeatMode: .all)
            XCTAssertNotNil(next)
            XCTAssertNotEqual(next, firstRound.last, "a new round must not replay the track that just ended")
        }
    }

    func testShufflePreviousWalksBackThroughTheSameOrder() {
        var queue = PlaybackQueue()
        queue.setTracks(makeTracks(6), startingAt: 0)
        let played = playThrough(&queue, shuffle: true, repeatMode: .off, limit: 4)

        XCTAssertEqual(queue.previousIndex(shuffleEnabled: true, repeatMode: .off), played[2])
        queue.moveTo(index: played[2])
        XCTAssertEqual(queue.previousIndex(shuffleEnabled: true, repeatMode: .off), played[1])
        queue.moveTo(index: played[1])
        XCTAssertEqual(queue.nextIndex(shuffleEnabled: true, repeatMode: .off), played[2], "next after previous goes forward again")
    }

    func testResetShuffleStartsAFreshOrderFromCurrentTrack() {
        var queue = PlaybackQueue()
        queue.setTracks(makeTracks(4), startingAt: 0)
        _ = playThrough(&queue, shuffle: true, repeatMode: .off, limit: 3)
        let current = queue.currentIndex!

        queue.resetShuffle()
        var played = playThrough(&queue, shuffle: true, repeatMode: .off, limit: 10)
        XCTAssertEqual(played.removeFirst(), current)
        XCTAssertEqual(played.count, 3, "after a reset the other tracks each play once")
        XCTAssertFalse(played.contains(current))
    }

    // MARK: - Editing the queue

    func testMoveItemsKeepsCurrentTrack() {
        let tracks = makeTracks(4)
        var queue = PlaybackQueue()
        queue.setTracks(tracks, startingAt: 1)
        queue.moveItems(from: IndexSet(integer: 1), to: 4, keeping: queue.currentTrack)
        XCTAssertEqual(queue.currentTrack?.id, tracks[1].id)
        XCTAssertEqual(queue.currentIndex, 3)
    }

    func testRemovingOtherTracksKeepsCurrentTrack() {
        let tracks = makeTracks(4)
        var queue = PlaybackQueue()
        queue.setTracks(tracks, startingAt: 2)
        let removedCurrent = queue.removeTracks(withIDs: [tracks[0].id, tracks[3].id])
        XCTAssertFalse(removedCurrent)
        XCTAssertEqual(queue.currentTrack?.id, tracks[2].id)
        XCTAssertEqual(queue.tracks.count, 2)
    }

    func testRemovingCurrentTrackIsReported() {
        let tracks = makeTracks(3)
        var queue = PlaybackQueue()
        queue.setTracks(tracks, startingAt: 1)
        XCTAssertTrue(queue.removeTracks(withIDs: [tracks[1].id]))
        XCTAssertNil(queue.currentIndex)
    }

    func testCurrentTrackIsFoundByIDAfterMetadataEdit() {
        var tracks = makeTracks(3)
        var queue = PlaybackQueue()
        queue.setTracks(tracks, startingAt: 0)
        tracks[2].title = "Renamed"
        queue.setCurrentTrack(tracks[2])
        XCTAssertEqual(queue.currentIndex, 2, "tracks are matched by id, not by every field")
    }
}
