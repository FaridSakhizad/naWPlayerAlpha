import XCTest
@testable import naWPlayer

// Test methods touching LibraryStore are @MainActor; setUp/tearDown stay
// nonisolated like XCTestCase's own declarations.
final class LibraryStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var libraryURL: URL { directory.appendingPathComponent("library.json") }

    /// A library as the v1 app wrote it: no `folders`, no `sourceFingerprint`.
    /// Dates use JSONEncoder's default (seconds since 2001), data is base64.
    private let v1JSON = """
    {
      "schemaVersion": 1,
      "tracks": [
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "title": "Copied",
          "artist": "Artist",
          "album": "Album",
          "duration": 200,
          "storageLocation": { "sandbox": { "fileName": "a.mp3" } },
          "dateAdded": 700000000
        },
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "title": "Linked",
          "artist": "Artist",
          "album": "Album",
          "duration": 180,
          "storageLocation": { "externalBookmark": { "bookmarkData": "AAEC", "displayName": "b.flac" } },
          "artworkFileName": "22222222-2222-2222-2222-222222222222.artwork",
          "dateAdded": 700000100
        }
      ],
      "playlists": [
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "name": "Favourites",
          "trackIDs": ["22222222-2222-2222-2222-222222222222"],
          "dateCreated": 700000200
        }
      ]
    }
    """

    private func writeV1Library() throws {
        try Data(v1JSON.utf8).write(to: libraryURL)
    }

    private func savedJSON() throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: libraryURL))
        return try XCTUnwrap(object as? [String: Any])
    }

    // MARK: - Migration

    @MainActor
    func testLoadsV1Library() throws {
        try writeV1Library()
        let store = LibraryStore(directory: directory)

        XCTAssertEqual(store.tracks.map(\.title), ["Copied", "Linked"])
        XCTAssertEqual(store.playlists.first?.name, "Favourites")
        XCTAssertEqual(store.folders, [])
        XCTAssertNil(store.tracks[0].sourceFingerprint)
        XCTAssertEqual(store.tracks[0].storageLocation, .sandbox(fileName: "a.mp3"))
        XCTAssertEqual(
            store.tracks[1].storageLocation,
            .externalBookmark(bookmarkData: Data([0, 1, 2]), displayName: "b.flac")
        )
    }

    @MainActor
    func testSavingAV1LibraryWritesV2AndReloads() throws {
        try writeV1Library()
        let store = LibraryStore(directory: directory)
        store.save()

        let json = try savedJSON()
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertNotNil(json["folders"])

        let reloaded = LibraryStore(directory: directory)
        XCTAssertEqual(reloaded.tracks, store.tracks)
        XCTAssertEqual(reloaded.playlists, store.playlists)
    }

    @MainActor
    func testRecoversFromBackupWhenLibraryFileIsCorrupt() throws {
        try writeV1Library()
        let store = LibraryStore(directory: directory)
        store.save() // the previous file becomes the backup
        try Data("{ not json".utf8).write(to: libraryURL)

        let recovered = LibraryStore(directory: directory)
        XCTAssertEqual(recovered.tracks.map(\.title), ["Copied", "Linked"])
    }

    // MARK: - Linked folders (v2)

    @MainActor
    func testFolderItemTracksRoundTrip() throws {
        let musicFolder = directory.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicFolder, withIntermediateDirectories: true)

        let store = LibraryStore(directory: directory)
        let folder = try store.registerFolder(at: musicFolder)
        let track = AudioTrack(
            title: "Song",
            storageLocation: .folderItem(folderID: folder.id, relativePath: "Song.mp3"),
            sourceFingerprint: "song.mp3|1234"
        )
        store.addTracks([track])

        let reloaded = LibraryStore(directory: directory)
        XCTAssertEqual(reloaded.folders.map(\.id), [folder.id])
        XCTAssertEqual(reloaded.tracks.first?.storageLocation, track.storageLocation)
        XCTAssertEqual(reloaded.tracks.first?.sourceFingerprint, "song.mp3|1234")
        XCTAssertEqual(reloaded.tracks.first?.storageLocation.displayName, "Song.mp3")
    }

    @MainActor
    func testRegisteringTheSameFolderTwiceReusesIt() throws {
        let musicFolder = directory.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicFolder, withIntermediateDirectories: true)

        let store = LibraryStore(directory: directory)
        let first = try store.registerFolder(at: musicFolder)
        let second = try store.registerFolder(at: musicFolder)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.folders.count, 1)
    }

    @MainActor
    func testDeletingTheLastTrackOfAFolderRemovesTheFolder() throws {
        let musicFolder = directory.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicFolder, withIntermediateDirectories: true)

        let store = LibraryStore(directory: directory)
        let folder = try store.registerFolder(at: musicFolder)
        let tracks = ["One.mp3", "Two.mp3"].map {
            AudioTrack(title: $0, storageLocation: .folderItem(folderID: folder.id, relativePath: $0))
        }
        store.addTracks(tracks)

        store.deleteTracks(at: IndexSet(integer: 0), from: store.tracks)
        XCTAssertEqual(store.folders.count, 1, "a folder with tracks left stays")

        store.deleteTracks(at: IndexSet(integer: 0), from: store.tracks)
        XCTAssertEqual(store.folders, [], "a folder without tracks is dropped")
    }

    @MainActor
    func testUpdateStorageLocationKeepsMetadataEdits() {
        let store = LibraryStore(directory: directory)
        var track = AudioTrack(title: "Original", storageLocation: .externalBookmark(bookmarkData: Data([1]), displayName: "x.mp3"))
        store.addTracks([track])

        track.title = "Edited"
        store.updateTrack(track)
        store.updateStorageLocation(.externalBookmark(bookmarkData: Data([2]), displayName: "x.mp3"), forTrackID: track.id)

        XCTAssertEqual(store.tracks.first?.title, "Edited")
        XCTAssertEqual(store.tracks.first?.storageLocation, .externalBookmark(bookmarkData: Data([2]), displayName: "x.mp3"))
    }

    // MARK: - Fast import enrichment

    @MainActor
    func testApplyMetadataFillsPendingTrack() {
        let store = LibraryStore(directory: directory)
        let track = AudioTrack(
            title: "01 song",
            duration: 0,
            storageLocation: .sandbox(fileName: "a.mp3"),
            metadataPending: true
        )
        store.addTracks([track])

        store.applyMetadata([TrackMetadataUpdate(
            trackID: track.id,
            title: "Song",
            artist: "Band",
            album: "",
            duration: 215,
            sourceFingerprint: "01 song.mp3|42"
        )])

        let updated = store.tracks[0]
        XCTAssertEqual(updated.title, "Song")
        XCTAssertEqual(updated.artist, "Band")
        XCTAssertEqual(updated.album, "Unknown Album", "empty tags keep the current value")
        XCTAssertEqual(updated.duration, 215)
        XCTAssertEqual(updated.sourceFingerprint, "01 song.mp3|42")
        XCTAssertFalse(updated.isMetadataPending)
    }

    @MainActor
    func testApplyingAnEmptyUpdateOnlyClearsPending() {
        let store = LibraryStore(directory: directory)
        let track = AudioTrack(title: "file name", storageLocation: .sandbox(fileName: "a.mp3"), metadataPending: true)
        store.addTracks([track])

        store.applyMetadata([TrackMetadataUpdate(trackID: track.id)])
        XCTAssertEqual(store.tracks[0].title, "file name")
        XCTAssertFalse(store.tracks[0].isMetadataPending)
    }

    @MainActor
    func testPendingFlagSurvivesReload() {
        let store = LibraryStore(directory: directory)
        store.addTracks([AudioTrack(title: "x", storageLocation: .sandbox(fileName: "x.mp3"), metadataPending: true)])
        XCTAssertTrue(LibraryStore(directory: directory).tracks[0].isMetadataPending)
    }
}
