import Foundation

/// Tags read for a track after a fast import (see `MetadataEnricher`). Nil or empty
/// fields leave the track's current value.
struct TrackMetadataUpdate: Sendable {
    let trackID: UUID
    var title: String?
    var artist: String?
    var album: String?
    var duration: TimeInterval?
    var artworkFileName: String?
    var sourceFingerprint: String?
}

/// On-disk library format.
/// - v1: tracks, playlists.
/// - v2: + `folders` (linked folders) and `TrackStorageLocation.folderItem`.
private struct LibrarySnapshot: Codable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var tracks: [AudioTrack]
    var playlists: [Playlist]
    var folders: [LibraryFolder]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case tracks
        case playlists
        case folders
    }

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        tracks: [AudioTrack],
        playlists: [Playlist],
        folders: [LibraryFolder]
    ) {
        self.schemaVersion = schemaVersion
        self.tracks = tracks
        self.playlists = playlists
        self.folders = folders
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        tracks = try container.decode([AudioTrack].self, forKey: .tracks)
        playlists = try container.decode([Playlist].self, forKey: .playlists)
        // Absent in v1 files.
        folders = try container.decodeIfPresent([LibraryFolder].self, forKey: .folders) ?? []
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [AudioTrack] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var folders: [LibraryFolder] = []

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let fileManager = FileManager.default
    private let rootDirectory: URL?

    /// - Parameter directory: where the library lives. Nil (the app) means the app's
    ///   Documents folder; tests pass a temporary directory.
    init(directory: URL? = nil) {
        rootDirectory = directory
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        load()
    }

    var documentsURL: URL {
        rootDirectory ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var tracksDirectory: URL {
        documentsURL.appendingPathComponent("ImportedTracks", isDirectory: true)
    }

    var artworkDirectory: URL {
        documentsURL.appendingPathComponent("Artwork", isDirectory: true)
    }

    private var librarySnapshotURL: URL {
        documentsURL.appendingPathComponent("library.json")
    }

    private var libraryBackupSnapshotURL: URL {
        documentsURL.appendingPathComponent("library.backup.json")
    }

    private var legacyTracksURL: URL {
        documentsURL.appendingPathComponent("tracks.json")
    }

    private var legacyPlaylistsURL: URL {
        documentsURL.appendingPathComponent("playlists.json")
    }

    func artworkURL(for track: AudioTrack) -> URL? {
        guard let artworkFileName = track.artworkFileName else { return nil }
        return artworkDirectory.appendingPathComponent(artworkFileName)
    }

    func addTracks(_ newTracks: [AudioTrack]) {
        tracks.append(contentsOf: newTracks)
        save()
    }

    func updateTrack(_ updatedTrack: AudioTrack) {
        guard let index = tracks.firstIndex(where: { $0.id == updatedTrack.id }) else { return }
        tracks[index] = updatedTrack
        save()
    }

    func deleteTracks(at offsets: IndexSet, from sortedTracks: [AudioTrack]) {
        let deletedTracks = offsets.compactMap { sortedTracks.indices.contains($0) ? sortedTracks[$0] : nil }
        let ids = Set(deletedTracks.map(\.id))
        tracks.removeAll { ids.contains($0.id) }
        playlists = playlists.map { playlist in
            var copy = playlist
            copy.trackIDs.removeAll { ids.contains($0) }
            return copy
        }
        removeFiles(for: deletedTracks)
        pruneUnusedFolders()
        save()
    }

    /// Replaces only the storage location (e.g. a refreshed bookmark), leaving any
    /// metadata edits made meanwhile untouched.
    func updateStorageLocation(_ location: TrackStorageLocation, forTrackID trackID: UUID) {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        guard tracks[index].storageLocation != location else { return }
        tracks[index].storageLocation = location
        save()
    }

    /// Applies tags read in the background and clears `metadataPending`, with one save.
    func applyMetadata(_ updates: [TrackMetadataUpdate]) {
        var changed = false
        for update in updates {
            guard let index = tracks.firstIndex(where: { $0.id == update.trackID }) else { continue }
            var track = tracks[index]
            if let title = update.title, !title.isEmpty { track.title = title }
            if let artist = update.artist, !artist.isEmpty { track.artist = artist }
            if let album = update.album, !album.isEmpty { track.album = album }
            if let duration = update.duration, duration > 0 { track.duration = duration }
            if let artworkFileName = update.artworkFileName { track.artworkFileName = artworkFileName }
            if track.sourceFingerprint == nil { track.sourceFingerprint = update.sourceFingerprint }
            track.metadataPending = nil
            tracks[index] = track
            changed = true
        }
        if changed {
            save()
        }
    }

    // MARK: - Linked folders

    func folder(withID id: UUID) -> LibraryFolder? {
        folders.first { $0.id == id }
    }

    /// Records a linked folder, or refreshes the bookmark of one picked before.
    /// The caller must hold security-scoped access to `url`.
    func registerFolder(at url: URL) throws -> LibraryFolder {
        let bookmarkData = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let path = url.standardizedFileURL.path

        if let index = folders.firstIndex(where: { $0.lastKnownPath == path }) {
            folders[index].bookmarkData = bookmarkData
            folders[index].displayName = url.lastPathComponent
            save()
            return folders[index]
        }

        let folder = LibraryFolder(bookmarkData: bookmarkData, displayName: url.lastPathComponent, lastKnownPath: path)
        folders.append(folder)
        save()
        return folder
    }

    func updateFolderBookmark(_ bookmarkData: Data, path: String, forFolderID id: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].bookmarkData = bookmarkData
        folders[index].lastKnownPath = path
        save()
    }

    /// Drops linked folders no track refers to any more.
    private func pruneUnusedFolders() {
        let usedFolderIDs = Set(tracks.compactMap { track -> UUID? in
            if case .folderItem(let folderID, _) = track.storageLocation {
                return folderID
            }
            return nil
        })
        folders.removeAll { !usedFolderIDs.contains($0.id) }
    }

    func reorderTracks(to orderedTracks: [AudioTrack]) {
        let orderedIDs = Set(orderedTracks.map(\.id))
        let remainingTracks = tracks.filter { !orderedIDs.contains($0.id) }
        tracks = orderedTracks + remainingTracks
        save()
    }

    @discardableResult
    func createPlaylist(named name: String, trackIDs: [UUID] = []) -> Playlist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let playlist = Playlist(name: trimmed, trackIDs: trackIDs)
        playlists.append(playlist)
        save()
        return playlist
    }

    func renamePlaylist(_ playlist: Playlist, to name: String) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func deletePlaylists(at offsets: IndexSet) {
        playlists.remove(atOffsets: offsets)
        save()
    }

    func movePlaylists(from source: IndexSet, to destination: Int) {
        playlists.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func setTrackIDs(_ trackIDs: [UUID], for playlist: Playlist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].trackIDs = trackIDs
        save()
    }

    func addTrackIDs(_ trackIDs: [UUID], toPlaylistID playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].trackIDs.append(contentsOf: trackIDs)
        save()
    }

    func clearLibrary() {
        tracks.removeAll()
        playlists.removeAll()
        folders.removeAll()
        try? fileManager.removeItem(at: tracksDirectory)
        try? fileManager.removeItem(at: artworkDirectory)
        save()
    }

    func ensureDirectories() throws {
        try fileManager.createDirectory(at: tracksDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
    }

    func save() {
        do {
            try ensureDirectories()
            let snapshot = LibrarySnapshot(tracks: tracks, playlists: playlists, folders: folders)
            try backupCurrentSnapshotIfNeeded()
            try encoder.encode(snapshot).write(to: librarySnapshotURL, options: .atomic)
        } catch {
            print("Library save failed: \(error)")
        }
    }

    private func load() {
        do {
            try ensureDirectories()
            if fileManager.fileExists(atPath: librarySnapshotURL.path) {
                try loadSnapshot(from: librarySnapshotURL)
            } else {
                try loadLegacyFiles()
                save()
            }
        } catch {
            recoverAfterLoadFailure(error)
        }
        repairTagEncodings()
    }

    /// Tracks imported before `TagTextRepair` existed may hold mojibake or stray spaces.
    /// Idempotent (repaired text no longer looks like mojibake), and only saves when
    /// something changed, so it's cheap to run on every launch.
    private func repairTagEncodings() {
        var changed = false
        for index in tracks.indices {
            let track = tracks[index]
            let repaired = TagTextRepair.repair(title: track.title, artist: track.artist, album: track.album)
            // A field that was only spaces keeps its old value: there's no file name here
            // to fall back to, and an empty title would be worse.
            let title = repaired.title.isEmpty ? track.title : repaired.title
            let artist = repaired.artist.isEmpty ? track.artist : repaired.artist
            let album = repaired.album.isEmpty ? track.album : repaired.album
            if title != track.title || artist != track.artist || album != track.album {
                tracks[index].title = title
                tracks[index].artist = artist
                tracks[index].album = album
                changed = true
            }
        }
        if changed {
            save()
        }
    }

    private func loadSnapshot(from url: URL) throws {
        let snapshot = try decoder.decode(LibrarySnapshot.self, from: Data(contentsOf: url))
        switch snapshot.schemaVersion {
        case 1:
            // v1 → v2: no linked folders existed yet. The file is rewritten as v2 on
            // the next save.
            tracks = snapshot.tracks
            playlists = snapshot.playlists
            folders = []
        default:
            // Current version (or newer: load what we understand).
            tracks = snapshot.tracks
            playlists = snapshot.playlists
            folders = snapshot.folders
        }
    }

    private func backupCurrentSnapshotIfNeeded() throws {
        guard fileManager.fileExists(atPath: librarySnapshotURL.path) else { return }
        if fileManager.fileExists(atPath: libraryBackupSnapshotURL.path) {
            try fileManager.removeItem(at: libraryBackupSnapshotURL)
        }
        try fileManager.copyItem(at: librarySnapshotURL, to: libraryBackupSnapshotURL)
    }

    private func recoverAfterLoadFailure(_ error: Error) {
        print("Library load failed: \(error)")

        do {
            if fileManager.fileExists(atPath: libraryBackupSnapshotURL.path) {
                try loadSnapshot(from: libraryBackupSnapshotURL)
                try restoreBackupSnapshot()
                print("Library recovered from backup snapshot.")
                return
            }

            try loadLegacyFiles()
            save()
            print("Library recovered from legacy files.")
        } catch {
            tracks = []
            playlists = []
            print("Library recovery failed: \(error)")
        }
    }

    private func restoreBackupSnapshot() throws {
        if fileManager.fileExists(atPath: librarySnapshotURL.path) {
            try fileManager.removeItem(at: librarySnapshotURL)
        }
        try fileManager.copyItem(at: libraryBackupSnapshotURL, to: librarySnapshotURL)
    }

    private func loadLegacyFiles() throws {
        if fileManager.fileExists(atPath: legacyTracksURL.path) {
            tracks = try decoder.decode([AudioTrack].self, from: Data(contentsOf: legacyTracksURL))
        }
        if fileManager.fileExists(atPath: legacyPlaylistsURL.path) {
            playlists = try decoder.decode([Playlist].self, from: Data(contentsOf: legacyPlaylistsURL))
        }
    }

    private func removeFiles(for tracks: [AudioTrack]) {
        for track in tracks {
            if case .sandbox(let fileName) = track.storageLocation {
                try? fileManager.removeItem(at: tracksDirectory.appendingPathComponent(fileName))
            }
            if let artworkURL = artworkURL(for: track) {
                try? fileManager.removeItem(at: artworkURL)
            }
        }
    }
}
