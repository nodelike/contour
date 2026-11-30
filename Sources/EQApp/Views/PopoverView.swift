import EQAppCore
import SwiftUI

struct PopoverView: View {
    static let size = CGSize(width: 520, height: 480)

    @ObservedObject var controller: AudioController
    @ObservedObject var updateController: UpdateController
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
            .disabled(overlay?.isPanel == true)
            .accessibilityHidden(overlay != nil)

            if case .panel(let panel) = overlay {
                OverlayContainerView(dismiss: dismissOverlay) {
                    switch panel {
                    case .settings:
                        SettingsPanelView(
                            controller: controller,
                            updateController: updateController,
                            dismiss: dismissOverlay
                        )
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
        .profilePicker(controller: controller, overlay: $overlay)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .tint(Theme.acc)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: overlay)
        .onChange(of: controller.activeProfile.id) {
            // Never carry a rename or delete prompt over after a device switch or external reload.
            if overlay == .panel(.renameProfile) || overlay == .panel(.confirmDelete) {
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
            // Signal path as one joined control: the live output, then the profile it plays through.
            HStack(spacing: 0) {
                DeviceIndicatorView(device: controller.currentDevice, status: controller.engineStatus)
                Theme.line.frame(width: 1)
                ProfileTriggerView(name: controller.activeProfile.name, isOpen: overlay == .profilePicker) {
                    overlay = .profilePicker
                }
            }
            .card(radius: Theme.controlRadius)

            Toggle("EQ", isOn: $controller.isEnabled)
                .toggleStyle(PowerToggleStyle())
                .fixedSize()
                .help(controller.isEnabled ? "Bypass the equalizer" : "Enable the equalizer")

            Button("Settings", systemImage: "gearshape") {
                overlay = .panel(.settings)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(ChipButtonStyle(height: Theme.controlHeight, horizontalPadding: 0))
            .help("Settings")
        }
        .frame(height: Theme.controlHeight)
    }
}

/// Active output device led by a live engine status lamp.
private struct DeviceIndicatorView: View {
    private static let maxWidth: Double = 200

    let device: OutputDevice?
    let status: EngineStatus

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: statusSymbol)
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(status.tint)
                .shadow(color: status == .running ? Theme.live.opacity(0.8) : .clear, radius: 3)
            Image(systemName: device?.symbolName ?? "speaker.slash")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.inkDim)
            Text(device?.name ?? "No output")
                .font(Theme.title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: Self.maxWidth, maxHeight: .infinity)
        .fixedSize(horizontal: true, vertical: false)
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

/// Shows the profile bound to the current output device and opens the profile picker beneath itself.
private struct ProfileTriggerView: View {
    private static let shape = UnevenRoundedRectangle(
        bottomTrailingRadius: Theme.controlRadius,
        topTrailingRadius: Theme.controlRadius
    )

    let name: String
    let isOpen: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Text(name)
                    .font(Theme.label)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(isOpen ? Theme.acc : Theme.inkDim)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isOpen ? Theme.hl : .clear, in: Self.shape)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverHighlight(in: Self.shape)
        .anchorPreference(key: ProfileTriggerBoundsKey.self, value: .bounds) { $0 }
        .accessibilityLabel("Profile")
        .accessibilityValue(name)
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
                .buttonStyle(IconButtonStyle())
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

/// Console strip: headroom mode, preamp, and live output telemetry in hairline-divided modules.
private struct FooterView: View {
    @ObservedObject var controller: AudioController
    let telemetry: TelemetryModel

    var body: some View {
        HStack(spacing: 0) {
            ConsoleModuleView {
                Text("Headroom").caption()
            } control: {
                SegmentedControlView(
                    title: "Headroom",
                    options: HeadroomMode.allCases,
                    selection: Binding($controller.headroomMode),
                    label: \.title,
                    accent: controller.headroomMode.tint
                )
            }
            .frame(width: 166)

            Theme.line.frame(width: 1)

            if controller.headroomMode == .manual {
                ManualPreampView(preampDb: $controller.manualPreampDb, isActive: controller.isEnabled)
            } else {
                AutoPreampView(
                    telemetry: telemetry,
                    mode: controller.headroomMode,
                    isEnabled: controller.isEnabled
                )
            }

            Theme.line.frame(width: 1)

            TelemetryView(telemetry: telemetry, status: controller.engineStatus)
                .frame(width: 170)
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
    }
}

// MARK: - Preamp module

/// Manual mode: a precision fader under the chosen preamp readout.
private struct ManualPreampView: View {
    @Binding var preampDb: Float
    let isActive: Bool

    var body: some View {
        ConsoleModuleView {
            PreampCaptionView(readout: "\(preampDb.signedDecibels) dB", isDimmed: !isActive)
        } control: {
            PreampFaderView(valueDb: $preampDb, isActive: isActive)
        }
    }
}

/// Clean and Punch: the same scale as a read-only gauge of the preamp the engine is applying.
private struct AutoPreampView: View {
    @ObservedObject var telemetry: TelemetryModel
    let mode: HeadroomMode
    let isEnabled: Bool

    var body: some View {
        ConsoleModuleView {
            PreampCaptionView(readout: readout, isDimmed: appliedDb == nil)
        } control: {
            PreampTrackView(valueDb: appliedDb, tint: mode.tint)
        }
        .help("\(mode.title) sets the preamp automatically. Choose Manual to set it yourself.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preamp")
        .accessibilityValue(appliedDb == nil ? readout : "\(readout), automatic")
    }

    /// `nil` while bypassed or before the engine reports a stream.
    private var appliedDb: Float? {
        isEnabled && telemetry.value.sampleRate > 0 ? telemetry.value.effectivePreampDb : nil
    }

    private var readout: String {
        if !isEnabled { return "Bypassed" }
        return appliedDb.map { "\($0.signedDecibels) dB" } ?? "— dB"
    }
}

private struct PreampCaptionView: View {
    let readout: String
    let isDimmed: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text("Preamp").caption()
            Text(readout)
                .font(Theme.readout)
                .foregroundStyle(isDimmed ? Theme.inkDim : Theme.ink)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Horizontal preamp scale mirroring the band faders: recessed groove, 6 dB ticks, and an excursion
/// bar from 0 dB that ends in a fader cap (Manual) or a slim needle (automatic modes).
private struct PreampTrackView: View {
    nonisolated static let capSize = CGSize(width: 12, height: 16)
    private static let tickStepDb: Float = 6

    /// `nil` draws the idle scale with no excursion.
    let valueDb: Float?
    let tint: Color
    var isActive = true
    var showsCap = false
    var isHighlighted = false

    var body: some View {
        Canvas { context, size in
            let range = EQBands.manualPreampRange
            let midY = size.height / 2
            func x(_ db: Float) -> Double {
                let clamped = min(max(db, range.lowerBound), range.upperBound)
                let fraction = Double((clamped - range.lowerBound) / (range.upperBound - range.lowerBound))
                // Half-point snapping keeps ticks and the cap on Retina pixel boundaries.
                return Self.capSize.width / 2 + (fraction * (size.width - Self.capSize.width) * 2).rounded() / 2
            }
            func bar(from minX: Double, to maxX: Double, height: Double) -> CGRect {
                CGRect(x: minX, y: midY - height / 2, width: maxX - minX, height: height)
            }

            // Calibration ticks every 6 dB, with a taller accent tick at 0 dB.
            for db in stride(from: range.lowerBound, through: range.upperBound, by: Self.tickStepDb) {
                let tick = bar(from: x(db) - 0.5, to: x(db) + 0.5, height: db == 0 ? 14 : 8)
                context.fill(Path(tick), with: .color(db == 0 ? Theme.accLine : Theme.line))
            }

            let groove = bar(from: x(range.lowerBound), to: x(range.upperBound), height: 3)
            context.fill(Path(roundedRect: groove, cornerRadius: 1.5), with: .color(Theme.bgDim))

            guard let valueDb else { return }
            let position = x(valueDb)
            let excursion = bar(from: min(x(0), position), to: max(x(0), position), height: 3)
            context.fill(
                Path(roundedRect: excursion, cornerRadius: 1.5),
                with: .color(isActive ? tint.opacity(isHighlighted ? 0.72 : 0.55) : Theme.line)
            )

            let indicatorHeight: Double = showsCap ? Self.capSize.height - 8 : 10
            if showsCap {
                // Fader cap matching the band faders: drop shadow, crisp border, illuminated index line.
                let cap = bar(
                    from: position - Self.capSize.width / 2,
                    to: position + Self.capSize.width / 2,
                    height: Self.capSize.height
                )
                let capPath = Path(roundedRect: cap, cornerRadius: 4)
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: Theme.shadow, radius: 3, y: 2))
                    layer.fill(capPath, with: .color(Theme.bgRaised))
                }
                let border = isHighlighted
                    ? (isActive ? Theme.accLine : Theme.inkMuted.opacity(0.8))
                    : Theme.inkMuted.opacity(0.45)
                context.stroke(capPath, with: .color(border), lineWidth: 1)
            }
            context.drawLayer { layer in
                if isActive {
                    layer.addFilter(.shadow(color: tint.opacity(isHighlighted ? 1 : 0.85), radius: isHighlighted ? 4 : 3))
                }
                layer.fill(
                    Path(roundedRect: bar(from: position - 1, to: position + 1, height: indicatorHeight), cornerRadius: 1),
                    with: .color(isActive ? tint : Theme.inkMuted)
                )
            }
        }
    }
}

/// Manual preamp fader. Drag to adjust (hold Option for 0.1× fine control), nudge with the arrow keys,
/// or double-click to reset to 0 dB.
private struct PreampFaderView: View {
    private static let fineFactor: Float = 0.1
    private static let keyStepDb: Float = 0.5

