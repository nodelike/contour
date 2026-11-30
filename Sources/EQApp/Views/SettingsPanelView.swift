import AppKit
import EQAppCore
import SwiftUI

struct SettingsPanelView: View {
    @ObservedObject var controller: AudioController
    let dismiss: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Contour Settings")
                    .font(.headline)
                Spacer()
                Button("Done", action: dismiss)
                    .buttonStyle(ChipButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }

            SettingRowView(title: "Buffer size") {
                SegmentedPillView(
                    title: "Buffer size",
                    options: BufferFrames.allCases,
                    selection: Binding($controller.bufferFrames),
                    label: { "\($0.rawValue)" }
                )
            }

            SettingRowView(title: "Bandwidth") {
                SegmentedPillView(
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
                }
            }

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
                Button("Quit Contour", systemImage: "power", action: quit)
                    .buttonStyle(ChipButtonStyle())
            }
        }
    }

    private var problem: String? {
        if !controller.lastError.isEmpty { return controller.lastError }
        return controller.profileStore.persistenceError
    }

    private func quit() {
        NSApplication.shared.terminate(nil)
    }
}
