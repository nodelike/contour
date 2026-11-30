import EQAppCore
import SwiftUI

/// The dB legend beside the faders, aligned with their travel.
struct FaderScaleView: View {
    private let marks: [Float] = [1, 0.5, 0, -0.5, -1].map { $0 * EQBands.gainRange.upperBound }

    var body: some View {
        GeometryReader { proxy in
            ForEach(marks, id: \.self) { mark in
                Text(mark, format: .number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(mark == 0 ? Theme.ink : Theme.inkMuted)
                    .frame(width: proxy.size.width, alignment: .leading)
                    .position(
                        x: proxy.size.width / 2,
                        y: FaderGeometry.y(
                            for: mark,
                            height: proxy.size.height,
                            thumbHeight: FaderTrackView.thumbSize.height
                        )
                    )
            }
        }
        // Matches the caption block under each fader.
        .padding(.bottom, EQSliderView.captionHeight + 4)
        .accessibilityHidden(true)
    }
}
