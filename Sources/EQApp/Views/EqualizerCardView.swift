import EQAppCore
import SwiftUI

/// The response curve and faders, sharing one set of horizontal columns.
struct EqualizerCardView: View {
    static let scaleWidth: Double = 24

    @ObservedObject var controller: AudioController

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text("dB")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.inkMuted)
                    .frame(width: Self.scaleWidth, alignment: .leading)
                    .accessibilityHidden(true)
                ResponseCurveView(values: controller.responseCurve, isActive: controller.isEnabled)
            }
            .frame(minHeight: 48, idealHeight: 66, maxHeight: 66)

            HStack(spacing: 0) {
                FaderScaleView()
                    .frame(width: Self.scaleWidth)
                ForEach(controller.activeProfile.bands) { band in
                    EQSliderView(
                        label: band.label,
                        gainDb: band.gainDb,
                        isActive: controller.isEnabled
                    ) { gain in
                        controller.setGain(gain, band: band.id)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .card()
    }
}
