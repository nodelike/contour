import SwiftUI

/// Aura Noir, matching Sikemux's theme of the same name. The only place colours are defined.
enum Theme {
    /// The popover surface.
    static let bg = color(0x0F0F13)
    /// Recessed wells: fader grooves, the curve plot and the meter trough.
    static let bgDim = color(0x09090B)
    /// Cards, pills and fader caps.
    static let bgRaised = color(0x19191E)
    /// Hairline borders and tick marks.
    static let line = color(0x24242B)

    static let ink = color(0xE7E5EF)
    static let inkDim = color(0x8B8898)
    static let inkMuted = color(0x736F80)

    static let acc = color(0xA277FF)
    /// Strength of a tinted fill behind an active control.
    static let dimOpacity = 0.10
    /// Strength of a tinted border.
    static let lineOpacity = 0.30
    static let accDim = acc.opacity(dimOpacity)
    static let accLine = acc.opacity(lineOpacity)
    /// Hover wash.
    static let hl = acc.opacity(0.055)

    /// A running engine, Clean headroom and nominal levels.
    static let live = color(0x61FFCA)
    /// Punch headroom, hot levels, caught transients and advice.
    static let warn = color(0xFFCA85)
    /// Clipping, errors and missing permission.
    static let danger = color(0xFF6767)

    static let shadow = Color.black.opacity(0.5)

    static let cardRadius: Double = 10
    static let spacing: Double = 8
    static let padding: Double = 12

    static let label = Font.system(size: 11, weight: .medium)
    static let title = Font.system(size: 12, weight: .semibold)
    static let readout = Font.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit()

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
