import Foundation
import UIKit

/// Runs bulk imports: a few files at a time, off the main thread, saving to the
/// library in batches so an interrupted import never loses finished work.
///
/// Files picked while an import is running are appended to the same job.
@MainActor
final class ImportManager: ObservableObject {
    typealias ImportMode = DocumentImportService.ImportMode

    struct Progress: Equatable {
        var total = 0
        var processed = 0
        var imported = 0
        var duplicates = 0
        var waitingForCloud = 0
        var skipped: [DocumentImportService.SkippedImport] = []
        var isFinished = false
        var wasCancelled = false
        /// The system suspended the app before the import finished.
        var wasInterrupted = false
        /// Stopped because free space dropped to `CloudFile.storageReserve`.
        var stoppedForStorage = false
        var startedAt = Date()
        var finishedAt: Date?
        /// Time between the picker returning and the import starting: listing a folder
        /// and the free-space check.
        var preparationDuration: TimeInterval?

        /// How long the import took, once finished.
        var duration: TimeInterval? {
            finishedAt.map { $0.timeIntervalSince(startedAt) }
        }

        var fractionCompleted: Double {
            total > 0 ? Double(processed) / Double(total) : 0
        }

        var hasRetryableFailures: Bool {
            skipped.contains(where: \.isRetryable)
        }
    }

    /// Shown before an import that wouldn't fit in the free space.
    struct SpaceShortage: Equatable {
        let requiredBytes: Int64
        let availableBytes: Int64
        let fileCount: Int
    }

    @Published private(set) var progress: Progress?
    @Published private(set) var spaceShortage: SpaceShortage?
    /// A one-off message, e.g. "no audio files in this folder".
    @Published private(set) var notice: String?
    /// Shown from the moment the picker returns until the import starts (folder
    /// listing and free-space check), so there is never a silent gap.
    @Published private(set) var preparingMessage: String?
    private var activePreparations = 0

    var isRunning: Bool { task != nil }

    /// Files processed in parallel. Higher values don't help on old devices: each file
    /// is I/O + metadata parsing, and iCloud downloads are already prefetched in parallel.
    static let maxConcurrentFiles = 3
    /// Fast link-mode imports only record a bookmark per file, so more can run at once.
    static let maxConcurrentLinks = 8
    /// Tracks saved to the library per write.
    static let batchSize = 25
    /// How many upcoming cloud-only files iCloud downloads ahead of the importer.
    /// Bounded so a large selection doesn't download the whole collection at once.
    static let prefetchWindow = 8

    private struct Item {
        let url: URL
        let mode: ImportMode
        let playlistID: UUID?
        /// Set for files found in a picked folder: the folder's scope grants access.
        var scopeURL: URL? = nil
        var folderLink: DocumentImportService.FolderLink? = nil

        /// The URL to start security-scoped access on.
        var accessURL: URL { scopeURL ?? url }
    }

    private let worker = DocumentImportService()
    private weak var store: LibraryStore?
    private var task: Task<Void, Never>?
    private var queuedItems: [Item] = []
    private var itemsByURL: [URL: Item] = [:]
    private var retryableItems: [Item] = []
    private var pendingTracks: [(track: AudioTrack, playlistID: UUID?)] = []
    private var knownFingerprints: Set<String> = []
    private var prefetchedURLs: Set<URL> = []
    /// Files that were only in iCloud when we first looked at them.
    private var cloudOnlyURLs: Set<URL> = []
    private var shortageItems: [Item] = []
    private weak var shortageStore: LibraryStore?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    // MARK: - Public API

    /// Imports individually picked files.
    func start(urls: [URL], mode: ImportMode, store: LibraryStore, addingToPlaylist playlistID: UUID?) {
        let items = urls.map { Item(url: $0, mode: mode, playlistID: playlistID) }
        guard !items.isEmpty else { return }
        let startedAt = Date()
        beginPreparing("Preparing \(items.count) tracks…")
        Task { [weak self] in
            await self?.prepare(items, store: store, startedAt: startedAt)
            self?.endPreparing()
        }
    }

    /// Imports the audio files directly inside a picked folder (subfolders are not
    /// entered). In link mode the folder is linked once and its files are stored
    /// relative to it.
    func start(folder: URL, mode: ImportMode, store: LibraryStore, addingToPlaylist playlistID: UUID?) {
        let startedAt = Date()
        beginPreparing("Reading “\(folder.lastPathComponent)”…")
        Task { [weak self] in
            let didAccess = folder.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    folder.stopAccessingSecurityScopedResource()
                }
                self?.endPreparing()
            }

