import EQAppCore
import SwiftUI

/// One band: a vertical fader with its value and frequency underneath.
///
/// Drag to adjust (hold Option for fine steps), scroll to nudge, double-click to reset.
struct EQSliderView: View {
    static let captionHeight: Double = 30

    let label: String
    let gainDb: Float
    let isActive: Bool
    let setGain: (Float) -> Void

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                FaderTrackView(gainDb: gainDb, isActive: isActive)
                    .overlay {
                        FaderInputView(
                            gainDb: gainDb,
                            travel: proxy.size.height - FaderTrackView.thumbSize.height,
                            setGain: setGain
                        )
                    }
            }

            VStack(spacing: 1) {
                Text(gainDb.signedDecibels)
                    .font(Theme.readout)
                    .foregroundStyle(valueColor)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Theme.inkDim)
            }
            .lineLimit(1)
            .frame(height: Self.captionHeight)
        }
        .help("\(label): drag, scroll, or double-click to reset. Option for fine steps.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(gainDb.signedDecibels) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setGain(gainDb + 0.5)
            case .decrement: setGain(gainDb - 0.5)
            @unknown default: break
            }
        }
    }

    private var valueColor: Color {
        isActive && gainDb != 0 ? Theme.ink : Theme.inkDim
    }
}
