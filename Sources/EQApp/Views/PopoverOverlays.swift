import AppKit
import EQAppCore
import SwiftUI

/// Layers rendered inside the popover so sheets, alerts, and menus never dismiss the transient popover.
enum PopoverOverlay: Equatable {
    /// Dropdown anchored under the top bar's profile trigger, over the live popover.
    case profilePicker
    /// Centered panel over the dimmed, disabled popover.
    case panel(Panel)

    enum Panel: Equatable {
        case settings
        case newProfile
        case renameProfile
        case confirmDelete
    }

    var isPanel: Bool {
        self != .profilePicker
    }
}

/// Dims the popover and centers a panel over it. Escape or clicking the backdrop dismisses.
struct OverlayContainerView<Content: View>: View {
    let dismiss: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Button(action: dismiss) {
                Theme.bgDim.opacity(0.8)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close panel")

            content
                .padding(16)
                .frame(width: 320)
                .card(radius: 14)
                .shadow(color: Theme.shadow, radius: 24, y: 10)
        }
        .onExitCommand(perform: dismiss)
    }
}

// MARK: - Settings panel

struct SettingsPanelView: View {
    @ObservedObject var controller: AudioController
    @ObservedObject var updateController: UpdateController
    let dismiss: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ContourEQ Settings")
                    .font(.headline)
                Spacer()
                Button("Done", action: dismiss)
                    .buttonStyle(ChipButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }

            SettingRowView(title: "Buffer size") {
                SegmentedControlView(
                    title: "Buffer size",
                    options: BufferFrames.allCases,
                    selection: Binding($controller.bufferFrames),
                    label: { "\($0.rawValue)" }
                )
            }

            SettingRowView(title: "Bandwidth") {
                SegmentedControlView(
                    title: "Bandwidth of this profile",
                    options: BandwidthPreset.allCases,
                    selection: $controller.bandwidthPreset,
                    label: \.title
                )
            }

            Divider()
                .overlay(Theme.line)

            SettingRowView(title: "Engine") {
                Text(controller.engineStatus.title)
                    .font(Theme.label)
                    .foregroundStyle(controller.engineStatus.tint)
            }

            SettingRowView(title: "Audio Capture") {
                if controller.engineStatus == .noPermission {
                    Button("Open System Settings") {
                        openURL(.audioCaptureSettings)
                    }
                    .buttonStyle(ChipButtonStyle(isProminent: true))
                } else {
                    Text(controller.engineStatus == .running ? "Allowed" : "Not checked")
                        .font(Theme.label)
                        .foregroundStyle(controller.engineStatus == .running ? Theme.live : Theme.inkDim)
                }
            }

            Divider()
                .overlay(Theme.line)

            SettingRowView(title: "Automatic checks") {
                Toggle("Automatic checks", isOn: $updateController.automaticallyChecksForUpdates)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!updateController.isAvailable)
            }

            HStack(spacing: 8) {
                Text(updateController.versionDescription)
                    .font(Theme.readout)
                    .foregroundStyle(Theme.inkMuted)
                    .lineLimit(1)
                Spacer()
                Button("Check for Updates…", action: updateController.checkForUpdates)
                    .buttonStyle(ChipButtonStyle())
                    .disabled(!updateController.canCheckForUpdates)
                    .opacity(updateController.canCheckForUpdates ? 1 : 0.45)
                    .help(
                        updateController.isAvailable
                            ? "Check for a newer version of ContourEQ"
                            : "Updates are only available in bundled ContourEQ.app builds"
                    )
            }
            .frame(minHeight: 24)

            if let problem {
                Text(problem)
                    .font(Theme.label)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(3)
                    .help(problem)
            }

            HStack {
                if controller.engineStatus != .running {
                    Button("Restart Engine", systemImage: "arrow.clockwise", action: controller.restartEngine)
                        .buttonStyle(ChipButtonStyle())
                }
                Spacer()
                Button("Quit ContourEQ", systemImage: "power") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(ChipButtonStyle())
            }
        }
    }

    private var problem: String? {
        if !controller.lastError.isEmpty { return controller.lastError }
        return controller.profileStore.persistenceError
    }
}

private struct SettingRowView<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack {
            Text(title)
                .font(Theme.label)
                .foregroundStyle(Theme.inkDim)
            Spacer()
            content
                .frame(maxWidth: 180, alignment: .trailing)
        }
        .frame(minHeight: 24)
    }
}

// MARK: - Profile prompts

/// Prompt for creating or renaming a custom profile.
struct ProfileNameView: View {
    let title: String
    let actionTitle: String
    var initialName = ""
    let dismiss: () -> Void
    let submit: (String) -> Void

    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            TextField("Profile name", text: $name)
                .textFieldStyle(.plain)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .card(fill: Theme.bgDim, border: isFocused ? Theme.accLine : Theme.line, radius: Theme.controlRadius)
                .focused($isFocused)
                .onSubmit(commit)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .buttonStyle(ChipButtonStyle())
                Button(actionTitle, action: commit)
                    .buttonStyle(ChipButtonStyle(isProminent: true))
                    .disabled(trimmedName.isEmpty)
                    .opacity(trimmedName.isEmpty ? 0.5 : 1)
            }
        }
        .onAppear {
            name = initialName
            isFocused = true
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit() {
        guard !trimmedName.isEmpty else { return }
        submit(trimmedName)
        dismiss()
    }
}

struct DeleteProfileView: View {
    let profileName: String
    let delete: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete “\(profileName)”?")
                .font(.headline)
                .lineLimit(2)
            Text("This output switches to Flat. This can’t be undone.")
                .font(Theme.label)
                .foregroundStyle(Theme.inkDim)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .buttonStyle(ChipButtonStyle())
                Button("Delete", role: .destructive) {
                    delete()
                    dismiss()
                }
                .buttonStyle(ChipButtonStyle())
            }
        }
    }
}
