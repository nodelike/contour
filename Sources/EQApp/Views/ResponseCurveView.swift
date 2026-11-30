import EQAppCore
import SwiftUI

/// The live combined response with a gradient fill towards the 0 dB line.
struct ResponseCurveView: View {
    /// dB values evenly spaced across the plot width.
    let values: [Float]
    let isActive: Bool

    var body: some View {
        Canvas { context, size in
            let range = CGFloat(EQBands.gainRange.upperBound)
            let midY = size.height / 2

            func y(_ db: Float) -> CGFloat {
                let clamped = min(max(CGFloat(db), -range), range)
                return midY - clamped / range * (midY - 1)
            }

            let columns = EQBands.frequenciesHz.count
            for column in 0..<columns {
                let x = (CGFloat(column) + 0.5) * size.width / CGFloat(columns)
                let line = Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height))
                context.fill(line, with: .color(Theme.line.opacity(0.5)))
            }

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
                    Gradient(colors: [tint.opacity(Theme.lineOpacity), fill, tint.opacity(Theme.lineOpacity)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(curve, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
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
