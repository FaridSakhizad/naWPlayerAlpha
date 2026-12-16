import Foundation

enum TrackStorageLocation: Codable, Equatable, Hashable {
    case sandbox(fileName: String)
    case externalBookmark(bookmarkData: Data, displayName: String)
    /// A file inside a linked folder (`LibraryFolder`). Added in library schema v2.
    case folderItem(folderID: UUID, relativePath: String)

    var displayName: String {
        switch self {
        case .sandbox(let fileName):
            fileName
        case .externalBookmark(_, let displayName):
            displayName
        case .folderItem(_, let relativePath):
            relativePath.split(separator: "/").last.map(String.init) ?? relativePath
        }
    }
}

struct AudioTrack: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var storageLocation: TrackStorageLocation
    var artworkFileName: String?
    var dateAdded: Date
    /// Identity of the source file at import time ("name|size"), used to skip files
    /// that are already in the library. Optional so libraries saved before it existed
    /// still decode (synthesized Codable uses decodeIfPresent for optionals).
    var sourceFingerprint: String?
    /// True while tags, duration and artwork haven't been read yet: a fast link-mode
    /// import adds the track with its file name first, and `MetadataEnricher` fills
    /// the rest in once the file is on the device. Optional so older libraries decode.
    var metadataPending: Bool?

    var isMetadataPending: Bool { metadataPending == true }

    init(
        id: UUID = UUID(),
        title: String,
        artist: String = "Unknown Artist",
        album: String = "Unknown Album",
        duration: TimeInterval = 0,
        storageLocation: TrackStorageLocation,
        artworkFileName: String? = nil,
        dateAdded: Date = .now,
        sourceFingerprint: String? = nil,
        metadataPending: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist.isEmpty ? "Unknown Artist" : artist
        self.album = album.isEmpty ? "Unknown Album" : album
        self.duration = duration
        self.storageLocation = storageLocation
        self.artworkFileName = artworkFileName
        self.dateAdded = dateAdded
        self.sourceFingerprint = sourceFingerprint
        self.metadataPending = metadataPending
    }
}

enum TrackSort: String, CaseIterable, Identifiable {
    case custom = "Custom Order"
    case title = "Title"
    case artist = "Artist"
    case album = "Album"
    case dateAdded = "Date Added"

    var id: String { rawValue }
}
