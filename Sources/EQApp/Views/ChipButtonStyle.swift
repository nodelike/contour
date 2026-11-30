import SwiftUI

/// A small bordered button used for secondary and primary actions.
struct ChipButtonStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label)
            .foregroundStyle(foreground(for: configuration.role))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .card(
                fill: isProminent ? Theme.accDim : Theme.bgRaised,
                border: isProminent ? Theme.accLine : Theme.line,
                radius: 6
            )
            .hoverHighlight(in: .rect(cornerRadius: 6))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
    }

    private func foreground(for role: ButtonRole?) -> Color {
        if role == .destructive { return Theme.danger }
        return isProminent ? Theme.acc : Theme.ink
    }
}
