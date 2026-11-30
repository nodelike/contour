import EQAppCore
import SwiftUI

/// The active output device with a live engine status dot.
struct DevicePillView: View {
    let device: OutputDevice?
    let status: EngineStatus

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: device?.symbolName ?? "speaker.slash")
                .foregroundStyle(Theme.inkDim)
            Text(device?.name ?? "No output")
                .font(Theme.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: statusSymbol)
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(statusColor)
                .shadow(color: status == .running ? Theme.live.opacity(0.8) : .clear, radius: 3)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.bgRaised, in: Capsule(style: .circular))
        .overlay {
            Capsule(style: .circular).strokeBorder(Theme.line)
        }
        .help("\(device?.name ?? "No output device") — \(status.title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Output device")
        .accessibilityValue("\(device?.name ?? "None"), engine \(status.title)")
    }

    private var statusSymbol: String {
        guard differentiateWithoutColor else { return "circle.fill" }
        return switch status {
        case .running: "circle.fill"
        case .stopped: "circle"
        case .recovering: "arrow.clockwise"
        case .noPermission, .error: "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch status {
        case .running: Theme.live
        case .recovering: Theme.warn
        case .noPermission, .error: Theme.danger
        case .stopped: Theme.inkMuted
        }
    }
}
