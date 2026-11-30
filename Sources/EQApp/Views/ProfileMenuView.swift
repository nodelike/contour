import EQAppCore
import SwiftUI

/// Picks the profile bound to the current device and manages the list.
struct ProfileMenuView: View {
    @ObservedObject var controller: AudioController
    @Binding var overlay: PopoverOverlay?

    var body: some View {
        Menu {
            Picker("Profile", selection: $controller.activeProfileID) {
                ForEach(controller.profileStore.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .pickerStyle(.inline)

            Divider()
            Button("New Profile…", systemImage: "plus", action: showNewProfile)
            Button("Duplicate", systemImage: "plus.square.on.square", action: controller.duplicateActiveProfile)
            Button("Rename…", systemImage: "pencil", action: showRename)
                .disabled(controller.activeProfile.isProtected)

            Divider()
            Button("Reset to Flat", systemImage: "arrow.counterclockwise", action: controller.resetActiveProfile)
                .disabled(controller.activeProfile.isProtected)
            Button("Delete…", systemImage: "trash", role: .destructive, action: confirmDelete)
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

    private func showNewProfile() {
        overlay = .newProfile
    }

    private func showRename() {
        overlay = .renameProfile
    }

    private func confirmDelete() {
        overlay = .confirmDelete
    }
}
