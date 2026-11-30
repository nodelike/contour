import SwiftUI

/// Washes a control in the accent while the pointer is over it.
struct HoverHighlightModifier<Highlight: Shape>: ViewModifier {
    let shape: Highlight

    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                shape
                    .fill(isHovered ? Theme.hl : .clear)
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
    }
}

extension View {
    func hoverHighlight(in shape: some Shape) -> some View {
        modifier(HoverHighlightModifier(shape: shape))
    }
}
