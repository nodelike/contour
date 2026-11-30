import EQAppCore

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
