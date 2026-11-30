import SwiftUI

/// Dims the popover and centres a panel over it. Escape or a click outside dismisses.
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
