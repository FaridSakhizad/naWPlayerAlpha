import SwiftUI

struct CompactSeekBarView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.playerTheme) private var theme
    /// Where the thumb is while the user drags. The track is only moved there when the
    /// finger lifts: seeking reschedules the audio engine, which is far too heavy to do
    /// on every touch event.
    @State private var draftTime: TimeInterval?

    private var duration: TimeInterval {
        player.currentTrack?.duration ?? 0
    }

    private var displayedTime: TimeInterval {
        draftTime ?? progress.elapsed
    }

    private var remaining: TimeInterval {
        max(0, duration - displayedTime)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(formatTime(draftTime ?? duration))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(draftTime == nil ? theme.palette.mutedText : theme.palette.accent)
                .frame(width: 34, alignment: .leading)

            PlayerTappableSlider(
                value: Binding(
                    get: { displayedTime },
                    set: { draftTime = min(max($0, 0), duration) }
                ),
                range: 0...max(duration, 1),
                onEditingEnded: {
                    if let draftTime {
                        player.seek(to: draftTime)
                    }
                    draftTime = nil
                }
            )

            Text("-\(formatTime(remaining))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.palette.mutedText)
                .frame(width: 38, alignment: .trailing)
        }
    }
}
