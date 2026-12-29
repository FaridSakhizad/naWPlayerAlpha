import SwiftUI

struct PlaylistEditorView: View {
    @StateObject private var viewModel: PlaylistViewModel
    @EnvironmentObject private var store: LibraryStore
    @Binding var activePlaylistID: Playlist.ID?
    @Binding var playlistEditMode: EditMode
    @Binding var isJumpToPresented: Bool
    @State private var isCreatePresented = false
    @State private var newPlaylistName = ""

    init(
        store: LibraryStore,
        activePlaylistID: Binding<Playlist.ID?>,
        playlistEditMode: Binding<EditMode>,
        isJumpToPresented: Binding<Bool>
    ) {
        _viewModel = StateObject(wrappedValue: PlaylistViewModel(store: store))
        _activePlaylistID = activePlaylistID
        _playlistEditMode = playlistEditMode
        _isJumpToPresented = isJumpToPresented
    }

    var body: some View {
        List {
            Section {
                if store.playlists.isEmpty {
                    PlayerEmptyStateView(
                        title: "No Playlists",
                        systemImage: "music.note.list",
                        message: "Create a playlist to group tracks from your library."
                    )
                } else {
                    ForEach(store.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(
                                playlist: playlist,
                                viewModel: viewModel,
                                activePlaylistID: $activePlaylistID,
                                playlistEditMode: $playlistEditMode,
                                isJumpToPresented: $isJumpToPresented
                            )
                        } label: {
                            PlaylistSummaryRow(
                                playlist: playlist,
                                tracks: viewModel.tracks(for: playlist)
                            )
                        }
                    }
                    .onMove { source, destination in
                        store.movePlaylists(from: source, to: destination)
                    }
                    .onDelete { offsets in
                        let deletedIDs = offsets.compactMap { store.playlists.indices.contains($0) ? store.playlists[$0].id : nil }
                        store.deletePlaylists(at: offsets)
                        if let activePlaylistID, deletedIDs.contains(activePlaylistID) {
                            self.activePlaylistID = nil
                        }
                    }
                }
            }
        }
        .navigationTitle("Playlists")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, $playlistEditMode)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                EditButton()
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newPlaylistName = ""
                    isCreatePresented = true
                } label: {
                    Image(systemName: "plus.circle")
                }
                .accessibilityLabel("Create Playlist")
            }
        }
        .onAppear {
            activePlaylistID = nil
        }
        .alert("Create Playlist", isPresented: $isCreatePresented) {
            TextField("Name", text: $newPlaylistName)
            Button("Create") {
                store.createPlaylist(named: newPlaylistName)
                newPlaylistName = ""
            }
            .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct PlaylistSummaryRow: View {
    let playlist: Playlist
    let tracks: [AudioTrack]

    private var totalDuration: TimeInterval {
        tracks.reduce(0) { $0 + $1.duration }
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .lineLimit(1)
                Text("\(tracks.count) tracks")
                    .font(.caption)
                    .foregroundStyle(.black.opacity(0.62))
            }

            Spacer()

            Text(formatTime(totalDuration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.black.opacity(0.62))
        }
        .frame(minHeight: 44)
    }
}

