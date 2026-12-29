import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Imports a single audio file. Stateless and not actor-isolated, so several files can
/// be processed concurrently off the main thread. The bulk job (concurrency, batching,
/// progress, de-duplication) lives in `ImportManager`.
struct DocumentImportService {
    enum ImportMode: String, CaseIterable, Identifiable {
        case copyIntoApp
        case linkInPlace

        var id: String { rawValue }

        var title: String {
            switch self {
            case .copyIntoApp:
                "Copy Into App"
            case .linkInPlace:
                "Link Files in Place"
            }
        }
    }

    enum ImportError: LocalizedError {
        case unsupportedFile
        case downloadTimedOut
        case downloadFailed(String)
        case unreadable(String)
        case insufficientStorage

        var errorDescription: String? {
            switch self {
            case .unsupportedFile:
                "Not a supported audio file, or the file is damaged."
            case .downloadTimedOut:
                "Couldn't download from iCloud in time."
            case .downloadFailed(let details):
                "Couldn't download from iCloud: \(details)"
            case .unreadable(let details):
                "Couldn't read the file: \(details)"
            case .insufficientStorage:
                "Not enough free space on this iPhone."
            }
        }

        /// Failures that may succeed on a second attempt (network / provider issues).
        var isRetryable: Bool {
            switch self {
            case .downloadTimedOut, .downloadFailed, .unreadable, .insufficientStorage:
                true
            case .unsupportedFile:
                false
            }
        }
    }

    /// Progress signals for the UI while a file waits for iCloud.
    enum Event: Sendable {
        case waitingForDownload
        case downloadFinished
    }

    struct Destination: Sendable {
        let tracksDirectory: URL
        let artworkDirectory: URL
    }

    /// Where a file from a linked folder will live in the library.
    struct FolderLink: Sendable {
        let folderID: UUID
        let relativePath: String
    }

    struct SkippedImport: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let reason: String
        let isRetryable: Bool

