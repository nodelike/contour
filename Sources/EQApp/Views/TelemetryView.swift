import EQAppCore
import SwiftUI

/// Sample rate, buffer and latency above the output peak meter.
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
