import SwiftUI

struct CompactTransportControls: View {
    let onMenu: () -> Void
    let onSearch: () -> Void
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.playerTheme) private var theme
    private let sideControlSize = CGSize(width: 34, height: 28)
    private let transportControlSize = CGSize(width: 44, height: 36)

    var body: some View {
        HStack(spacing: 16) {
            Spacer()
            playbackModeControls
            previousButton
            playPauseButton
            nextButton
            navigationControls
            Spacer()
        }
    }

    private var playbackModeControls: some View {
        VStack(spacing: 8) {
            Button {
                player.shuffleEnabled.toggle()
            } label: {
                Image(systemName: player.shuffleEnabled ? "shuffle.circle.fill" : "shuffle")
                    .frame(width: sideControlSize.width, height: sideControlSize.height)
            }
            .accessibilityLabel("Shuffle")
            .accessibilityValue(player.shuffleEnabled ? "On" : "Off")

            Button {
                let all = RepeatMode.allCases
                let index = all.firstIndex(of: player.repeatMode) ?? 0
                player.repeatMode = all[(index + 1) % all.count]
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? theme.palette.mutedText : theme.palette.accent)
                    .frame(width: sideControlSize.width, height: sideControlSize.height)
            }
            .accessibilityLabel("Repeat")
            .accessibilityValue(repeatAccessibilityValue)
        }
        .buttonStyle(.borderless)
    }

    private var previousButton: some View {
        SeekHoldButton(direction: .backward) {
            player.previous()
        } label: {
            Image(systemName: "backward.fill")
                .frame(width: transportControlSize.width, height: transportControlSize.height)
        }
        .accessibilityLabel("Previous Track")
        .accessibilityHint("Hold to rewind")
    }

    private var playPauseButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            Group {
                if player.playbackState == .loading {
                    // e.g. a linked track being downloaded from iCloud
                    ProgressView()
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }
            }
            .frame(width: transportControlSize.width, height: transportControlSize.height)
        }
        .buttonStyle(.borderedProminent)
        // Long press: Winamp's "Stop after current".
        .contextMenu {
            Button {
                player.stopsAfterCurrent.toggle()
            } label: {
                if player.stopsAfterCurrent {
                    Label("Keep Playing After This Song", systemImage: "play")
                } else {
                    Label("Stop After This Song", systemImage: "stop")
                }
            }
            .disabled(player.currentTrack == nil)
        }
        .accessibilityLabel(player.playbackState == .loading ? "Loading" : (player.isPlaying ? "Pause" : "Play"))
        .accessibilityAction(named: player.stopsAfterCurrent ? "Keep Playing After This Song" : "Stop After This Song") {
            player.stopsAfterCurrent.toggle()
        }
    }

    private var nextButton: some View {
        SeekHoldButton(direction: .forward) {
            player.next()
        } label: {
            Image(systemName: "forward.fill")
                .frame(width: transportControlSize.width, height: transportControlSize.height)
        }
        .accessibilityLabel("Next Track")
        .accessibilityHint("Hold to fast forward")
    }

    private var navigationControls: some View {
        VStack(spacing: 8) {
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass")
                    .frame(width: sideControlSize.width, height: sideControlSize.height)
            }
            .accessibilityLabel("Global Search")

            Button(action: onMenu) {
                Image(systemName: "ellipsis.circle")
                    .frame(width: sideControlSize.width, height: sideControlSize.height)
            }
            .accessibilityLabel("Open Menu")
        }
        .buttonStyle(.borderless)
    }

    private var repeatAccessibilityValue: String {
        switch player.repeatMode {
        case .off:
            "Off"
        case .one:
            "One"
        case .all:
            "All"
        }
    }
}
