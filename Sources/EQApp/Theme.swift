import EQAppCore
import SwiftUI

/// Aura Noir — the single source of truth for Contour's palette, typography, and shared chrome.
enum Theme {
    /// Popover surface (`#0f0f13`).
    static let bg = color(0x0F0F13)
    /// Recessed wells: fader grooves, curve plot, and meter trough (`#09090b`).
    static let bgDim = color(0x09090B)
    /// Cards, pills, and fader caps (`#19191e`).
    static let bgRaised = color(0x19191E)
    /// Hairline borders and tick marks (`#24242b`).
    static let line = color(0x24242B)

    static let ink = color(0xE7E5EF)
    static let inkDim = color(0x8B8898)
    static let inkMuted = color(0x736F80)

    /// Primary violet accent (`#a277ff`).
    static let acc = color(0xA277FF)
    /// Strength of a tinted fill behind an active control.
    static let dimOpacity = 0.10
    /// Strength of a tinted border.
    static let lineOpacity = 0.30
    static let accDim = acc.opacity(dimOpacity)
    static let accLine = acc.opacity(lineOpacity)
    /// Subtle hover wash (5.5% accent).
    static let hl = acc.opacity(0.055)

    /// Running engine, Clean headroom, and nominal levels (`#61ffca`).
    static let live = color(0x61FFCA)
    /// Punch headroom, hot levels, caught transients, and notices (`#ffca85`).
    static let warn = color(0xFFCA85)
    /// Clipping, errors, and missing permission (`#ff6767`).
    static let danger = color(0xFF6767)

    static let shadow = Color.black.opacity(0.5)

    static let cardRadius: Double = 10
    static let spacing: Double = 8
    static let padding: Double = 12

    static let label = Font.system(size: 11, weight: .medium)
    static let title = Font.system(size: 12, weight: .semibold)
    static let readout = Font.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit()
    static let micro = Font.system(size: 9, weight: .medium, design: .monospaced).monospacedDigit()

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - Domain formatting & visual mapping

extension Float {
    /// One decimal with an explicit sign, such as `+5.0`, `-2.0`, or `0.0`.
    var signedDecibels: String {
        let rounded = (self * 10).rounded() / 10
        return Double(rounded == 0 ? 0 : rounded).formatted(
            .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))
        )
    }
}

extension HeadroomMode {
    var tint: Color {
        switch self {
        case .clean: Theme.live
        case .punch: Theme.warn
        case .manual: Theme.acc
        }
    }
}

extension EngineStatus {
    var tint: Color {
        switch self {
        case .running: Theme.live
        case .recovering: Theme.warn
        case .noPermission, .error: Theme.danger
        case .stopped: Theme.inkMuted
        }
    }
}

extension OutputDevice {
    var symbolName: String {
        if name.localizedCaseInsensitiveContains("AirPods") { return "airpods" }
        if name.localizedCaseInsensitiveContains("headphone") { return "headphones" }
        return switch connection {
        case .builtIn: "laptopcomputer"
        case .usb: "cable.connector"
        case .bluetooth: "headphones"
        case .display: "display"
        case .airPlay: "airplayaudio"
        case .virtual: "waveform.path"
        case .other: "hifispeaker"
        }
    }
}

extension URL {
    /// Audio Capture pane in System Settings › Privacy & Security.
    static let audioCaptureSettings = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
    )!
}

// MARK: - Shared modifiers & control styles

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
    func card(fill: Color = Theme.bgRaised, border: Color = Theme.line, radius: Double = Theme.cardRadius) -> some View {
        modifier(CardModifier(fill: fill, border: border, radius: radius))
    }

    func hoverHighlight(in shape: some Shape) -> some View {
        modifier(HoverHighlightModifier(shape: shape))
    }
}

/// Compact bordered button used for toolbar icons and panel actions.
struct ChipButtonStyle: ButtonStyle {
    var isProminent = false
    var height: Double = 24
    var horizontalPadding: Double = 10
    var cornerRadius: Double = 6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label)
            .foregroundStyle(foreground(for: configuration.role))
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: height, minHeight: height, maxHeight: height)
            .card(
                fill: isProminent ? Theme.accDim : Theme.bgRaised,
                border: isProminent ? Theme.accLine : Theme.line,
                radius: cornerRadius
            )
            .hoverHighlight(in: .rect(cornerRadius: cornerRadius))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(.rect)
    }

    private func foreground(for role: ButtonRole?) -> Color {
        if role == .destructive { return Theme.danger }
        return isProminent ? Theme.acc : Theme.ink
    }
}

/// Illuminated violet pill toggle for enabling or bypassing the equalizer.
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
                    .opacity(0.78)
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

/// Compact recessed segmented control.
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

/// Single-line tinted notice bar with a trailing action.
struct BannerView<Action: View>: View {
    let symbol: String
    let message: String
    let tint: Color
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: Theme.spacing) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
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
