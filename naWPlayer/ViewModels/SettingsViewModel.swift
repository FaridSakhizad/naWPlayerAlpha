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

    func clearLibrary() {
        player.clearPlaybackContext()
        store.clearLibrary()
    }
}
