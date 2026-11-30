import EQAppCore
import SwiftUI

struct PopoverView: View {
    static let size = CGSize(width: 520, height: 480)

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
                    VirtualDeviceTipView(dismiss: controller.dismissVirtualDeviceTip)
                }

                EqualizerCardView(controller: controller, telemetry: controller.telemetry)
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
        .onChange(of: controller.activeProfile.id) {
            // Never carry a rename or delete prompt over after a device switch or external reload.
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

// MARK: - Top bar

private struct TopBarView: View {
    @ObservedObject var controller: AudioController
    @Binding var overlay: PopoverOverlay?

    var body: some View {
        HStack(spacing: Theme.spacing) {
            HStack(spacing: Theme.spacing) {
                DevicePillView(device: controller.currentDevice, status: controller.engineStatus)
                ProfileMenuView(controller: controller, overlay: $overlay)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("EQ", isOn: $controller.isEnabled)
                .toggleStyle(PowerToggleStyle())
                .fixedSize()
                .help(controller.isEnabled ? "Bypass the equalizer" : "Enable the equalizer")

            Button("Settings", systemImage: "gearshape") {
                overlay = .settings
            }
            .labelStyle(.iconOnly)
            .buttonStyle(ChipButtonStyle(height: 28, horizontalPadding: 0, cornerRadius: 8))
            .help("Settings")
        }
        .frame(height: 28)
    }
}

/// Active output device with a live engine status indicator.
private struct DevicePillView: View {
    let device: OutputDevice?
    let status: EngineStatus

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: device?.symbolName ?? "speaker.slash")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.inkDim)
            Text(device?.name ?? "No output")
                .font(Theme.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: statusSymbol)
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(status.tint)
                .shadow(color: status == .running ? Theme.live.opacity(0.8) : .clear, radius: 3)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.bgRaised, in: Capsule(style: .circular))
        .overlay {
            Capsule(style: .circular).strokeBorder(Theme.line)
        }
        .help("\(device?.name ?? "No output device") — \(status.title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Output device")
        .accessibilityValue("\(device?.name ?? "None"), engine \(status.title)")
    }

    private var statusSymbol: String {
        guard differentiateWithoutColor else { return "circle.fill" }
        return switch status {
        case .running: "circle.fill"
        case .stopped: "circle"
        case .recovering: "arrow.clockwise"
        case .noPermission, .error: "exclamationmark.triangle.fill"
        }
    }
}

/// Selects the profile bound to the current output device and manages custom profiles.
private struct ProfileMenuView: View {
    @ObservedObject var controller: AudioController
    @Binding var overlay: PopoverOverlay?

    var body: some View {
        Menu {
            Picker("Profile", selection: $controller.activeProfileID) {
                ForEach(controller.profileStore.builtInProfiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
                if !controller.profileStore.customProfiles.isEmpty {
                    Divider()
                    ForEach(controller.profileStore.customProfiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
            }
            .pickerStyle(.inline)

            Divider()
            Button("New Profile…", systemImage: "plus") { overlay = .newProfile }
            Button("Duplicate", systemImage: "plus.square.on.square", action: controller.duplicateActiveProfile)
            Button("Rename…", systemImage: "pencil") { overlay = .renameProfile }
                .disabled(controller.activeProfile.isProtected)

            Divider()
            Button("Reset to Flat", systemImage: "arrow.counterclockwise", action: controller.resetActiveProfile)
                .disabled(controller.activeProfile.isProtected)
            Button("Delete…", systemImage: "trash", role: .destructive) { overlay = .confirmDelete }
                .disabled(controller.activeProfile.isProtected)
        } label: {
            HStack(spacing: 6) {
                Text(controller.activeProfile.name)
                    .font(Theme.label)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.inkDim)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .card(radius: 8)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverHighlight(in: .rect(cornerRadius: 8))
        .accessibilityLabel("Profile")
        .accessibilityValue(controller.activeProfile.name)
        .help("Profile for this output device")
    }
}

// MARK: - Banners

private struct PermissionBannerView: View {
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

private struct VirtualDeviceTipView: View {
    let dismiss: () -> Void

    var body: some View {
        BannerView(
            symbol: "info.circle",
            message: "Using a virtual output — pick your hardware output in Sound Settings for lowest latency",
            tint: Theme.warn
        ) {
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
}

// MARK: - Equalizer card

/// Combined response plot aligned directly above the 10 vertical band faders.
private struct EqualizerCardView: View {
    private static let scaleWidth: Double = 26

    @ObservedObject var controller: AudioController
    let telemetry: TelemetryModel

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text("dB")
                    .font(Theme.micro)
                    .foregroundStyle(Theme.inkMuted)
                    .padding(.trailing, 4)
                    .frame(width: Self.scaleWidth, alignment: .trailing)
                    .accessibilityHidden(true)
                ResponseCurveView(values: controller.responseCurve, isActive: controller.isEnabled)
            }
            .frame(minHeight: 48, idealHeight: 66, maxHeight: 66)

            HStack(spacing: 0) {
                FaderScaleView()
                    .frame(width: Self.scaleWidth)
                ForEach(controller.activeProfile.bands) { band in
                    EQSliderView(
                        bandIndex: band.id,
                        label: band.label,
                        gainDb: band.gainDb,
                        isActive: controller.isEnabled,
                        telemetry: telemetry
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

// MARK: - Footer

/// Headroom controls on the left, live telemetry and peak meter on the right.
private struct FooterView: View {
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
                .frame(width: 192)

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

private struct ManualPreampView: View {
    @Binding var preampDb: Float

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: $preampDb, in: EQBands.manualPreampRange) {
                Text("Manual preamp")
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 126)

            Text("\(preampDb.signedDecibels) dB")
                .font(Theme.readout)
                .frame(minWidth: 58, alignment: .trailing)
        }
        .frame(height: 15)
    }
}

private struct PreampReadoutView: View {
    @ObservedObject var telemetry: TelemetryModel
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text("Preamp")
                .font(Theme.label)
                .foregroundStyle(Theme.inkMuted)
            Text(value)
                .font(Theme.readout)
                .foregroundStyle(isEnabled ? Theme.ink : Theme.inkDim)
        }
        .padding(.leading, 4)
        .frame(height: 15)
        .accessibilityElement(children: .combine)
    }

    private var value: String {
        if !isEnabled { return "Bypassed" }
        guard telemetry.value.sampleRate > 0 else { return "— dB" }
        return "\(telemetry.value.effectivePreampDb.signedDecibels) dB Auto"
    }
}
