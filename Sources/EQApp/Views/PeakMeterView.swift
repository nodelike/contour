import SwiftUI

/// A horizontal output meter with a lamp for transients caught by the safety ceiling.
struct PeakMeterView: View {
    private static let floorDb: Float = -60
    private static let hotDb: Float = -3
    private static let clipDb: Float = 0

    let inputPeakDb: Float
    let peakDb: Float
    let clippingPrevented: Bool

    var body: some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
                context.fill(track, with: .color(Theme.bgDim))
                context.clip(to: track)

                let level = CGFloat(min(max((peakDb - Self.floorDb) / -Self.floorDb, 0), 1)) * size.width
                let hot = CGFloat((Self.hotDb - Self.floorDb) / -Self.floorDb) * size.width
                context.fill(
                    Path(CGRect(x: 0, y: 0, width: min(level, hot), height: size.height)),
                    with: .color(Theme.live)
                )
                if level > hot {
                    context.fill(
                        Path(CGRect(x: hot, y: 0, width: level - hot, height: size.height)),
                        with: .color(peakDb >= Self.clipDb ? Theme.danger : Theme.warn)
                    )
                }
            }

            Circle()
                .fill(clippingPrevented ? Theme.warn : Theme.line)
                .frame(width: 6, height: 6)
        }
        .help(helpText)
        .accessibilityElement()
        .accessibilityLabel("Output peak")
        .accessibilityValue(accessibilityText)
    }

    private var helpText: String {
        if clippingPrevented { return "Safety ceiling caught a transient" }
        return "Peak level — in: \(level(inputPeakDb)), out: \(level(peakDb))"
    }

    private var accessibilityText: String {
        clippingPrevented ? "\(level(peakDb)), clipping prevented" : level(peakDb)
    }

    private func level(_ db: Float) -> String {
        db <= Self.floorDb ? "silent" : "\(db.signedDecibels) dBFS"
    }
}
