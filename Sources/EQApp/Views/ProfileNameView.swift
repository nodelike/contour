import SwiftUI

/// Asks for a profile name, for both creating and renaming.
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
                .card(fill: Theme.bgDim, border: isFocused ? Theme.accLine : Theme.line, radius: 6)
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
