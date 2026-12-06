import Foundation

/// A folder the user linked in place. Tracks inside it are stored as
/// `TrackStorageLocation.folderItem` (folder + relative path), so a single
/// security-scoped bookmark covers every file in the folder.
struct LibraryFolder: Identifiable, Codable, Equatable {
    var id: UUID
    var bookmarkData: Data
    var displayName: String
    /// Path at the time the folder was linked; used to recognize the same folder
    /// when it is picked again (bookmark data differs between grants).
    var lastKnownPath: String

    init(id: UUID = UUID(), bookmarkData: Data, displayName: String, lastKnownPath: String) {
        self.id = id
        self.bookmarkData = bookmarkData
        self.displayName = displayName
        self.lastKnownPath = lastKnownPath
    }
}
