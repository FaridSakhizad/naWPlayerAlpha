import Foundation

struct TrackFileAccess {
    let url: URL
    private let stopAccessing: (() -> Void)?

    init(url: URL, stopAccessing: (() -> Void)? = nil) {
        self.url = url
        self.stopAccessing = stopAccessing
    }

    func stop() {
        stopAccessing?()
    }
}

/// Turns a track's storage location into a readable file URL.
///
/// Linked files (single bookmarks and linked folders) get security-scoped access that
/// the caller ends with `TrackFileAccess.stop()`. Stale bookmarks still resolve; they
/// are re-created and saved so they keep working.
@MainActor
struct TrackFileResolver {
    let store: LibraryStore

    func accessFile(for track: AudioTrack) throws -> TrackFileAccess {
        switch track.storageLocation {
        case .sandbox(let fileName):
            let url = store.tracksDirectory.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw PlaybackError.missingFile
            }
            return TrackFileAccess(url: url)

        case .externalBookmark, .folderItem:
            let scoped = try resolveScopedURL(for: track)
            let didAccess = scoped.scopeURL.startAccessingSecurityScopedResource()
            let stop = {
                if didAccess {
                    scoped.scopeURL.stopAccessingSecurityScopedResource()
                }
            }
            refreshBookmarkIfNeeded(scoped, for: track)

            // Checked before existence: on older iOS an evicted iCloud file is replaced
            // by a hidden placeholder, so the original path doesn't exist.
            guard !CloudFile.needsDownload(scoped.fileURL) else {
                stop()
                throw PlaybackError.needsDownload
            }
            guard FileManager.default.fileExists(atPath: scoped.fileURL.path) else {
                stop()
                throw PlaybackError.linkedFileUnavailable
            }
            return TrackFileAccess(url: scoped.fileURL, stopAccessing: stop)
        }
    }

    /// Downloads a linked iCloud file that isn't on the device. Waits up to five minutes.
    func downloadIfNeeded(for track: AudioTrack) async throws {
        if case .sandbox = track.storageLocation { return }
        let scoped = try resolveScopedURL(for: track)
        let didAccess = scoped.scopeURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                scoped.scopeURL.stopAccessingSecurityScopedResource()
            }
        }
        try await CloudFile.ensureDownloaded(scoped.fileURL, timeout: 300)
    }

    /// Where a linked track's file is and which URL's security scope grants access to
    /// it, without checking that it exists. Nil for tracks copied into the app.
    func locateLinkedFile(for track: AudioTrack) throws -> (scopeURL: URL, fileURL: URL)? {
        if case .sandbox = track.storageLocation { return nil }
        let scoped = try resolveScopedURL(for: track)
        refreshBookmarkIfNeeded(scoped, for: track)
        return (scoped.scopeURL, scoped.fileURL)
    }

    // MARK: - Bookmarks

    private struct ScopedURL {
        /// The URL whose security scope grants access: the file itself, or its folder.
        let scopeURL: URL
        let fileURL: URL
        let isStale: Bool
    }

    private func resolveScopedURL(for track: AudioTrack) throws -> ScopedURL {
        switch track.storageLocation {
        case .sandbox(let fileName):
            let url = store.tracksDirectory.appendingPathComponent(fileName)
            return ScopedURL(scopeURL: url, fileURL: url, isStale: false)

        case .externalBookmark(let bookmarkData, _):
            let (url, isStale) = try resolveBookmark(bookmarkData)
            return ScopedURL(scopeURL: url, fileURL: url, isStale: isStale)

        case .folderItem(let folderID, let relativePath):
            guard let folder = store.folder(withID: folderID) else {
                throw PlaybackError.linkedFileUnavailable
            }
            let (folderURL, isStale) = try resolveBookmark(folder.bookmarkData)
            return ScopedURL(
                scopeURL: folderURL,
                fileURL: folderURL.appendingPathComponent(relativePath),
                isStale: isStale
            )
        }
    }

    private func resolveBookmark(_ bookmarkData: Data) throws -> (URL, isStale: Bool) {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            return (url, isStale)
        } catch {
            throw PlaybackError.linkedFileUnavailable
        }
    }

    /// A stale bookmark (file or folder moved/renamed) resolves fine but must be
    /// re-created while we have access, or it may stop resolving later.
    private func refreshBookmarkIfNeeded(_ scoped: ScopedURL, for track: AudioTrack) {
        guard
            scoped.isStale,
            let freshData = try? scoped.scopeURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        else {
            return
        }

        switch track.storageLocation {
        case .sandbox:
            break
        case .externalBookmark:
            store.updateStorageLocation(
                .externalBookmark(bookmarkData: freshData, displayName: scoped.fileURL.lastPathComponent),
                forTrackID: track.id
            )
        case .folderItem(let folderID, _):
            store.updateFolderBookmark(freshData, path: scoped.scopeURL.standardizedFileURL.path, forFolderID: folderID)
        }
    }
}
