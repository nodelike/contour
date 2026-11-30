import SwiftUI

struct SettingRowView<Content: View>: View {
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
