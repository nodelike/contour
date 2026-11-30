import SwiftUI

struct PermissionBannerView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        BannerView(
            symbol: "exclamationmark.triangle.fill",
            message: "Audio Capture permission needed",
            tint: Theme.danger
        ) {
            Button("Open System Settings") {
                openURL(.audioCaptureSettings)
            }
            .buttonStyle(ChipButtonStyle(isProminent: true))
        }
    }
}
