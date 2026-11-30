import SwiftUI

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
