import SwiftUI

/// A pill that lights up while the EQ is in the signal path.
struct PowerToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "power")
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityHidden(true)
                configuration.label
                    .font(Theme.title)
                Text(configuration.isOn ? "On" : "Off")
                    .font(Theme.label)
                    .opacity(0.75)
                    .frame(width: 20, alignment: .leading)
            }
            .foregroundStyle(configuration.isOn ? Theme.acc : Theme.inkDim)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(configuration.isOn ? Theme.accDim : Theme.bgRaised, in: Capsule(style: .circular))
            .overlay {
                Capsule(style: .circular).strokeBorder(configuration.isOn ? Theme.accLine : Theme.line)
            }
            .hoverHighlight(in: Capsule(style: .circular))
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
