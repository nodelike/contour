import EQAppCore
import SwiftUI

/// Draws a fader's tick marks, groove, level fill and thumb.
struct FaderTrackView: View {
    nonisolated static let thumbSize = CGSize(width: 26, height: 14)
    static let tickStepDb: Float = 6

    let gainDb: Float
    let isActive: Bool

    var body: some View {
        Canvas { context, size in
            let midX = size.width / 2
            func y(_ db: Float) -> Double {
                FaderGeometry.y(for: db, height: size.height, thumbHeight: Self.thumbSize.height)
            }

            for db in stride(from: EQBands.gainRange.lowerBound, through: EQBands.gainRange.upperBound, by: Self.tickStepDb) {
                let isZero = db == 0
                let width: Double = isZero ? 30 : 16
                let tick = CGRect(x: midX - width / 2, y: y(db) - 0.5, width: width, height: 1)
                context.fill(Path(tick), with: .color(isZero ? Theme.accLine : Theme.line))
            }

            let top = y(EQBands.gainRange.upperBound)
            let bottom = y(EQBands.gainRange.lowerBound)
            let groove = CGRect(x: midX - 1.5, y: top, width: 3, height: bottom - top)
            context.fill(Path(roundedRect: groove, cornerRadius: 1.5), with: .color(Theme.bgDim))

            let level = CGRect(x: midX - 1.5, y: min(y(0), y(gainDb)), width: 3, height: abs(y(gainDb) - y(0)))
            context.fill(Path(level), with: .color(isActive ? Theme.acc.opacity(0.55) : Theme.line))

            let thumb = CGRect(
                x: midX - Self.thumbSize.width / 2,
                y: y(gainDb) - Self.thumbSize.height / 2,
                width: Self.thumbSize.width,
                height: Self.thumbSize.height
            )
            let thumbPath = Path(roundedRect: thumb, cornerRadius: 4)
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: Theme.shadow, radius: 3, y: 2))
                layer.fill(thumbPath, with: .color(Theme.bgRaised))
            }
            context.stroke(thumbPath, with: .color(Theme.inkMuted.opacity(0.5)))

            let centerLine = CGRect(x: thumb.minX + 5, y: thumb.midY - 1, width: thumb.width - 10, height: 2)
            context.drawLayer { layer in
                if isActive {
                    layer.addFilter(.shadow(color: Theme.acc.opacity(0.9), radius: 3))
                }
                layer.fill(
                    Path(roundedRect: centerLine, cornerRadius: 1),
                    with: .color(isActive ? Theme.acc : Theme.inkMuted)
                )
            }
        }
    }
}
