import SwiftUI

struct CardModifier: ViewModifier {
    let fill: Color
    let border: Color
    let radius: Double

    func body(content: Content) -> some View {
        content
            .background(fill, in: .rect(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(border)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func card(fill: Color = Theme.bgRaised, border: Color = Theme.line, radius: Double = Theme.cardRadius) -> some View {
        modifier(CardModifier(fill: fill, border: border, radius: radius))
    }
}
