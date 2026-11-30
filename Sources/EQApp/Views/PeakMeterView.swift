import EQAppCore
import SwiftUI

/// Live sample rate, buffer size, and latency readout above the output peak meter.
struct TelemetryView: View {
    @ObservedObject var telemetry: TelemetryModel
    let status: EngineStatus

    var body: some View {
        VStack(alignment: .trailing, spacing: 7) {
            Text(summary)
                .font(Theme.readout)
                .foregroundStyle(Theme.inkDim)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Theme.bgDim, in: Capsule(style: .circular))
                .help(latencyHelp)

            PeakMeterView(
                inputPeakDb: telemetry.value.inputPeakDb,
                peakDb: telemetry.value.outputPeakDb,
                clippingPrevented: telemetry.value.clippingPrevented
            )
            .frame(width: 180, height: 6)
        }
    }

    private var summary: String {
        let value = telemetry.value
        guard status == .running, value.sampleRate > 0 else { return status.idleSummary }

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

/// Horizontal output peak meter with a safety-ceiling indicator lamp.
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

                // Subtle -3 dBFS threshold hairline.
                context.fill(
                    Path(CGRect(x: hot, y: 0, width: 1, height: size.height)),
                    with: .color(Theme.bg.opacity(0.6))
                )
            }

            Circle()
                .fill(clippingPrevented ? Theme.warn : Theme.line)
                .shadow(color: clippingPrevented ? Theme.warn.opacity(0.75) : .clear, radius: 3)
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
