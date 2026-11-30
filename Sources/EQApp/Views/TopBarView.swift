import EQAppCore
import SwiftUI

struct TopBarView: View {
    @ObservedObject var controller: AudioController
    @Binding var overlay: PopoverOverlay?

    var body: some View {
        HStack(spacing: Theme.spacing) {
            // The names share whatever the fixed controls leave, truncating only when they must.
            HStack(spacing: Theme.spacing) {
                DevicePillView(device: controller.currentDevice, status: controller.engineStatus)
                ProfileMenuView(controller: controller, overlay: $overlay)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("EQ", isOn: $controller.isEnabled)
                .toggleStyle(PowerToggleStyle())
                .fixedSize()
                .help(controller.isEnabled ? "Bypass the equalizer" : "Enable the equalizer")

            Button("Settings", systemImage: "gearshape", action: showSettings)
                .labelStyle(.iconOnly)
                .buttonStyle(ChipButtonStyle())
                .help("Settings")
        }
        .frame(height: 28)
    }

    private func showSettings() {
        overlay = .settings
    }
}
