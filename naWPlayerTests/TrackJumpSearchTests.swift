import XCTest
@testable import naWPlayer

final class TrackJumpSearchTests: XCTestCase {
    private func track(_ title: String, artist: String = "Artist") -> AudioTrack {
        AudioTrack(title: title, artist: artist, storageLocation: .sandbox(fileName: "\(title).mp3"))
    }

    private func titles(_ tracks: [AudioTrack], _ query: String) -> [String] {
        TrackJumpSearch.Index(tracks: tracks).matches(query).map(\.title)
    }

    func testEmptyQueryKeepsWholeListInOrder() {
        let tracks = [track("B"), track("A"), track("C")]
        XCTAssertEqual(titles(tracks, "   "), ["B", "A", "C"])
    }

    func testMatchesSubstringIgnoringCase() {
        let tracks = [track("Smells Like Teen Spirit"), track("Come As You Are"), track("Lithium")]
        XCTAssertEqual(titles(tracks, "teen"), ["Smells Like Teen Spirit"])
        XCTAssertEqual(titles(tracks, "LITH"), ["Lithium"])
    }

    func testAllWordsInAnyOrder() {
        let tracks = [track("Группа крови"), track("Звезда по имени Солнце"), track("Кровь за кровь")]
        XCTAssertEqual(titles(tracks, "крови групп"), ["Группа крови"])
        XCTAssertEqual(titles(tracks, "кров"), ["Группа крови", "Кровь за кровь"])
    }

    func testIgnoresDiacriticsAndYo() {
        let tracks = [track("Ёлочка"), track("Café del Mar")]
        XCTAssertEqual(titles(tracks, "елоч"), ["Ёлочка"])
        XCTAssertEqual(titles(tracks, "cafe"), ["Café del Mar"])
    }

    func testSearchesArtistToo() {
        let tracks = [track("Enjoy the Silence", artist: "Depeche Mode"), track("Lithium", artist: "Nirvana")]
        XCTAssertEqual(titles(tracks, "nirvana"), ["Lithium"])
        XCTAssertEqual(titles(tracks, "depeche silence"), ["Enjoy the Silence"])
    }

    func testDoesNotSearchAlbum() {
        let tracks = [AudioTrack(title: "Song", artist: "Band", album: "Nevermind", storageLocation: .sandbox(fileName: "s.mp3"))]
        XCTAssertEqual(titles(tracks, "nevermind"), [])
    }
}
