import SwiftUI

struct SettingsView: View {
    @StateObject private var viewModel: SettingsViewModel
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var confirmClear = false
    @State private var missingTracks: [AudioTrack] = []
    @State private var isConfirmingMissingRemoval = false
    @State private var isCheckingFiles = false
    @State private var resultMessage: String?
    @AppStorage(TrackListSettingKey.showsPlayButton) private var showsPlayButton = true
    @AppStorage(TrackListSettingKey.playsOnSingleTap) private var playsOnSingleTap = false
    // TODO: Re-enable when theme selection returns to the Settings UX.
    private let showsThemeSettings = false

    init(store: LibraryStore, player: AudioPlayerService, themeManager: ThemeManager) {
        _viewModel = StateObject(wrappedValue: SettingsViewModel(
            store: store,
            player: player,
            themeManager: themeManager
        ))
    }

    var body: some View {
        List {
            if showsThemeSettings {
                Section("Theme") {
                    Picker("Skin", selection: $themeManager.selectedTheme) {
                        ForEach(PlayerTheme.allCases) { theme in
                            Text(theme.rawValue).tag(theme)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }

            Section {
                Toggle("Show Play Button", isOn: $showsPlayButton)
                Picker("Play Track On", selection: $playsOnSingleTap) {
                    Text("Double Tap").tag(false)
                    Text("Single Tap").tag(true)
                }
            } header: {
                Text("Track List")
            } footer: {
                Text(playsOnSingleTap
                    ? "One tap on a song plays it."
                    : "One tap on a song selects it, two taps play it.")
            }

            Section {
                Toggle("Copy Music Into App", isOn: $viewModel.copyMusicIntoApp)
            } header: {
                Text("Library")
            } footer: {
                Text("Off: tracks play from where they are, such as iCloud Drive or On My iPhone. On: a copy of each new track is kept inside the app.")
            }

            Section {
                Button {
                    checkForMissingFiles()
                } label: {
                    HStack {
                        Label("Remove Missing Tracks…", systemImage: "questionmark.folder")
                        if isCheckingFiles {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isCheckingFiles)

                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("Clear Library", systemImage: "trash")
                }
            } footer: {
                Text("Removes tracks whose files were deleted or moved. Tracks that are only in iCloud are kept.")
            }

        }
        .navigationTitle("Settings")
        // Separate host views: several dialogs on one view are unreliable on older iOS.
        .background(
            Color.clear
                .confirmationDialog(
                    "Remove \(missingTracks.count) missing \(missingTracks.count == 1 ? "track" : "tracks")?",
                    isPresented: $isConfirmingMissingRemoval,
                    titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) {
                        viewModel.removeFromLibrary(missingTracks)
                        missingTracks = []
                    }
                    Button("Cancel", role: .cancel) {
                        missingTracks = []
                    }
                } message: {
                    Text(MissingTracksText.message(for: missingTracks, scope: "They will also be removed from playlists."))
                }
        )
        .background(
            Color.clear
                .alert(
                    "Library",
                    isPresented: Binding(
                        get: { resultMessage != nil },
                        set: { if !$0 { resultMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(resultMessage ?? "")
                }
        )
        .confirmationDialog("Clear all imported tracks and playlists?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Library", role: .destructive) {
                viewModel.clearLibrary()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func checkForMissingFiles() {
        isCheckingFiles = true
        Task {
            let missing = await viewModel.findMissingTracks()
            isCheckingFiles = false
            if missing.isEmpty {
                resultMessage = "All files are in place."
            } else {
                missingTracks = missing
                isConfirmingMissingRemoval = true
            }
        }
    }
}
