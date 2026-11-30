import SwiftUI

struct VirtualDeviceTipView: View {
    let deviceName: String?
    let dismiss: () -> Void

    var body: some View {
        BannerView(symbol: "info.circle", message: message, tint: Theme.warn) {
            Button("Dismiss tip", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.inkDim)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
                .buttonStyle(.plain)
                .hoverHighlight(in: .rect(cornerRadius: 6))
        }
    }

    private var message: String {
        let target = deviceName.map { "raw \($0)" } ?? "your DAC directly"
        return "Routing through virtual device — select \(target) in Sound Settings for lowest latency"
    }
}
