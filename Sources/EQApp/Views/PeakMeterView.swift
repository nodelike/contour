import EQAppCore
import SwiftUI

/// Output module of the console strip: stream readout above the output peak meter.
struct TelemetryView: View {
    @ObservedObject var telemetry: TelemetryModel
    let status: EngineStatus

    var body: some View {
        ConsoleModuleView {
            Text(summary)
                .font(Theme.micro)
                .foregroundStyle(isStreaming || status == .running ? Theme.inkDim : status.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .help(latencyHelp)
        } control: {
            PeakMeterView(
                inputPeakDb: telemetry.value.inputPeakDb,
                peakDb: telemetry.value.outputPeakDb,
                clippingPrevented: telemetry.value.clippingPrevented
            )
        }
    }

    private var isStreaming: Bool {
        status == .running && telemetry.value.sampleRate > 0
    }

    private var summary: String {
        guard isStreaming else { return status.idleSummary }

        let value = telemetry.value
        let rate = (value.sampleRate / 1_000).formatted(.number.precision(.fractionLength(0...1)))
        let latency = value.totalLatencyMs.formatted(.number.precision(.fractionLength(1)))
        return "\(rate) kHz · \(value.bufferFrames) smp · \(latency) ms"
    }

    private var latencyHelp: String {
        guard status == .running else { return status.title }
        let output = telemetry.value.outputLatencyMs.formatted(.number.precision(.fractionLength(1)))
        return "Estimated total latency. Output stage: \(output) ms"
    }
}

/// Output peak meter: 12 dB blocks over a dBFS scale, a peak-hold tick, and a ceiling segment
/// at the right end that lights when the safety ceiling catches a transient or the output clips.
struct PeakMeterView: View {
    private nonisolated static let floorDb: Float = -60
    private nonisolated static let hotDb: Float = -3
    private nonisolated static let clipDb: Float = 0
    private nonisolated static let blockDb: Float = 12
    private static let holdDuration: Duration = .seconds(1.5)

    private nonisolated static let barTop: Double = 2
    private nonisolated static let barHeight: Double = 6
    private nonisolated static let ceilingWidth: Double = 9
    private nonisolated static let ceilingGap: Double = 2
    private nonisolated static let scaleFont = Font.system(size: 7.5, weight: .medium, design: .monospaced)

    let inputPeakDb: Float
    let peakDb: Float
    let clippingPrevented: Bool

    /// Highest recent output peak, kept visible after the bar falls away.
    @State private var hold: PeakHold?

    var body: some View {
        Canvas { context, size in
            let barWidth = size.width - Self.ceilingWidth - Self.ceilingGap
            func x(_ db: Float) -> Double {
                let fraction = Double(min(max((db - Self.floorDb) / (Self.clipDb - Self.floorDb), 0), 1))
                // Half-point snapping keeps every block edge on a Retina pixel boundary.
                return (fraction * barWidth * 2).rounded() / 2
            }
            func bar(from minX: Double, to maxX: Double) -> CGRect {
                CGRect(x: minX, y: Self.barTop, width: max(maxX - minX, 0), height: Self.barHeight)
            }

            var blocks = Path()
            for start in stride(from: Self.floorDb, to: Self.clipDb, by: Self.blockDb) {
                let end = start + Self.blockDb
                let block = bar(
                    from: x(start) + (start > Self.floorDb ? 0.5 : 0),
                    to: x(end) - (end < Self.clipDb ? 0.5 : 0)
                )
                blocks.addRoundedRect(in: block, cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(blocks, with: .color(Theme.bgDim))

            context.drawLayer { layer in
                layer.clip(to: blocks)
                layer.fill(Path(bar(from: 0, to: min(x(peakDb), x(Self.hotDb)))), with: .color(Theme.live))
                if peakDb > Self.hotDb {
                    layer.fill(
                        Path(bar(from: x(Self.hotDb), to: x(peakDb))),
                        with: .color(peakDb >= Self.clipDb ? Theme.danger : Theme.warn)
                    )
                }
            }

            if let hold, hold.db > peakDb, hold.db > Self.floorDb {
                let tick = bar(from: x(hold.db) - 1.5, to: x(hold.db))
                context.fill(Path(tick), with: .color(hold.db > Self.hotDb ? Theme.warn : Theme.ink))
            }

            let ceiling = Path(
                roundedRect: bar(from: barWidth + Self.ceilingGap, to: size.width),
                cornerSize: CGSize(width: 1, height: 1)
            )
            if let ceilingTint {
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: ceilingTint.opacity(0.75), radius: 3))
                    layer.fill(ceiling, with: .color(ceilingTint))
                }
            } else {
                context.fill(ceiling, with: .color(Theme.bgDim))
            }

            let scaleTop = Self.barTop + Self.barHeight + 3
            func mark(_ text: String, at x: Double, anchor: UnitPoint) {
                let label = Text(text).font(Self.scaleFont).foregroundStyle(Theme.inkMuted)
                context.draw(context.resolve(label), at: CGPoint(x: x, y: scaleTop), anchor: anchor)
            }
            mark("dB", at: 0, anchor: .topLeading)
            for db in stride(from: Self.floorDb + Self.blockDb, through: Self.clipDb, by: Self.blockDb) {
                mark(db.formatted(.number.precision(.fractionLength(0))), at: x(db), anchor: .top)
            }
        }
        .onChange(of: peakDb, initial: true) { _, peak in
            latch(peak)
        }
        .task(id: hold?.expires) {
            guard let expires = hold?.expires else { return }
            try? await Task.sleep(until: expires, clock: .continuous)
            if !Task.isCancelled {
                hold = nil
            }
        }
        .help(helpText)
        .accessibilityElement()
        .accessibilityLabel("Output peak")
        .accessibilityValue(accessibilityText)
    }

    /// `nil` while the ceiling segment is dark.
    private var ceilingTint: Color? {
        if peakDb >= Self.clipDb { return Theme.danger }
        return clippingPrevented ? Theme.warn : nil
    }

    /// Latches a new maximum, or restarts from the current level once the previous hold expires.
    private func latch(_ peak: Float) {
        let now = ContinuousClock.now
        if let hold, peak < hold.db, now < hold.expires { return }
        hold = peak > Self.floorDb ? PeakHold(db: peak, expires: now + Self.holdDuration) : nil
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

private struct PeakHold {
    let db: Float
    let expires: ContinuousClock.Instant
}
