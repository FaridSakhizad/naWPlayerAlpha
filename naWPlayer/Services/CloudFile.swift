import Foundation

/// iCloud Drive helpers shared by import and playback.
/// Callers must already hold security-scoped access to the URL.
enum CloudFile {
    enum DownloadError: LocalizedError {
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .timedOut:
                "Couldn't download from iCloud in time."
            case .failed(let details):
                "Couldn't download from iCloud: \(details)"
            }
        }
    }

    /// Free space we never import into. Filling the phone to zero breaks other apps
    /// (and iOS itself), so imports stop while this much is still left.
    static let storageReserve: Int64 = 1_000_000_000

    /// True for an iCloud item whose data isn't on the device.
    /// `.downloaded` (a local but not-latest copy) counts as available.
    static func needsDownload(_ url: URL) -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        guard
            let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
            values.isUbiquitousItem == true
        else {
            return false
        }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// Starts a download if the item is cloud-only. Returns true if it was cloud-only.
    @discardableResult
    static func requestDownloadIfNeeded(_ url: URL) -> Bool {
        guard needsDownload(url) else { return false }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return true
    }

    /// Downloads the item if needed and waits for it, polling twice a second.
    /// Cancellable (throws `CancellationError`).
    static func ensureDownloaded(
        _ url: URL,
        timeout: TimeInterval,
        onWaiting: (() -> Void)? = nil,
        onFinished: (() -> Void)? = nil
    ) async throws {
        guard needsDownload(url) else { return }

        onWaiting?()
        defer { onFinished?() }

        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw DownloadError.failed(error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while needsDownload(url) {
            if let error = downloadError(for: url) {
                throw DownloadError.failed(error.localizedDescription)
            }
            if Date() > deadline {
                throw DownloadError.timedOut
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Removes the local copy of an iCloud item; the file stays in iCloud.
    static func evict(_ url: URL) {
        try? FileManager.default.evictUbiquitousItem(at: url)
    }

    /// Logical file size; known even for items that aren't downloaded.
    static func fileSize(of url: URL) -> Int64? {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileSizeKey]) else {
            return nil
        }
        let size = values.fileSize ?? values.totalFileSize
        return size.map(Int64.init)
    }

    /// Space available for user-initiated work on the volume holding `url`
    /// (includes purgeable space iOS can free up).
    static func availableCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static func downloadError(for url: URL) -> Error? {
        var url = url
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]))?.ubiquitousItemDownloadingError
    }
}
