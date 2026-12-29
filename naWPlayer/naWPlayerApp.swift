import SwiftUI

@main
struct naWPlayerApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var player = AudioPlayerService()
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var metadataEnricher = MetadataEnricher()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // TODO: Enable the "Audio, AirPlay, and Picture in Picture" background mode in Xcode Signing & Capabilities.
        // TODO: Test document picker access on a physical device with files from iCloud Drive and local storage.
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(player.progress)
                .environmentObject(themeManager)
                .environmentObject(metadataEnricher)
                .task {
                    player.attachStore(store)
                    metadataEnricher.attach(store)
                }
                .onChange(of: scenePhase) { phase in
                    // Pick up tracks whose files arrived from iCloud while we were away.
                    if phase == .active {
                        player.appDidBecomeActive()
                        metadataEnricher.start()
                    }
                }
        }
    }
}
