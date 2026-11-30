import SwiftUI

/// A single-line notice with a trailing action.
struct BannerView<Action: View>: View {
    let symbol: String
    let message: String
    let tint: Color
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: Theme.spacing) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(message)
                .font(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .help(message)
            Spacer(minLength: 0)
            action
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 30)
        .card(fill: tint.opacity(Theme.dimOpacity), border: tint.opacity(Theme.lineOpacity), radius: 8)
    }
}