            let files: [URL]
            do {
                files = try await Task.detached(priority: .userInitiated) {
                    try DocumentImportService.audioFiles(inFolder: folder)
                }.value
            } catch {
                self?.notice = "Couldn't read “\(folder.lastPathComponent)”: \(error.localizedDescription)"
                return
            }
            guard let self else { return }

            guard !files.isEmpty else {
                self.notice = "There are no audio files directly in “\(folder.lastPathComponent)”. Files in its subfolders aren't imported — pick a subfolder to import it."
                return
            }

            self.preparingMessage = "Preparing \(files.count) tracks from “\(folder.lastPathComponent)”…"

            var folderID: UUID?
            if mode == .linkInPlace {
                do {
                    folderID = try store.registerFolder(at: folder).id
                } catch {
                    self.notice = "Couldn't link “\(folder.lastPathComponent)”: \(error.localizedDescription)"
                    return
                }
            }

            let items = files.map { file in
                Item(
                    url: file,
                    mode: mode,
                    playlistID: playlistID,
                    scopeURL: folder,
                    folderLink: folderID.map {
                        DocumentImportService.FolderLink(folderID: $0, relativePath: file.lastPathComponent)
                    }
                )
            }
            await self.prepare(items, store: store, startedAt: startedAt)
        }
    }

    private func beginPreparing(_ message: String) {
        activePreparations += 1
        preparingMessage = message
    }

    private func endPreparing() {
        activePreparations = max(0, activePreparations - 1)
        if activePreparations == 0 {
            preparingMessage = nil
        }
    }

    func dismissNotice() {
        notice = nil
    }

    /// Checks free space, then either starts the import or asks about a shortage.
    private func prepare(_ allItems: [Item], store: LibraryStore, startedAt: Date? = nil) async {
        // Files of a linked folder that are already in the library are known by
        // location, without touching the file (its size may not be known yet).
        let linkedLocations = Set(store.tracks.compactMap { track -> String? in
            guard case .folderItem(let folderID, let relativePath) = track.storageLocation else { return nil }
            return "\(folderID)/\(relativePath)"
        })
        let items = allItems.filter { item in
            guard let link = item.folderLink else { return true }
            return !linkedLocations.contains("\(link.folderID)/\(link.relativePath)")
        }
        let alreadyInLibrary = allItems.count - items.count

        let documentsURL = store.documentsURL
        // Sizes come from file metadata (no downloads), but 500 lookups are still
        // better kept off the main thread.
        let requiredBytes = await Task.detached(priority: .userInitiated) {
            ImportManager.estimateRequiredBytes(for: items)
        }.value

        if
            let available = CloudFile.availableCapacity(for: documentsURL),
            requiredBytes > available - CloudFile.storageReserve
        {
            shortageItems = items
            shortageStore = store
            spaceShortage = SpaceShortage(
                requiredBytes: requiredBytes,
                availableBytes: max(0, available - CloudFile.storageReserve),
                fileCount: items.count
            )
            return
        }
        enqueue(
            items,
            store: store,
            alreadyInLibrary: alreadyInLibrary,
            preparationDuration: startedAt.map { Date().timeIntervalSince($0) }
        )
    }

    /// The user chose to import as much as fits after a `spaceShortage` warning.
    /// The per-file free-space check stops the job when the reserve is reached.
    func confirmImportWhatFits() {
        let items = shortageItems
        let store = shortageStore
        clearShortage()
        if let store {
            enqueue(items, store: store)
        }
    }

    func cancelShortage() {
        clearShortage()
    }

    private func clearShortage() {
        spaceShortage = nil
        shortageItems = []
        shortageStore = nil
    }

    func cancel() {
        queuedItems.removeAll()
        task?.cancel()
    }

    /// Re-runs files that failed for reasons that might be temporary (iCloud, provider).
    func retryFailed() {
        guard let store, progress?.isFinished == true else { return }
        let items = retryableItems
        progress = nil
        enqueue(items, store: store)
    }

    /// Hides the finished-import report.
    func dismiss() {
        guard progress?.isFinished == true else { return }
        progress = nil
        retryableItems.removeAll()
    }

    // MARK: - Job

    private func enqueue(
        _ items: [Item],
        store: LibraryStore,
        alreadyInLibrary: Int = 0,
        preparationDuration: TimeInterval? = nil
    ) {
        guard !items.isEmpty || alreadyInLibrary > 0 else { return }
        self.store = store

        if isRunning, var progress {
            queuedItems.append(contentsOf: items)
            progress.total += items.count + alreadyInLibrary
            progress.processed += alreadyInLibrary
            progress.duplicates += alreadyInLibrary
            self.progress = progress
            return
        }

        guard !items.isEmpty else {
            // Everything picked is already in the library.
            progress = Progress(
                total: alreadyInLibrary,
                processed: alreadyInLibrary,
                duplicates: alreadyInLibrary,
                isFinished: true,
                finishedAt: Date(),
                preparationDuration: preparationDuration
            )
            return
        }

        do {
            try store.ensureDirectories()
        } catch {
            progress = Progress(
                total: items.count,
                processed: items.count,
                skipped: items.map {
                    DocumentImportService.SkippedImport(url: $0.url, reason: error.localizedDescription, isRetryable: true)
                },
                isFinished: true
            )
            retryableItems = items
            return
        }

        queuedItems = items
        retryableItems = []
        knownFingerprints = Set(store.tracks.compactMap(\.sourceFingerprint))
        progress = Progress(
            total: items.count + alreadyInLibrary,
            processed: alreadyInLibrary,
            duplicates: alreadyInLibrary,
            preparationDuration: preparationDuration
        )
        beginBackgroundTask()

        let destination = DocumentImportService.Destination(
            tracksDirectory: store.tracksDirectory,
            artworkDirectory: store.artworkDirectory
        )
        task = Task { [weak self] in
            await self?.process(destination: destination)
            self?.finish()
        }
    }

    /// Keeps up to `maxConcurrentFiles` imports in flight, pulling from `queuedItems`
    /// (which can grow while the job runs).
    private func process(destination: DocumentImportService.Destination) async {
        let worker = self.worker
        await withTaskGroup(of: (URL, Result<AudioTrack?, Error>).self) { group in
            var inFlight = 0
            while true {
                while inFlight < concurrencyLimit(), !Task.isCancelled, let item = nextItem() {
                    let evictCloudCopy = cloudOnlyURLs.contains(item.url)
                    group.addTask { [weak self] in
                        await ImportManager.importOne(
                            item,
                            evictCloudCopy: evictCloudCopy,
                            worker: worker,
                            destination: destination,
                            isDuplicate: { fingerprint in
                                await self?.isKnown(fingerprint) ?? false
                            },
                            onEvent: { event in
                                Task { @MainActor in
                                    self?.handle(event)
                                }
                            }
                        )
                    }
                    inFlight += 1
                }

                guard let completed = await group.next() else {
                    // Files may have been appended while we were suspended.
                    if queuedItems.isEmpty || Task.isCancelled { break }
                    continue
                }
                inFlight -= 1
                handle(url: completed.0, result: completed.1)
            }
        }
    }

    private func nextItem() -> Item? {
        guard !queuedItems.isEmpty else { return nil }
        let item = queuedItems.removeFirst()
        itemsByURL[item.url] = item
        prefetch(item)
        for upcoming in queuedItems.prefix(Self.prefetchWindow) {
            prefetch(upcoming)
        }
        return item
    }

    /// How many files run at once: more for fast link imports (bookmark only).
    private func concurrencyLimit() -> Int {
        queuedItems.first?.mode == .linkInPlace ? Self.maxConcurrentLinks : Self.maxConcurrentFiles
    }

    /// Asks iCloud to start downloading an upcoming copy-mode file. (Fast link imports
    /// request their downloads themselves, all at once: those files stay anyway.)
    private func prefetch(_ item: Item) {
        guard item.mode == .copyIntoApp else { return }
        guard prefetchedURLs.insert(item.url).inserted else { return }
        let canAccess = item.accessURL.startAccessingSecurityScopedResource()
        defer {
            if canAccess {
                item.accessURL.stopAccessingSecurityScopedResource()
            }
        }
        if CloudFile.requestDownloadIfNeeded(item.url) {
            cloudOnlyURLs.insert(item.url)
        }
    }

    /// Bytes the import will add: every file in copy mode, plus cloud-only files in
    /// link mode (they get downloaded and stay on the device).
    nonisolated private static func estimateRequiredBytes(for items: [Item]) -> Int64 {
        var total: Int64 = 0
        for item in items {
            let canAccess = item.accessURL.startAccessingSecurityScopedResource()
            let size = CloudFile.fileSize(of: item.url) ?? 0
            let isCloudOnly = CloudFile.needsDownload(item.url)
            if canAccess {
                item.accessURL.stopAccessingSecurityScopedResource()
            }
            if item.mode == .copyIntoApp || isCloudOnly {
                total += size
            }
        }
        return total
    }

    nonisolated private static func importOne(
        _ item: Item,
        evictCloudCopy: Bool,
        worker: DocumentImportService,
        destination: DocumentImportService.Destination,
        isDuplicate: @escaping @Sendable (String) async -> Bool,
        onEvent: @escaping @Sendable (DocumentImportService.Event) -> Void
    ) async -> (URL, Result<AudioTrack?, Error>) {
        do {
            if item.mode == .linkInPlace {
                let track = try await worker.linkQuickly(
                    at: item.url,
                    scopeURL: item.scopeURL,
                    folderLink: item.folderLink,
                    isDuplicate: isDuplicate
                )
                return (item.url, .success(track))
            }
            let track = try await worker.importFile(
                at: item.url,
                mode: item.mode,
                scopeURL: item.scopeURL,
                folderLink: item.folderLink,
                evictCloudCopy: evictCloudCopy,
                destination: destination,
                isDuplicate: isDuplicate,
                onEvent: onEvent
            )
            return (item.url, .success(track))
        } catch {
            return (item.url, .failure(error))
        }
    }

    private func isKnown(_ fingerprint: String) -> Bool {
        knownFingerprints.contains(fingerprint)
    }

    private func handle(_ event: DocumentImportService.Event) {
        guard var progress, !progress.isFinished else { return }
        switch event {
        case .waitingForDownload:
            progress.waitingForCloud += 1
        case .downloadFinished:
            progress.waitingForCloud = max(0, progress.waitingForCloud - 1)
        }
        self.progress = progress
    }

    private func handle(url: URL, result: Result<AudioTrack?, Error>) {
        let item = itemsByURL.removeValue(forKey: url)
        guard var progress else { return }

        switch result {
        case .success(let track?):
            progress.processed += 1
            progress.imported += 1
            if let fingerprint = track.sourceFingerprint {
                knownFingerprints.insert(fingerprint)
            }
            pendingTracks.append((track, item?.playlistID))
        case .success(nil):
            progress.processed += 1
            progress.duplicates += 1
        case .failure(let error) where error is CancellationError:
            // Cancelled files are neither imported nor reported as failures.
            break
        case .failure(DocumentImportService.ImportError.insufficientStorage):
            // Out of room: stop the whole job. Finished tracks are kept; re-picking the
            // same files after freeing space continues where this left off.
            progress.stoppedForStorage = true
            queuedItems.removeAll()
            task?.cancel()
        case .failure(let error):
            progress.processed += 1
            let isRetryable = (error as? DocumentImportService.ImportError)?.isRetryable ?? true
            progress.skipped.append(
                DocumentImportService.SkippedImport(url: url, reason: error.localizedDescription, isRetryable: isRetryable)
            )
            if isRetryable, let item {
                retryableItems.append(item)
            }
        }

        self.progress = progress
        if pendingTracks.count >= Self.batchSize {
            flush()
        }
    }

    /// Saves imported tracks to the library (and their target playlists).
    private func flush() {
        guard !pendingTracks.isEmpty, let store else { return }
        let batch = pendingTracks
        pendingTracks = []

        store.addTracks(batch.map(\.track))

        var idsByPlaylist: [UUID: [UUID]] = [:]
        for entry in batch {
            if let playlistID = entry.playlistID {
                idsByPlaylist[playlistID, default: []].append(entry.track.id)
            }
        }
        for (playlistID, trackIDs) in idsByPlaylist {
            store.addTrackIDs(trackIDs, toPlaylistID: playlistID)
        }
    }

    private func finish() {
        let wasCancelled = task?.isCancelled ?? false
        flush()
        task = nil
        queuedItems.removeAll()
        itemsByURL.removeAll()
        prefetchedURLs.removeAll()
        cloudOnlyURLs.removeAll()

        if var progress {
            progress.isFinished = true
            progress.finishedAt = Date()
            progress.wasCancelled = wasCancelled && !progress.wasInterrupted && !progress.stoppedForStorage
            progress.waitingForCloud = 0
            self.progress = progress
        }
        endBackgroundTask()
    }

    // MARK: - Background time

    /// Asks for extra time when the user leaves the app mid-import. If the system
    /// still suspends us, finished tracks are saved and the rest is skipped on the
    /// next run thanks to de-duplication.
    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Music import") { [weak self] in
            self?.handleBackgroundExpiration()
        }
    }

    private func handleBackgroundExpiration() {
        flush()
        progress?.wasInterrupted = true
        cancel()
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
