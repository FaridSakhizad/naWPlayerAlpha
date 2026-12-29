import XCTest
@testable import naWPlayer

final class PlaylistCleanupTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaylistCleanupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func makePlaylist(_ store: LibraryStore, _ tracks: [AudioTrack], ids: [UUID]) -> Playlist {
        store.addTracks(tracks)
        return store.createPlaylist(named: "Test", trackIDs: ids)!
    }

    @MainActor
    private func current(_ store: LibraryStore, _ playlist: Playlist) -> [UUID] {
        store.playlists.first { $0.id == playlist.id }!.trackIDs
    }

    @MainActor
    func testRemoveDuplicatesKeepsFirstOccurrence() {
        let store = LibraryStore(directory: directory)
        let a = AudioTrack(title: "A", storageLocation: .sandbox(fileName: "a.mp3"))
        let b = AudioTrack(title: "B", storageLocation: .sandbox(fileName: "b.mp3"))
        let playlist = makePlaylist(store, [a, b], ids: [a.id, b.id, a.id, a.id])

        let removed = PlaylistViewModel(store: store).removeDuplicates(from: playlist)
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(current(store, playlist), [a.id, b.id])
    }

    @MainActor
    func testSameFileImportedTwiceCountsAsDuplicate() {
        let store = LibraryStore(directory: directory)
        let first = AudioTrack(title: "Song", storageLocation: .sandbox(fileName: "1.mp3"), sourceFingerprint: "song.mp3|100")
        let second = AudioTrack(title: "Song", storageLocation: .sandbox(fileName: "2.mp3"), sourceFingerprint: "song.mp3|100")
        let playlist = makePlaylist(store, [first, second], ids: [first.id, second.id])

        XCTAssertEqual(PlaylistViewModel(store: store).removeDuplicates(from: playlist), 1)
        XCTAssertEqual(current(store, playlist), [first.id])
    }

    @MainActor
    func testReverseOrder() {
        let store = LibraryStore(directory: directory)
        let tracks = (0..<3).map { AudioTrack(title: "\($0)", storageLocation: .sandbox(fileName: "\($0).mp3")) }
        let playlist = makePlaylist(store, tracks, ids: tracks.map(\.id))

        PlaylistViewModel(store: store).reverseOrder(of: playlist)
        XCTAssertEqual(current(store, playlist), tracks.map(\.id).reversed())
    }

    @MainActor
    func testShuffleKeepsTheSameEntries() {
        let store = LibraryStore(directory: directory)
        let tracks = (0..<10).map { AudioTrack(title: "\($0)", storageLocation: .sandbox(fileName: "\($0).mp3")) }
        let playlist = makePlaylist(store, tracks, ids: tracks.map(\.id))

        PlaylistViewModel(store: store).shuffleOrder(of: playlist)
        XCTAssertEqual(Set(current(store, playlist)), Set(tracks.map(\.id)))
        XCTAssertEqual(current(store, playlist).count, 10)
    }

    func testScannerFindsMissingSandboxFilesOnly() throws {
        let tracksDirectory = directory.appendingPathComponent("ImportedTracks", isDirectory: true)
        try FileManager.default.createDirectory(at: tracksDirectory, withIntermediateDirectories: true)
        try Data([0]).write(to: tracksDirectory.appendingPathComponent("present.mp3"))

        let present = AudioTrack(title: "Present", storageLocation: .sandbox(fileName: "present.mp3"))
        let gone = AudioTrack(title: "Gone", storageLocation: .sandbox(fileName: "gone.mp3"))
        let brokenLink = AudioTrack(title: "Broken", storageLocation: .externalBookmark(bookmarkData: Data([1, 2, 3]), displayName: "x.mp3"))
        let unknownFolder = AudioTrack(title: "Orphan", storageLocation: .folderItem(folderID: UUID(), relativePath: "x.mp3"))

        let missing = MissingFileScanner.scan(
            [present, gone, brokenLink, unknownFolder],
            folders: [],
            tracksDirectory: tracksDirectory
        )
        XCTAssertEqual(missing, [gone.id, brokenLink.id, unknownFolder.id])
    }
}
