import SwiftUI

/// Tactile, Control-Center-style volume slider supporting unity detent snapping (at 100%),
/// boost coloring (>100%), and an integrated live audio level meter.
struct VolumeSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var unityValue: Float? = 1.0
    var isMuted: Bool = false
    var isDisabled: Bool = false
    var meterLevel: Float = 0.0
    var onReset: (() -> Void)? = nil

    @State private var isDragging = false

    private let trackHeight: CGFloat = 18
    private let thumbWidth: CGFloat = 16

    private var normalizedValue: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return CGFloat((clamped - range.lowerBound) / span)
    }

    private var normalizedUnity: CGFloat? {
        guard let unityValue else { return nil }
        let span = range.upperBound - range.lowerBound
        guard span > 0, unityValue > range.lowerBound, unityValue < range.upperBound else { return nil }
        return CGFloat((unityValue - range.lowerBound) / span)
    }

    private var isBoosted: Bool {
        guard let unityValue else { return false }
        return !isMuted && value > unityValue + 0.01
    }

    private var fillColor: Color {
        if isMuted || isDisabled {
            return Color.secondary.opacity(0.32)
        }
        if isBoosted {
            return Color.orange
        }
        return Color.accentColor
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fillWidth = max(trackHeight, normalizedValue * width)
            let meterWidth = CGFloat(min(max(meterLevel, 0), 1)) * width

            ZStack(alignment: .leading) {
                // Background track
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                // Subtle real-time VU meter glow behind fill
                if !isMuted && meterLevel > 0.01 {
                    Capsule()
                        .fill(Color.green.opacity(0.22))
                        .frame(width: max(trackHeight * 0.6, meterWidth))
                        .animation(.linear(duration: 0.06), value: meterLevel)
                }

                // Active volume fill
                Capsule()
                    .fill(fillColor.gradient)
                    .frame(width: value <= range.lowerBound + 0.001 ? 0 : fillWidth)

                // Unity 100% tick marker (for 0–200% app sliders)
                if let unityNorm = normalizedUnity {
                    Rectangle()
                        .fill(Color.primary.opacity(0.38))
                        .frame(width: 1.5, height: 8)
                        .offset(x: unityNorm * width - 0.75)
                }

                // Tactile thumb knob
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: isDragging ? 3 : 1.5, y: 1)
                    .frame(width: thumbWidth, height: thumbWidth)
                    .scaleEffect(isDragging ? 1.08 : 1.0)
                    .offset(x: thumbOffset(width: width))
                    .animation(.easeOut(duration: 0.12), value: isDragging)
            }
            .frame(height: trackHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard !isDisabled else { return }
                        isDragging = true
                        updateValue(forX: gesture.location.x, width: width)
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
            .onTapGesture(count: 2) {
                guard !isDisabled else { return }
                onReset?()
            }
        }
        .frame(height: trackHeight)
        .opacity(isDisabled ? 0.5 : 1.0)
        .accessibilityElement()
        .accessibilityValue("\(Int(round(value * 100)))%")
    }

    private func thumbOffset(width: CGFloat) -> CGFloat {
        let usable = max(width - thumbWidth - 2, 0)
        return 1 + normalizedValue * usable
    }

    private func updateValue(forX x: CGFloat, width: CGFloat) {
        let fraction = min(max(Float(x / max(width, 1)), 0.0), 1.0)
        let raw = range.lowerBound + fraction * (range.upperBound - range.lowerBound)

        // Gentle magnetic snap around 100% unity so returning to exact 100% feels effortless.
        if let unityValue, abs(raw - unityValue) < 0.035 {
            value = unityValue
        } else {
            value = raw
        }
    }
}
