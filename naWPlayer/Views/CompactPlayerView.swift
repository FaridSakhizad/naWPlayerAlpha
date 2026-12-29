import SwiftUI

struct CompactPlayerView: View {
    let selectedSection: AppSection
    let isLibraryEditing: Bool
    let onEditLibrary: () -> Void
    let markedLibraryTrackCount: Int
    let areAllLibraryTracksMarked: Bool
    let onToggleMarkAllLibraryTracks: () -> Void
    let onInvertLibraryTrackSelection: () -> Void
    let onCreatePlaylistFromMarkedLibraryTracks: () -> Void
    let onDeleteMarkedLibraryTracks: () -> Void
    let onSortLibrary: () -> Void
    let onJumpToTrack: () -> Void
    let onAddMusic: () -> Void
    let onAddTrackToPlaylist: () -> Void
    let onMenu: () -> Void
    let onSearch: () -> Void
    let onFocusCurrentTrack: () -> Void
    let hasActivePlaylist: Bool
    @EnvironmentObject private var player: AudioPlayerService

    var body: some View {
        VStack(spacing: 12) {
            CompactPlayerToolbar(
                selectedSection: selectedSection,
                isLibraryEditing: isLibraryEditing,
                onEditLibrary: onEditLibrary,
                markedLibraryTrackCount: markedLibraryTrackCount,
                areAllLibraryTracksMarked: areAllLibraryTracksMarked,
                onToggleMarkAllLibraryTracks: onToggleMarkAllLibraryTracks,
                onInvertLibraryTrackSelection: onInvertLibraryTrackSelection,
                onCreatePlaylistFromMarkedLibraryTracks: onCreatePlaylistFromMarkedLibraryTracks,
                onDeleteMarkedLibraryTracks: onDeleteMarkedLibraryTracks,
                onSortLibrary: onSortLibrary,
                onJumpToTrack: onJumpToTrack,
                onAddMusic: onAddMusic,
                onAddTrackToPlaylist: onAddTrackToPlaylist,
                hasActivePlaylist: hasActivePlaylist
            )

            VStack(spacing: 2) {
                CompactTrackTitleView(track: player.currentTrack) {
                    onFocusCurrentTrack()
                }
                TrackFormatLine(format: player.currentFormat)
            }

            CompactSeekBarView()

            CompactTransportControls(onMenu: onMenu, onSearch: onSearch)
        }
        .playerPanel()
    }
}

/// "FLAC · 44.1 kHz · 16-bit · stereo · 912 kbps" under the title, as Winamp showed it.
/// Keeps its height when empty so the player doesn't jump between tracks.
private struct TrackFormatLine: View {
    let format: AudioFormatInfo?
    @Environment(\.playerTheme) private var theme

    var body: some View {
        Text(format?.summary ?? " ")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(theme.palette.mutedText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityHidden(format == nil)
    }
}
