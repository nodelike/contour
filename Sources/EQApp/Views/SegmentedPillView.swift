import SwiftUI

/// A compact segmented control.
struct SegmentedPillView<Option: Hashable & Identifiable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option?
    let label: (Option) -> String
    var accent = Theme.acc

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(Theme.label)
                        .foregroundStyle(isSelected ? accent : Theme.inkDim)
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                        .background(isSelected ? accent.opacity(Theme.dimOpacity) : .clear, in: Capsule(style: .circular))
                        .overlay {
                            Capsule(style: .circular).strokeBorder(isSelected ? accent.opacity(Theme.lineOpacity) : .clear)
                        }
                        .hoverHighlight(in: Capsule(style: .circular))
                        .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.bgDim, in: Capsule(style: .circular))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