private struct PlaylistDetailView: View {
    let playlist: Playlist
    @ObservedObject var viewModel: PlaylistViewModel
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.playerTheme) private var theme
    @AppStorage(TrackListSettingKey.showsPlayButton) private var showsPlayButton = true
    @AppStorage(TrackListSettingKey.playsOnSingleTap) private var playsOnSingleTap = false
    @Binding var activePlaylistID: Playlist.ID?
    @Binding var playlistEditMode: EditMode
    @Binding var isJumpToPresented: Bool
    @State private var selectedTrackID: AudioTrack.ID?
    @State private var scrollTargetID: AudioTrack.ID?
    @State private var detailTrack: AudioTrack?
    @State private var renameText = ""
    @State private var isRenamePresented = false
    @State private var cleanupMessage: String?
    @State private var missingTracks: [AudioTrack] = []
    @State private var isConfirmingMissingRemoval = false
    @State private var isCheckingFiles = false

    private var currentPlaylist: Playlist? {
        store.playlists.first { $0.id == playlist.id }
    }

    private var tracks: [AudioTrack] {
        guard let currentPlaylist else { return [] }
        return viewModel.tracks(for: currentPlaylist)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    if tracks.isEmpty {
                        PlayerEmptyStateView(
                            title: "Empty",
                            systemImage: "text.badge.plus",
                            message: "Add tracks from the player controls below."
                        )
                    } else {
                        ForEach(tracks) { track in
                            LibraryTrackRow(
                                track: track,
                                isCurrent: track.id == player.currentTrack?.id,
                                isPlaying: player.isPlaying,
                                isSelected: selectedTrackID == track.id,
                                showsPlayButton: showsPlayButton,
                                upNextPosition: player.upNextPosition(of: track.id),
                                onDetails: {
                                    selectedTrackID = track.id
                                    detailTrack = track
                                },
                                onPlay: {
                                    selectedTrackID = track.id
                                    if track.id == player.currentTrack?.id {
                                        player.togglePlayPause()
                                    } else {
                                        player.play(track: track, in: tracks)
                                    }
                                },
                                onDelete: {
                                    removeTrack(track)
                                },
                                onTogglePlayNext: {
                                    player.togglePlayNext(track)
                                }
                            )
                            .id(track.id)
                            .trackRowTaps(
                                playsOnSingleTap: playsOnSingleTap,
                                onSelect: { selectedTrackID = track.id },
                                onPlay: { player.playOrContinue(track, in: tracks) }
                            )
                            .listRowBackground(rowBackground(for: track))
                            .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                        }
                        .onMove(perform: moveTracks)
                        .onDelete(perform: removeTracks)
                    }
                }
            }
            .onChange(of: scrollTargetID) { targetID in
                guard let targetID else { return }
                selectedTrackID = targetID
                withAnimation {
                    proxy.scrollTo(targetID, anchor: .center)
                }
                scrollTargetID = nil
            }
        }
        .sheet(isPresented: $isJumpToPresented) {
            AppNavigation {
                JumpToTrackView(
                    tracks: tracks,
                    currentTrackID: player.currentTrack?.id,
                    onJump: jump(to:)
                )
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Done") {
                            isJumpToPresented = false
                        }
                    }
                }
            }
        }
        .navigationTitle(currentPlaylist?.name ?? playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationDestination(isPresented: Binding(
            get: { detailTrack != nil },
            set: { if !$0 { detailTrack = nil } }
        )) {
            if let detailTrack {
                TrackDetailView(track: detailTrack)
            }
        }
        .environment(\.editMode, $playlistEditMode)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                EditButton()
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        renameText = currentPlaylist?.name ?? playlist.name
                        isRenamePresented = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }

                    Divider()

                    Button {
                        if let currentPlaylist {
                            viewModel.shuffleOrder(of: currentPlaylist)
                        }
                    } label: {
                        Label("Shuffle Order", systemImage: "shuffle")
                    }
                    Button {
                        if let currentPlaylist {
                            viewModel.reverseOrder(of: currentPlaylist)
                        }
                    } label: {
                        Label("Reverse Order", systemImage: "arrow.up.arrow.down")
                    }

                    Divider()

                    Button {
                        removeDuplicates()
                    } label: {
                        Label("Remove Duplicates", systemImage: "square.on.square")
                    }
                    Button {
                        checkForMissingFiles()
                    } label: {
                        Label("Remove Missing Files…", systemImage: "questionmark.folder")
                    }
                    .disabled(isCheckingFiles)

                    Divider()

                    Button(role: .destructive) {
                        if let currentPlaylist {
                            store.deletePlaylist(currentPlaylist)
                            activePlaylistID = nil
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            activePlaylistID = playlist.id
        }
        .overlay {
            if isCheckingFiles {
                ProgressView("Checking files…")
                    .playerPanel()
            }
        }
        .confirmationDialog(
            "Remove \(missingTracks.count) missing \(missingTracks.count == 1 ? "track" : "tracks") from this playlist?",
            isPresented: $isConfirmingMissingRemoval,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let currentPlaylist {
                    viewModel.removeTracks(withIDs: Set(missingTracks.map(\.id)), from: currentPlaylist)
                }
                missingTracks = []
            }
            Button("Cancel", role: .cancel) {
                missingTracks = []
            }
        } message: {
            Text(MissingTracksText.message(for: missingTracks, scope: "They stay in the library."))
        }
        // Separate host view: two alerts on one view are unreliable on older iOS.
        .background(
            Color.clear.alert(
                "Playlist",
                isPresented: Binding(
                    get: { cleanupMessage != nil },
                    set: { if !$0 { cleanupMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(cleanupMessage ?? "")
            }
        )
        .alert("Rename Playlist", isPresented: $isRenamePresented) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let currentPlaylist {
                    store.renamePlaylist(currentPlaylist, to: renameText)
                }
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Plays the picked song within this playlist and scrolls to it.
    private func jump(to track: AudioTrack) {
        isJumpToPresented = false
        player.play(track: track, in: tracks)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            scrollTargetID = track.id
        }
    }

    private func removeDuplicates() {
        guard let currentPlaylist else { return }
        let removed = viewModel.removeDuplicates(from: currentPlaylist)
        cleanupMessage = removed == 0
            ? "No duplicates found."
            : "Removed \(removed) duplicate \(removed == 1 ? "entry" : "entries")."
    }

    private func checkForMissingFiles() {
        let tracksToCheck = tracks
        isCheckingFiles = true
        Task {
            let missingIDs = await MissingFileScanner.missingTrackIDs(among: tracksToCheck, store: store)
            isCheckingFiles = false
            let missing = tracksToCheck.filter { missingIDs.contains($0.id) }
            if missing.isEmpty {
                cleanupMessage = "All files are in place."
            } else {
                missingTracks = missing
                isConfirmingMissingRemoval = true
            }
        }
    }

    private func moveTracks(from source: IndexSet, to destination: Int) {
        guard let currentPlaylist else { return }
        viewModel.move(from: source, to: destination, in: currentPlaylist)
    }

    private func removeTracks(at offsets: IndexSet) {
        guard let currentPlaylist else { return }
        viewModel.remove(at: offsets, from: currentPlaylist)
    }

    private func removeTrack(_ track: AudioTrack) {
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        removeTracks(at: IndexSet(integer: index))
    }

    private func rowBackground(for track: AudioTrack) -> Color {
        if track.id == player.currentTrack?.id {
            return theme.palette.panel
        }
        if selectedTrackID == track.id {
            return theme.palette.accent.opacity(0.16)
        }
        return .clear
    }
}

/// Names the first few missing tracks so the user can sanity-check before removing.
enum MissingTracksText {
    static func message(for tracks: [AudioTrack], scope: String) -> String {
        let names = tracks.prefix(3).map { "• \($0.title)" }.joined(separator: "\n")
        let more = tracks.count > 3 ? "\n…and \(tracks.count - 3) more." : ""
        return "Their files were deleted or moved. \(scope)\n\n\(names)\(more)"
    }
}
