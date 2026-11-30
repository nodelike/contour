import EQAppCore
import SwiftUI

/// Headroom control on the left, live engine readings on the right.
struct FooterView: View {
    @ObservedObject var controller: AudioController
    let telemetry: TelemetryModel

    var body: some View {
        HStack(alignment: .center, spacing: Theme.spacing) {
            VStack(alignment: .leading, spacing: 5) {
                SegmentedPillView(
                    title: "Headroom",
                    options: HeadroomMode.allCases,
                    selection: Binding($controller.headroomMode),
                    label: \.title,
                    accent: controller.headroomMode.tint
                )
                .frame(width: 190)

                if controller.headroomMode == .manual {
                    ManualPreampView(preampDb: $controller.manualPreampDb)
                } else {
                    PreampReadoutView(telemetry: telemetry, isEnabled: controller.isEnabled)
                }
            }
            .frame(height: 44, alignment: .top)

            Spacer(minLength: Theme.spacing)

            TelemetryView(telemetry: telemetry, status: controller.engineStatus)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .card()
    }
}
