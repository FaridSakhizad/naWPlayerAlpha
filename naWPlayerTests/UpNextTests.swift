import XCTest
@testable import naWPlayer

final class UpNextTests: XCTestCase {
    private let list = (0..<5).map { AudioTrack(title: "List \($0)", storageLocation: .sandbox(fileName: "l\($0).mp3")) }
    private let extraA = AudioTrack(title: "Extra A", storageLocation: .sandbox(fileName: "a.mp3"))
    private let extraB = AudioTrack(title: "Extra B", storageLocation: .sandbox(fileName: "b.mp3"))

    /// Titles played after the current one, advancing like `AudioPlayerService.next()`.
    private func upcoming(_ queue: inout PlaybackQueue, limit: Int = 10) -> [String] {
        var titles: [String] = []
        while titles.count < limit, queue.advance(shuffleEnabled: false, repeatMode: .off) {
            titles.append(queue.currentTrack!.title)
        }
        return titles
    }

    func testUpNextPlaysFirstInOrderThenListResumesAfterCurrent() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 1)
        queue.addToUpNext(extraA)
        queue.addToUpNext(extraB)
        XCTAssertEqual(upcoming(&queue), ["Extra A", "Extra B", "List 2", "List 3", "List 4"])
    }

    func testListCursorStaysWhileUpNextPlays() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 1)
        queue.addToUpNext(extraA)
        XCTAssertTrue(queue.advance(shuffleEnabled: false, repeatMode: .off))
        XCTAssertTrue(queue.isPlayingUpNext)
        XCTAssertEqual(queue.currentTrack?.id, extraA.id)
        XCTAssertEqual(queue.currentIndex, 1)

        queue.leaveUpNext()
        XCTAssertEqual(queue.currentTrack?.id, list[1].id, "Previous goes back to the list song")
    }

    func testPickingAnotherSongKeepsUpNext() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 0)
        queue.addToUpNext(extraA)
        queue.setTracks(list, startingAt: 3)
        XCTAssertEqual(queue.upNext.map(\.id), [extraA.id])
        XCTAssertEqual(upcoming(&queue), ["Extra A", "List 4"])
    }

    func testRemovingFromUpNext() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 0)
        queue.addToUpNext(extraA)
        queue.addToUpNext(extraB)
        queue.removeFromUpNext(trackID: extraA.id)
        XCTAssertEqual(queue.upNext.map(\.id), [extraB.id])
        queue.clearUpNext()
        XCTAssertTrue(queue.upNext.isEmpty)
    }

    func testDeletingTracksFromLibraryRemovesThemFromUpNext() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 0)
        queue.addToUpNext(list[3])
        queue.addToUpNext(extraA)
        XCTAssertFalse(queue.removeTracks(withIDs: [list[3].id]))
        XCTAssertEqual(queue.upNext.map(\.id), [extraA.id])
    }

    func testDeletingThePlayingUpNextTrackReportsIt() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 1)
        queue.addToUpNext(extraA)
        _ = queue.advance(shuffleEnabled: false, repeatMode: .off)
        XCTAssertTrue(queue.removeTracks(withIDs: [extraA.id]))
        XCTAssertEqual(queue.currentTrack?.id, list[1].id)
    }

    func testReorderingTheListWhileUpNextPlaysKeepsTheListCursor() {
        var queue = PlaybackQueue()
        queue.setTracks(list, startingAt: 1)
        queue.addToUpNext(extraA)
        _ = queue.advance(shuffleEnabled: false, repeatMode: .off)
        queue.moveItems(from: IndexSet(integer: 1), to: 4, keeping: queue.currentTrack)
        XCTAssertEqual(queue.tracks[queue.currentIndex!].id, list[1].id)
        XCTAssertEqual(queue.currentTrack?.id, extraA.id)
    }
}
