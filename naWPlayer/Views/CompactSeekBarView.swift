import SwiftUI

struct CompactSeekBarView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.playerTheme) private var theme

    private var duration: TimeInterval {
        player.currentTrack?.duration ?? 0
    }

    private var remaining: TimeInterval {
        max(0, duration - progress.elapsed)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(formatTime(duration))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.palette.mutedText)
                .frame(width: 34, alignment: .leading)

            PlayerTappableSlider(
                value: Binding(
                    get: { progress.elapsed },
                    set: { player.seek(to: min(max($0, 0), duration)) }
                ),
                range: 0...max(duration, 1)
            )

            Text("-\(formatTime(remaining))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.palette.mutedText)
                .frame(width: 38, alignment: .trailing)
        }
    }
}
