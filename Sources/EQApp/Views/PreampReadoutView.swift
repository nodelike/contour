import EQAppCore
import SwiftUI

/// The preamp the engine is applying right now.
struct PreampReadoutView: View {
    @ObservedObject var telemetry: TelemetryModel
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text("Preamp")
                .font(Theme.label)
                .foregroundStyle(Theme.inkMuted)
            Text(value)
                .font(Theme.readout)
        }
        .padding(.leading, 4)
        .frame(height: 15)
        .accessibilityElement(children: .combine)
    }

    private var value: String {
        if !isEnabled { return "Bypassed" }
        // A zero sample rate means the engine hasn't produced a reading yet.
        guard telemetry.value.sampleRate > 0 else { return "— dB" }
        return "\(telemetry.value.effectivePreampDb.signedDecibels) dB Auto"
    }
}
