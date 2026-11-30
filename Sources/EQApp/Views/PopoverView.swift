import EQAppCore
import SwiftUI

struct PopoverView: View {
    static let size = CGSize(width: 520, height: 380)

    @ObservedObject var controller: AudioController
    @State private var overlay: PopoverOverlay?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            VStack(spacing: Theme.spacing) {
                TopBarView(controller: controller, overlay: $overlay)

                if controller.engineStatus == .noPermission {
                    PermissionBannerView()
                } else if controller.showsVirtualDeviceTip {
                    VirtualDeviceTipView(
                        deviceName: controller.preferredPhysicalDeviceName,
                        dismiss: controller.dismissVirtualDeviceTip
                    )
                }

                EqualizerCardView(controller: controller)
                FooterView(controller: controller, telemetry: controller.telemetry)
            }
            .padding(Theme.padding)
            .disabled(overlay != nil)
            .accessibilityHidden(overlay != nil)

            if let overlay {
                OverlayContainerView(dismiss: dismissOverlay) {
                    switch overlay {
                    case .settings:
                        SettingsPanelView(controller: controller, dismiss: dismissOverlay)
                    case .newProfile:
                        ProfileNameView(title: "New Profile", actionTitle: "Create", dismiss: dismissOverlay) {
                            controller.createProfile(named: $0)
                        }
                    case .renameProfile:
                        ProfileNameView(
                            title: "Rename Profile",
                            actionTitle: "Rename",
                            initialName: controller.activeProfile.name,
                            dismiss: dismissOverlay
                        ) {
                            controller.renameActiveProfile(to: $0)
                        }
                    case .confirmDelete:
                        DeleteProfileView(
                            profileName: controller.activeProfile.name,
                            delete: controller.deleteActiveProfile,
                            dismiss: dismissOverlay
                        )
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .tint(Theme.acc)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: overlay)
        .onChange(of: controller.currentDevice?.uid) {
            // A rename or delete prompt must not carry over to another device's profile.
            if overlay == .renameProfile || overlay == .confirmDelete {
                overlay = nil
            }
        }
        .onChange(of: controller.isPopoverVisible) { _, visible in
            if !visible {
                overlay = nil
            }
        }
    }

    private func dismissOverlay() {
        overlay = nil
    }
}
