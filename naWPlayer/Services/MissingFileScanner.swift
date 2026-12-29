import Foundation

/// Finds library tracks whose files are gone: deleted, moved out of reach, or whose
/// link no longer resolves. A file that is only in iCloud (not downloaded) is NOT
/// missing — it plays after a download.
enum MissingFileScanner {
    /// Checks the given tracks off the main thread (bookmark resolution and file
    /// checks for hundreds of tracks take a noticeable moment).
    @MainActor
    static func missingTrackIDs(among tracks: [AudioTrack], store: LibraryStore) async -> Set<UUID> {
        let folders = store.folders
        let tracksDirectory = store.tracksDirectory
        return await Task.detached(priority: .userInitiated) {
            scan(tracks, folders: folders, tracksDirectory: tracksDirectory)
        }.value
    }

    static func scan(_ tracks: [AudioTrack], folders: [LibraryFolder], tracksDirectory: URL) -> Set<UUID> {
        var missing = Set<UUID>()
        var resolvedFolders: [UUID: URL] = [:]
        var unresolvableFolders = Set<UUID>()

        for track in tracks {
            switch track.storageLocation {
            case .sandbox(let fileName):
                let url = tracksDirectory.appendingPathComponent(fileName)
                if !FileManager.default.fileExists(atPath: url.path) {
                    missing.insert(track.id)
                }

            case .externalBookmark(let bookmarkData, _):
                guard let url = resolve(bookmarkData), isAvailable(url, scope: url) else {
                    missing.insert(track.id)
                    continue
                }

            case .folderItem(let folderID, let relativePath):
                var folderURL = resolvedFolders[folderID]
                if folderURL == nil, !unresolvableFolders.contains(folderID) {
                    folderURL = folders.first { $0.id == folderID }.flatMap { resolve($0.bookmarkData) }
                    if let folderURL {
                        resolvedFolders[folderID] = folderURL
                    } else {
                        unresolvableFolders.insert(folderID)
                    }
                }
                guard
                    let folderURL,
                    isAvailable(folderURL.appendingPathComponent(relativePath), scope: folderURL)
                else {
                    missing.insert(track.id)
                    continue
                }
            }
        }
        return missing
    }

    private static func resolve(_ bookmarkData: Data) -> URL? {
        var isStale = false
        return try? URL(resolvingBookmarkData: bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    private static func isAvailable(_ fileURL: URL, scope: URL) -> Bool {
        let didAccess = scope.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                scope.stopAccessingSecurityScopedResource()
            }
        }
        if CloudFile.needsDownload(fileURL) {
            return true
        }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }
}
