import SwiftUI

struct LibraryView: View {
    @StateObject private var viewModel: LibraryViewModel
    @Binding var scrollTargetID: AudioTrack.ID?
    @Binding var isImportingPresented: Bool
    @Binding var isFolderImportPresented: Bool
    @Binding var importMode: DocumentImportService.ImportMode
    @Binding var isSortPresented: Bool
    @Binding var isJumpToPresented: Bool
    @Binding var libraryEditMode: EditMode
    @Binding var markedTrackIDs: Set<AudioTrack.ID>
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.playerTheme) private var theme
    @AppStorage(TrackListSettingKey.showsPlayButton) private var showsPlayButton = true
    @AppStorage(TrackListSettingKey.playsOnSingleTap) private var playsOnSingleTap = false
    @State private var detailTrack: AudioTrack?
    @State private var selectedTrackID: AudioTrack.ID?

    init(
        store: LibraryStore,
        scrollTargetID: Binding<AudioTrack.ID?>,
        isImportingPresented: Binding<Bool>,
        isFolderImportPresented: Binding<Bool>,
        importMode: Binding<DocumentImportService.ImportMode>,
        isSortPresented: Binding<Bool>,
        isJumpToPresented: Binding<Bool>,
        libraryEditMode: Binding<EditMode>,
        markedTrackIDs: Binding<Set<AudioTrack.ID>>
    ) {
        _viewModel = StateObject(wrappedValue: LibraryViewModel(store: store))
        _scrollTargetID = scrollTargetID
        _isImportingPresented = isImportingPresented
        _isFolderImportPresented = isFolderImportPresented
        _importMode = importMode
        _isSortPresented = isSortPresented
        _isJumpToPresented = isJumpToPresented
        _libraryEditMode = libraryEditMode
        _markedTrackIDs = markedTrackIDs
    }

    private var displayedTracks: [AudioTrack] {
        viewModel.displayedTracks(from: store.tracks)
    }

    var body: some View {
        Group {
            if libraryEditMode.isEditing, !displayedTracks.isEmpty {
                BatchTrackReorderList(
                    tracks: displayedTracks,
                    markedTrackIDs: markedTrackIDs,
                    currentTrackID: player.currentTrack?.id,
                    isPlaying: player.isPlaying,
                    theme: theme,
                    onToggleMarkedTrack: toggleMarkedTrack,
                    onMoveTracks: moveMarkedTracks
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                regularLibraryList
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationDestination(isPresented: Binding(
            get: { detailTrack != nil },
            set: { if !$0 { detailTrack = nil } }
        )) {
            if let detailTrack {
                TrackDetailView(track: detailTrack)
            }
        }
        .onChange(of: libraryEditMode) { editMode in
            if !editMode.isEditing {
                markedTrackIDs.removeAll()
            }
        }
        .environment(\.editMode, $libraryEditMode)
        .sheet(isPresented: $isSortPresented) {
            AppNavigation {
                SortOptionsView(selectedSort: $viewModel.sort)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Done") {
                                isSortPresented = false
                            }
                        }
                    }
            }
            .compactSheet()
        }
        .sheet(isPresented: $isJumpToPresented) {
            AppNavigation {
                JumpToTrackView(
                    tracks: displayedTracks,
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
    }

    /// Plays the picked song in the list's current order and scrolls the list to it.
    private func jump(to track: AudioTrack) {
        isJumpToPresented = false
        player.play(track: track, in: displayedTracks)
        // Scroll after the sheet is gone, or the list may ignore it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            scrollTargetID = track.id
        }
    }

    private var regularLibraryList: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    if displayedTracks.isEmpty {
                        VStack(spacing: 16) {
                            PlayerEmptyStateView(
                                title: "No Music",
                                systemImage: "music.note",
                                message: "Select a folder with tracks, or select individual tracks."
                            )
                            Button {
                                importMode = PlayerSettingsStore().loadDefaultImportMode()
                                isFolderImportPresented = true
                            } label: {
                                Label("Select Folder With Tracks", systemImage: "folder.badge.plus")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                importMode = PlayerSettingsStore().loadDefaultImportMode()
                                isImportingPresented = true
                            } label: {
                                Label("Select Tracks", systemImage: "doc.badge.plus")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 12)
                    } else {
                        ForEach(displayedTracks) { track in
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
                                        player.play(track: track, in: displayedTracks)
                                    }
                                },
                                onDelete: {
                                    deleteTrack(track)
                                },
                                onTogglePlayNext: {
                                    player.togglePlayNext(track)
                                }
                            )
                            .id(track.id)
                            .trackRowTaps(
                                playsOnSingleTap: playsOnSingleTap,
                                onSelect: { selectedTrackID = track.id },
                                onPlay: { player.playOrContinue(track, in: displayedTracks) }
                            )
                            .listRowBackground(rowBackground(for: track))
                            .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                        }
                        .onMove(perform: moveTracks)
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
    }

    private func moveTracks(from source: IndexSet, to destination: Int) {
        viewModel.moveTracks(from: source, to: destination, in: displayedTracks)
    }

    private func moveMarkedTracks(_ trackIDs: [AudioTrack.ID], to destination: Int) {
        let movedIDs = Set(trackIDs)
        let movedTracks = displayedTracks.filter { movedIDs.contains($0.id) }
        guard !movedTracks.isEmpty else { return }

        let remainingTracks = displayedTracks.filter { !movedIDs.contains($0.id) }
        let movedBeforeDestination = displayedTracks
            .prefix(min(max(destination, 0), displayedTracks.count))
            .filter { movedIDs.contains($0.id) }
            .count
        let adjustedDestination = min(
            max(destination - movedBeforeDestination, 0),
            remainingTracks.count
        )

        var reorderedTracks = remainingTracks
        reorderedTracks.insert(contentsOf: movedTracks, at: adjustedDestination)
        viewModel.applyCustomOrder(reorderedTracks)
    }

    private func deleteTrack(_ track: AudioTrack) {
        guard let index = displayedTracks.firstIndex(where: { $0.id == track.id }) else { return }
        store.deleteTracks(at: IndexSet(integer: index), from: displayedTracks)
        player.removeTracks(withIDs: [track.id])
        markedTrackIDs.remove(track.id)
    }

    private func toggleMarkedTrack(_ track: AudioTrack) {
        if markedTrackIDs.contains(track.id) {
            markedTrackIDs.remove(track.id)
        } else {
            markedTrackIDs.insert(track.id)
        }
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