    @Binding var valueDb: Float
    let isActive: Bool

    @State private var isHovered = false
    /// Unrounded position of the drag in progress, so slow Option drags move smoothly below 0.1 dB.
    @State private var drag: (valueDb: Float, x: CGFloat)?

    var body: some View {
        GeometryReader { proxy in
            PreampTrackView(
                valueDb: valueDb,
                tint: Theme.acc,
                isActive: isActive,
                showsCap: true,
                isHighlighted: isHovered || drag != nil
            )
            .contentShape(.rect)
            .gesture(dragGesture(travel: proxy.size.width - PreampTrackView.capSize.width))
            .simultaneousGesture(TapGesture(count: 2).onEnded { commit(0) })
        }
        .onHover { isHovered = $0 }
        .pointerStyle(.columnResize)
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow], phases: [.down, .repeat]) { press in
            let step = press.modifiers.contains(.option) ? Self.keyStepDb * Self.fineFactor : Self.keyStepDb
            let isDecrement = press.key == .leftArrow || press.key == .downArrow
            commit(valueDb + (isDecrement ? -step : step))
            return .handled
        }
        .help("Manual preamp: drag or use the arrow keys. Option for fine steps, double-click to reset.")
        .accessibilityElement()
        .accessibilityLabel("Manual preamp")
        .accessibilityValue("\(valueDb.signedDecibels) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: commit(valueDb + Self.keyStepDb)
            case .decrement: commit(valueDb - Self.keyStepDb)
            @unknown default: break
            }
        }
    }

    private func dragGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard travel > 0 else { return }
                let previous = drag ?? (valueDb, gesture.startLocation.x)
                let range = EQBands.manualPreampRange
                let fine = NSEvent.modifierFlags.contains(.option) ? Self.fineFactor : 1
                let delta = Float((gesture.location.x - previous.x) / travel) * (range.upperBound - range.lowerBound)
                let value = min(max(previous.valueDb + delta * fine, range.lowerBound), range.upperBound)
                drag = (value, gesture.location.x)
                commit(value)
            }
            .onEnded { _ in
                drag = nil
            }
    }

    /// Writes `value` snapped to 0.1 dB and clamped to the manual preamp range.
    private func commit(_ value: Float) {
        let range = EQBands.manualPreampRange
        let stepped = (min(max(value, range.lowerBound), range.upperBound) * 10).rounded() / 10
        let normalized = stepped == 0 ? 0 : stepped
        if normalized != valueDb {
            valueDb = normalized
        }
    }
}
