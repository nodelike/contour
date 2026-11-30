import EQAppCore
import SwiftUI

struct ManualPreampView: View {
    @Binding var preampDb: Float

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: $preampDb, in: EQBands.manualPreampRange) {
                Text("Manual preamp")
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 128)

            Text("\(preampDb.signedDecibels) dB")
                .font(Theme.readout)
        }
        .frame(height: 15)
    }
}
