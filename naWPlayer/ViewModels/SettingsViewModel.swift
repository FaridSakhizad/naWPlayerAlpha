import Foundation

@MainActor
final class SettingsViewModel: ObservableObject {
    let store: LibraryStore
    let player: AudioPlayerService
    let themeManager: ThemeManager
    /// Off (default): tracks are linked and play from where they are.
    /// On: new tracks are copied into the app.
    @Published var copyMusicIntoApp: Bool {
        didSet {
            settingsStore.saveDefaultImportMode(copyMusicIntoApp ? .copyIntoApp : .linkInPlace)
        }
    }

    private let settingsStore: PlayerSettingsStore

    init(store: LibraryStore, player: AudioPlayerService, themeManager: ThemeManager) {
        let settingsStore = PlayerSettingsStore()
        self.store = store
        self.player = player
        self.themeManager = themeManager
        self.settingsStore = settingsStore
        self.copyMusicIntoApp = settingsStore.loadDefaultImportMode() == .copyIntoApp
    }

    /// Tracks whose files are gone (deleted or moved); iCloud-only files don't count.
    func findMissingTracks() async -> [AudioTrack] {
        let tracks = store.tracks
        let missingIDs = await MissingFileScanner.missingTrackIDs(among: tracks, store: store)
        return tracks.filter { missingIDs.contains($0.id) }
    }

    /// Removes tracks from the library and from every playlist (and the play queue).
    func removeFromLibrary(_ tracks: [AudioTrack]) {
        let ids = Set(tracks.map(\.id))
        let offsets = IndexSet(store.tracks.indices.filter { ids.contains(store.tracks[$0].id) })
        guard !offsets.isEmpty else { return }
        store.deleteTracks(at: offsets, from: store.tracks)
        player.removeTracks(withIDs: ids)
    }

    func clearLibrary() {
        player.clearPlaybackContext()
        store.clearLibrary()
    }
}
