import EQAppCore
import SwiftUI

/// Aura Noir — the single source of truth for Contour's palette, typography, and shared chrome.
enum Theme {
    /// Popover surface (`#0f0f13`).
    static let bg = color(0x0F0F13)
    /// Recessed wells: fader grooves, curve plot, and meter trough (`#09090b`).
    static let bgDim = color(0x09090B)
    /// Cards, controls, and fader caps (`#19191e`).
    static let bgRaised = color(0x19191E)
    /// Hairline borders and tick marks (`#24242b`).
    static let line = color(0x24242B)

    static let ink = color(0xE7E5EF)
    static let inkDim = color(0x8B8898)
    static let inkMuted = color(0x736F80)

    /// Primary violet accent (`#a277ff`).
    static let acc = color(0xA277FF)
    static let dimOpacity = 0.10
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

    /// Cards and console strips.
    static let cardRadius: Double = 10
    /// Every control inside or beside a card: toolbar controls, buttons, segments, and banners.
    static let controlRadius: Double = 7
    /// Toolbar controls in the top bar.
    static let controlHeight: Double = 28
    /// Segmented controls and the control row of each console module.
    static let compactHeight: Double = 22
    static let spacing: Double = 8
    static let padding: Double = 12

    static let label = Font.system(size: 11, weight: .medium)
    static let title = Font.system(size: 12, weight: .semibold)
    static let readout = Font.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit()
    static let micro = Font.system(size: 9, weight: .medium, design: .monospaced).monospacedDigit()
    static let caption = Font.system(size: 9, weight: .semibold)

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

extension Text {
    /// Uppercase, tracked micro-caption for console modules and list sections.
    func caption(_ tint: Color = Theme.inkMuted) -> some View {
        font(Theme.caption)
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundStyle(tint)
            .lineLimit(1)
    }
}

/// Compact bordered button used for toolbar icons and panel actions.
struct ChipButtonStyle: ButtonStyle {
    var isProminent = false
    var height: Double = 24
    var horizontalPadding: Double = 10

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label)
            .foregroundStyle(foreground(for: configuration.role))
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: height, minHeight: height, maxHeight: height)
            .card(
                fill: isProminent ? Theme.accDim : Theme.bgRaised,
                border: isProminent ? Theme.accLine : Theme.line,
                radius: Theme.controlRadius
            )
            .hoverHighlight(in: .rect(cornerRadius: Theme.controlRadius))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(.rect)
    }

    private func foreground(for role: ButtonRole?) -> Color {
        if role == .destructive { return Theme.danger }
        return isProminent ? Theme.acc : Theme.ink
    }
}

/// Toolbar toggle for enabling or bypassing the equalizer: a neutral chip whose power glyph lights up.
struct PowerToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "power")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(configuration.isOn ? Theme.acc : Theme.inkMuted)
                    .shadow(color: configuration.isOn ? Theme.acc.opacity(0.7) : .clear, radius: 3)
                    .accessibilityHidden(true)
                configuration.label
                    .font(Theme.title)
                    .foregroundStyle(configuration.isOn ? Theme.ink : Theme.inkDim)
                Text(configuration.isOn ? "On" : "Off")
                    .font(Theme.label)
                    .foregroundStyle(configuration.isOn ? Theme.inkDim : Theme.inkMuted)
                    .frame(width: 19, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.controlHeight)
            .card(border: configuration.isOn ? Theme.accLine : Theme.line, radius: Theme.controlRadius)
            .hoverHighlight(in: .rect(cornerRadius: Theme.controlRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Flush segmented control: hairline cells with a tinted, crisply bordered selection.
struct SegmentedControlView<Option: Hashable & Identifiable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option?
    let label: (Option) -> String
    var accent = Theme.acc

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = option == selection
                if option != options.first {
                    Theme.line.frame(width: 1)
                }
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(Theme.label)
                        .foregroundStyle(isSelected ? accent : Theme.inkDim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(isSelected ? accent.opacity(Theme.dimOpacity) : .clear)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverHighlight(in: .rect)
                .overlay {
                    // Covers the neighbouring hairlines so the selected cell is outlined in one tint.
                    cellShape(for: option)
                        .strokeBorder(isSelected ? accent.opacity(Theme.lineOpacity) : .clear)
                        .padding(.leading, option == options.first ? 0 : -1)
                        .padding(.trailing, option == options.last ? 0 : -1)
                        .allowsHitTesting(false)
                }
                .zIndex(isSelected ? 1 : 0)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .frame(height: Theme.compactHeight)
        .background {
            RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.line)
        }
        .clipShape(.rect(cornerRadius: Theme.controlRadius))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// Outer corners follow the control; inner edges stay square.
    private func cellShape(for option: Option) -> UnevenRoundedRectangle {
        let leading = option == options.first ? Theme.controlRadius : 0
        let trailing = option == options.last ? Theme.controlRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: leading,
            bottomLeadingRadius: leading,
            bottomTrailingRadius: trailing,
            topTrailingRadius: trailing
        )
    }
}

/// Borderless icon button for row actions and dismiss controls.
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(configuration.role == .destructive ? Theme.danger : Theme.inkDim)
            .frame(width: 22, height: 22)
            .hoverHighlight(in: .rect(cornerRadius: Theme.controlRadius))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

/// One module of the footer console strip: a caption row razor-aligned above a control row.
struct ConsoleModuleView<Caption: View, Control: View>: View {
    @ViewBuilder let caption: Caption
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 12)
            control
                .frame(maxWidth: .infinity)
                .frame(height: Theme.compactHeight)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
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
        .card(fill: tint.opacity(Theme.dimOpacity), border: tint.opacity(Theme.lineOpacity), radius: Theme.controlRadius)
    }
}