        var fileName: String { url.lastPathComponent }
    }

    static let supportedTypes: [UTType] = AudioCodecRegistry.shared.supportedFormats.map(\.defaultUTType)

    /// Seconds to wait for one iCloud file to download before giving up on it.
    static let downloadTimeout: TimeInterval = 180
    /// Longest side of stored artwork, in pixels (enough for the 180pt detail view @3x).
    static let artworkMaxPixelSize = 600

    // MARK: - Folder listing

    /// Audio files directly inside `folder` — subfolders are not entered — sorted the
    /// way the Files app sorts names. Reads metadata only; nothing is downloaded.
    /// The caller must hold security-scoped access to the folder.
    static func audioFiles(inFolder folder: URL) throws -> [URL] {
        var listing: [URL] = []
        var listingError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: folder,
            options: .immediatelyAvailableMetadataOnly,
            error: &coordinationError
        ) { readURL in
            do {
                listing = try FileManager.default.contentsOfDirectory(
                    at: readURL,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: []
                )
            } catch {
                listingError = error
            }
        }
        if let error = coordinationError ?? listingError {
            throw error
        }

        let placeholderSuffix = ".icloud"
        var seenNames = Set<String>()
        var files: [URL] = []
        for entry in listing {
            var name = entry.lastPathComponent
            if name.hasPrefix(".") {
                // On iOS 15/16 a file that isn't downloaded is listed as a hidden
                // placeholder ".Song.mp3.icloud"; other hidden files are ignored.
                guard name.hasSuffix(placeholderSuffix), name.count > placeholderSuffix.count + 1 else { continue }
                name = String(name.dropFirst().dropLast(placeholderSuffix.count))
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                continue
            }

            // Built from the picked folder URL (not the coordinator's) so the folder's
            // security scope covers it.
            let fileURL = folder.appendingPathComponent(name)
            guard AudioFileFormat.from(url: fileURL) != nil, seenNames.insert(name).inserted else { continue }
            files.append(fileURL)
        }

        return files.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    // MARK: - Single file

    /// Imports one file. Returns nil when `isDuplicate` reports the file is already in
    /// the library. Throws `ImportError` or `CancellationError`.
    ///
    /// - Parameter evictCloudCopy: the file was only in iCloud before this import
    ///   started. Its downloaded copy is evicted afterwards unless a linked track now
    ///   relies on it: copy mode doesn't take the space twice, and skipped files don't
    ///   take any.
    /// - Parameter scopeURL: the folder whose security scope grants access, for files
    ///   found by listing a picked folder. Nil for individually picked files.
    /// - Parameter folderLink: in link mode, store the track relative to this linked
    ///   folder instead of creating a bookmark per file.
    func importFile(
        at url: URL,
        mode: ImportMode,
        scopeURL: URL? = nil,
        folderLink: FolderLink? = nil,
        evictCloudCopy: Bool,
        destination: Destination,
        isDuplicate: @Sendable (String) async -> Bool,
        onEvent: @escaping @Sendable (Event) -> Void
    ) async throws -> AudioTrack? {
        let accessURL = scopeURL ?? url
        let canAccess = accessURL.startAccessingSecurityScopedResource()
        defer {
            if canAccess {
                accessURL.stopAccessingSecurityScopedResource()
            }
        }

        guard AudioFileFormat.from(url: url) != nil else {
            throw ImportError.unsupportedFile
        }

        try checkFreeSpace(for: url, mode: mode, destination: destination)

        do {
            try await CloudFile.ensureDownloaded(
                url,
                timeout: Self.downloadTimeout,
                onWaiting: { onEvent(.waitingForDownload) },
                onFinished: { onEvent(.downloadFinished) }
            )
        } catch CloudFile.DownloadError.timedOut {
            throw ImportError.downloadTimedOut
        } catch CloudFile.DownloadError.failed(let details) {
            throw ImportError.downloadFailed(details)
        }
        // Runs before the security-scope defer above (defers run in reverse order).
        var keepsDownloadedCopy = false
        defer {
            if evictCloudCopy, !keepsDownloadedCopy {
                CloudFile.evict(url)
            }
        }
        try Task.checkCancellation()

        let fingerprint = Self.fingerprint(for: url)
        if let fingerprint, await isDuplicate(fingerprint) {
            // A linked track already in the library may point at this very file.
            keepsDownloadedCopy = mode == .linkInPlace
            return nil
        }

        switch mode {
        case .copyIntoApp:
            return try await copyIntoApp(url: url, destination: destination, fingerprint: fingerprint)
        case .linkInPlace:
            // Linked files stay downloaded so they play offline.
            let track = try await linkInPlace(url: url, folderLink: folderLink, destination: destination, fingerprint: fingerprint)
            keepsDownloadedCopy = true
            return track
        }
    }

    private func copyIntoApp(url: URL, destination: Destination, fingerprint: String?) async throws -> AudioTrack {
        let fileID = UUID()
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let destinationName = "\(fileID.uuidString).\(ext)"
        let destinationURL = destination.tracksDirectory.appendingPathComponent(destinationName)

        do {
            try await Self.coordinatedRead(url) { readURL in
                let fileManager = FileManager.default
                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }
                try fileManager.copyItem(at: readURL, to: destinationURL)
            }
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }

        do {
            try Task.checkCancellation()
            do {
                try AudioCodecRegistry.shared.validateFile(at: destinationURL)
            } catch {
                throw ImportError.unsupportedFile
            }

            let metadata = await Self.readMetadata(from: destinationURL)
            let artworkFileName = Self.saveArtwork(metadata.artworkData, id: fileID, directory: destination.artworkDirectory)

            return AudioTrack(
                id: fileID,
                title: metadata.title.isEmpty ? url.deletingPathExtension().lastPathComponent : metadata.title,
                artist: metadata.artist,
                album: metadata.album,
                duration: metadata.duration,
                storageLocation: .sandbox(fileName: destinationName),
                artworkFileName: artworkFileName,
                sourceFingerprint: fingerprint
            )
        } catch {
            // Never leave a half-imported copy behind (cancelled or invalid).
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        }
    }

    private func linkInPlace(url: URL, folderLink: FolderLink?, destination: Destination, fingerprint: String?) async throws -> AudioTrack {
        do {
            try await Self.coordinatedRead(url) { readURL in
                try AudioCodecRegistry.shared.validateFile(at: readURL)
            }
        } catch {
            throw ImportError.unsupportedFile
        }
        try Task.checkCancellation()

        let fileID = UUID()
        let storageLocation: TrackStorageLocation
        if let folderLink {
            storageLocation = .folderItem(folderID: folderLink.folderID, relativePath: folderLink.relativePath)
        } else {
            do {
                let bookmarkData = try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                storageLocation = .externalBookmark(bookmarkData: bookmarkData, displayName: url.lastPathComponent)
            } catch {
                throw ImportError.unreadable(error.localizedDescription)
            }
        }

        let metadata = await Self.readMetadata(from: url)
        let artworkFileName = Self.saveArtwork(metadata.artworkData, id: fileID, directory: destination.artworkDirectory)

        return AudioTrack(
            id: fileID,
            title: metadata.title.isEmpty ? url.deletingPathExtension().lastPathComponent : metadata.title,
            artist: metadata.artist,
            album: metadata.album,
            duration: metadata.duration,
            storageLocation: storageLocation,
            artworkFileName: artworkFileName,
            sourceFingerprint: fingerprint
        )
    }

    // MARK: - Fast link (two-phase import)

    /// Phase 1 of a link-mode import: records where the file is, with its file name as
    /// the title, in milliseconds. Nothing is downloaded or read here; iCloud is asked
    /// to bring the file down in the background (the system keeps downloading even if
    /// the app is suspended), and `MetadataEnricher` reads tags once it arrives.
    /// Damaged files are found when played, not here.
    func linkQuickly(
        at url: URL,
        scopeURL: URL? = nil,
        folderLink: FolderLink? = nil,
        isDuplicate: @Sendable (String) async -> Bool
    ) async throws -> AudioTrack? {
        let accessURL = scopeURL ?? url
        let canAccess = accessURL.startAccessingSecurityScopedResource()
        defer {
            if canAccess {
                accessURL.stopAccessingSecurityScopedResource()
            }
        }

        guard AudioFileFormat.from(url: url) != nil else {
            throw ImportError.unsupportedFile
        }

        let fingerprint = Self.fingerprint(for: url)
        if let fingerprint, await isDuplicate(fingerprint) {
            return nil
        }

        let storageLocation: TrackStorageLocation
        if let folderLink {
            storageLocation = .folderItem(folderID: folderLink.folderID, relativePath: folderLink.relativePath)
        } else {
            do {
                let bookmarkData = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                storageLocation = .externalBookmark(bookmarkData: bookmarkData, displayName: url.lastPathComponent)
            } catch {
                throw ImportError.unreadable(error.localizedDescription)
            }
        }

        // Linked files are kept on the device for offline play (space was checked
        // before the import started).
        CloudFile.requestDownloadIfNeeded(url)

        return AudioTrack(
            title: url.deletingPathExtension().lastPathComponent,
            duration: 0,
            storageLocation: storageLocation,
            sourceFingerprint: fingerprint,
            metadataPending: true
        )
    }

    /// Phase 2: reads tags, duration and artwork of a file that is on the device.
    /// The caller has checked it's downloaded; `scopeURL` grants access.
    static func readTags(
        trackID: UUID,
        fileURL: URL,
        scopeURL: URL,
        artworkDirectory: URL
    ) async -> TrackMetadataUpdate {
        let canAccess = scopeURL.startAccessingSecurityScopedResource()
        defer {
            if canAccess {
                scopeURL.stopAccessingSecurityScopedResource()
            }
        }
        let metadata = await readMetadata(from: fileURL)
        return TrackMetadataUpdate(
            trackID: trackID,
            title: metadata.title,
            artist: metadata.artist,
            album: metadata.album,
            duration: metadata.duration,
            artworkFileName: saveArtwork(metadata.artworkData, id: trackID, directory: artworkDirectory),
            sourceFingerprint: fingerprint(for: fileURL)
        )
    }

    // MARK: - Storage

    /// Refuses a file that would eat into `CloudFile.storageReserve`: the copy in copy
    /// mode, plus the download if the file is still only in iCloud.
    private func checkFreeSpace(for url: URL, mode: ImportMode, destination: Destination) throws {
        guard let size = CloudFile.fileSize(of: url), size > 0 else { return }
        let downloadBytes = CloudFile.needsDownload(url) ? size : 0
        let copyBytes = mode == .copyIntoApp ? size : 0
        let needed = downloadBytes + copyBytes
        guard
            needed > 0,
            let available = CloudFile.availableCapacity(for: destination.tracksDirectory)
        else {
            return
        }
        if available - needed < CloudFile.storageReserve {
            throw ImportError.insufficientStorage
        }
    }

    // MARK: - File access

    /// Coordinated read: makes third-party file providers (and iCloud) materialize the
    /// file before we touch it. Runs on a GCD queue because `NSFileCoordinator` blocks.
    private static func coordinatedRead(_ url: URL, _ body: @escaping (URL) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let coordinator = NSFileCoordinator()
                var coordinationError: NSError?
                var bodyError: Error?
                coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readURL in
                    do {
                        try body(readURL)
                    } catch {
                        bodyError = error
                    }
                }
                if let error = coordinationError ?? bodyError {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Fingerprint, metadata, artwork

    /// "name|size" of the source file. Read after download, when the size is reliable.
    static func fingerprint(for url: URL) -> String? {
        var url = url
        url.removeAllCachedResourceValues()
        guard
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileSizeKey]),
            let size = values.fileSize ?? values.totalFileSize
        else {
            return nil
        }
        return "\(url.lastPathComponent.lowercased())|\(size)"
    }

    private static func readMetadata(from url: URL) async -> (title: String, artist: String, album: String, duration: TimeInterval, artworkData: Data?) {
        let asset = AVURLAsset(url: url)
        var duration: TimeInterval = 0
        if let loadedDuration = try? await asset.load(.duration) {
            duration = CMTimeGetSeconds(loadedDuration)
        }

        var title = ""
        var artist = ""
        var album = ""
        var artworkData: Data?
        if let metadata = try? await asset.load(.metadata) {
            for item in metadata {
                guard let key = item.commonKey?.rawValue else { continue }
                switch key {
                case AVMetadataKey.commonKeyTitle.rawValue:
                    title = (try? await item.load(.stringValue)) ?? title
                case AVMetadataKey.commonKeyArtist.rawValue:
                    artist = (try? await item.load(.stringValue)) ?? artist
                case AVMetadataKey.commonKeyAlbumName.rawValue:
                    album = (try? await item.load(.stringValue)) ?? album
                case AVMetadataKey.commonKeyArtwork.rawValue:
                    artworkData = (try? await item.load(.dataValue)) ?? artworkData
                default:
                    break
                }
            }
        }
        // Fix Cyrillic tags written as Windows-1251 but labelled Latin-1 (common in old MP3s).
        let repaired = TagTextRepair.repair(title: title, artist: artist, album: album)
        return (repaired.title, repaired.artist, repaired.album, duration.isFinite ? duration : 0, artworkData)
    }

    /// Stores artwork downscaled to `artworkMaxPixelSize` as JPEG. Embedded covers are
    /// often 3000×3000; decoding those for every list row would exhaust memory on old devices.
    private static func saveArtwork(_ data: Data?, id: UUID, directory: URL) -> String? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: artworkMaxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        let fileName = "\(id.uuidString).artwork"
        let url = directory.appendingPathComponent(fileName)
        guard let imageDestination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(imageDestination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(imageDestination) ? fileName : nil
    }
}
