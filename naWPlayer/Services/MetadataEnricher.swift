import Combine
import Foundation

/// Phase 2 of a fast link-mode import: reads tags, duration and artwork for tracks
/// added with only their file name (`AudioTrack.metadataPending`), as their files
/// arrive from iCloud.
///
/// Runs while there are pending tracks and the app is active; the downloads
/// themselves are done by the system and continue while the app is suspended.
@MainActor
final class MetadataEnricher: ObservableObject {
    /// Pending tracks whose file isn't on the device yet.
    @Published private(set) var waitingForCloudCount = 0

    /// Files read per pass; results are saved once per pass.
    static let batchSize = 24
    static let maxConcurrentReads = 3
    /// Wait between checks while files are still downloading. Grows when nothing
    /// arrives, so a phone that is offline doesn't keep polling every few seconds.
    static let minimumPollInterval: TimeInterval = 3
    static let maximumPollInterval: TimeInterval = 30

    private weak var store: LibraryStore?
    private var task: Task<Void, Never>?
    private var tracksObserver: AnyCancellable?
    /// Resolving bookmarks is the expensive part of a check, so it's done once per track.
    private var locations: [UUID: Location] = [:]

    private struct Location: Sendable {
        let scopeURL: URL
        let fileURL: URL
    }

    private enum FileState: Sendable {
        case ready
        case downloading
        case missing
    }

    func attach(_ store: LibraryStore) {
        guard self.store !== store else { return }
        self.store = store
        tracksObserver = store.$tracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                if tracks.contains(where: \.isMetadataPending) {
                    self?.start()
                }
            }
        start()
    }

    /// Starts a pass if there is pending work and none is running (e.g. on launch,
    /// when the app returns to the foreground, after an import batch is saved).
    func start() {
        guard task == nil, let store, store.tracks.contains(where: \.isMetadataPending) else { return }
        task = Task { [weak self] in
            await self?.run()
            self?.task = nil
        }
    }

    func stop() {
        task?.cancel()
    }

    private func run() async {
        var pollInterval = Self.minimumPollInterval

        while !Task.isCancelled, let store {
            let pending = store.tracks.filter(\.isMetadataPending)
            guard !pending.isEmpty else {
                waitingForCloudCount = 0
                locations.removeAll()
                return
            }

            // Resolve bookmarks once per track (on the main actor: the resolver may
            // save refreshed bookmarks to the store).
            let resolver = TrackFileResolver(store: store)
            var unresolvable: [UUID] = []
            var checks: [(UUID, Location)] = []
            for track in pending {
                if let location = locations[track.id] {
                    checks.append((track.id, location))
                } else if let located = try? resolver.locateLinkedFile(for: track) {
                    let location = Location(scopeURL: located.scopeURL, fileURL: located.fileURL)
                    locations[track.id] = location
                    checks.append((track.id, location))
                } else {
                    unresolvable.append(track.id)
                }
            }

            // File-state checks touch the file system for every pending track: off main.
            let states = await Task.detached(priority: .utility) {
                checks.map { ($0.0, $0.1, MetadataEnricher.state(of: $0.1)) }
            }.value

            let ready = states.filter { $0.2 == .ready }.prefix(Self.batchSize)
            let missing = states.filter { $0.2 == .missing }.map(\.0)
            waitingForCloudCount = states.filter { $0.2 == .downloading }.count

            // Tracks whose file is gone (or whose bookmark no longer resolves) keep
            // their file-name title; playback reports them as unavailable.
            let giveUp = unresolvable + missing
            var updates = giveUp.map { TrackMetadataUpdate(trackID: $0) }
            if !ready.isEmpty {
                updates += await readTags(for: Array(ready.map { ($0.0, $0.1) }), artworkDirectory: store.artworkDirectory)
            }
            guard !Task.isCancelled else { return }

            if updates.isEmpty {
                try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                pollInterval = min(pollInterval * 1.5, Self.maximumPollInterval)
            } else {
                for update in updates {
                    locations[update.trackID] = nil
                }
                store.applyMetadata(updates)
                pollInterval = Self.minimumPollInterval
            }
        }
    }

    /// Reads tags `maxConcurrentReads` files at a time.
    private func readTags(for files: [(UUID, Location)], artworkDirectory: URL) async -> [TrackMetadataUpdate] {
        var results: [TrackMetadataUpdate] = []
        var start = 0
        while start < files.count {
            let chunk = files[start..<min(start + Self.maxConcurrentReads, files.count)]
            start += Self.maxConcurrentReads
            let updates = await withTaskGroup(of: TrackMetadataUpdate.self) { group -> [TrackMetadataUpdate] in
                for file in chunk {
                    let trackID = file.0
                    let location = file.1
                    group.addTask {
                        await DocumentImportService.readTags(
                            trackID: trackID,
                            fileURL: location.fileURL,
                            scopeURL: location.scopeURL,
                            artworkDirectory: artworkDirectory
                        )
                    }
                }
                var chunkResults: [TrackMetadataUpdate] = []
                for await update in group {
                    chunkResults.append(update)
                }
                return chunkResults
            }
            results += updates
        }
        return results
    }

    nonisolated private static func state(of location: Location) -> FileState {
        let canAccess = location.scopeURL.startAccessingSecurityScopedResource()
        defer {
            if canAccess {
                location.scopeURL.stopAccessingSecurityScopedResource()
            }
        }
        if CloudFile.needsDownload(location.fileURL) {
            return .downloading
        }
        return FileManager.default.fileExists(atPath: location.fileURL.path) ? .ready : .missing
    }
}
