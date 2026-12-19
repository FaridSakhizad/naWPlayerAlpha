import SwiftUI

/// Slider that jumps to where it's tapped and follows the finger. Used by the seek bar.
/// It only reports values; what to do with them (e.g. seek when the drag ends via
/// `onEditingEnded`) is up to the caller.
struct PlayerTappableSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingEnded: () -> Void = {}
    @Environment(\.playerTheme) private var theme

    private let thumbSize: CGFloat = 22
    private let trackHeight: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fraction = normalizedFraction(for: value)
            let thumbX = max(0, width - thumbSize) * fraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(theme.palette.mutedText.opacity(0.28))
                    .frame(height: trackHeight)

                Capsule()
                    .fill(theme.palette.accent)
                    .frame(width: max(trackHeight, width * fraction), height: trackHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .offset(x: thumbX)
            }
            .frame(height: thumbSize)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        updateValue(locationX: gesture.location.x, width: width)
                    }
                    .onEnded { gesture in
                        updateValue(locationX: gesture.location.x, width: width)
                        onEditingEnded()
                    }
            )
        }
        .frame(height: thumbSize)
    }

    private func normalizedFraction(for value: Double) -> CGFloat {
        guard range.upperBound > range.lowerBound else { return 0 }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return CGFloat((clamped - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    /// Maps the finger to the thumb's centre, matching how the thumb is drawn, so the
    /// thumb stays under the finger instead of drifting towards the ends.
    private func updateValue(locationX: CGFloat, width: CGFloat) {
        let travel = max(width - thumbSize, 1)
        let fraction = min(max(Double((locationX - thumbSize / 2) / travel), 0), 1)
        let newValue = range.lowerBound + (range.upperBound - range.lowerBound) * fraction
        if newValue != value {
            value = newValue
        }
    }
}
