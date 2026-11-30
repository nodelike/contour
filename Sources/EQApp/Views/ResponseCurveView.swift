import EQAppCore
import SwiftUI

/// Live combined EQ response plot with an Aura Noir violet curve and soft gradient fill.
struct ResponseCurveView: View {
    /// dB values evenly spaced across the plot width, aligned with the 10 fader columns.
    let values: [Float]
    let isActive: Bool

    var body: some View {
        Canvas { context, size in
            let range = CGFloat(EQBands.gainRange.upperBound)
            let midY = size.height / 2

            func y(_ db: Float) -> CGFloat {
                let clamped = min(max(CGFloat(db), -range), range)
                return midY - clamped / range * (midY - 2)
            }

            // Subtle vertical column guides aligned with each fader center.
            let columns = EQBands.count
            for column in 0..<columns {
                let x = (CGFloat(column) + 0.5) * size.width / CGFloat(columns)
                let line = Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height))
                context.fill(line, with: .color(Theme.line.opacity(0.45)))
            }

            // Subtle ±12 dB horizontal reference hairlines.
            for refDb: Float in [12, -12] {
                let line = Path(CGRect(x: 0, y: y(refDb) - 0.5, width: size.width, height: 1))
                context.fill(line, with: .color(Theme.line.opacity(0.35)))
            }

            // 0 dB center axis.
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: midY))
            zero.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(zero, with: .color(Theme.accLine), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            guard values.count > 1 else { return }
            var curve = Path()
            for (index, db) in values.enumerated() {
                let point = CGPoint(x: CGFloat(index) / CGFloat(values.count - 1) * size.width, y: y(db))
                if index == 0 {
                    curve.move(to: point)
                } else {
                    curve.addLine(to: point)
                }
            }

            let tint = isActive ? Theme.acc : Theme.inkMuted
            let fill = tint.opacity(Theme.dimOpacity)
            var area = curve
            area.addLine(to: CGPoint(x: size.width, y: midY))
            area.addLine(to: CGPoint(x: 0, y: midY))
            area.closeSubpath()
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [
                        tint.opacity(Theme.lineOpacity),
                        tint.opacity(Theme.dimOpacity),
                        tint.opacity(Theme.lineOpacity),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )

            context.drawLayer { layer in
                if isActive {
                    layer.addFilter(.shadow(color: Theme.acc.opacity(0.55), radius: 4))
                }
                layer.stroke(
                    curve,
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .background(Theme.bgDim, in: .rect(cornerRadius: 6))
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel("Frequency response")
        .accessibilityValue(summary)
    }

    private var summary: String {
        guard let low = values.min(), let high = values.max() else { return "Unavailable" }
        return "From \(low.signedDecibels) to \(high.signedDecibels) decibels"
    }
}
