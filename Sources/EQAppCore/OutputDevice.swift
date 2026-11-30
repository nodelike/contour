import CoreAudio
import EQCoreC

/// A Swift-owned copy of `EqDeviceInfo`, safe to pass between threads.
public struct OutputDevice: Equatable, Sendable {
    /// The physical connection, used to pick an icon.
    public enum Connection: Equatable, Sendable {
        case builtIn, usb, bluetooth, display, airPlay, virtual, other

        init(transportType: UInt32) {
            switch transportType {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeUSB: self = .usb
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: self = .display
            case kAudioDeviceTransportTypeAirPlay: self = .airPlay
            case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: self = .virtual
            default: self = .other
            }
        }
    }

    public var uid: String
    public var name: String
    public var connection: Connection
    public var sampleRate: Double
    public var isVirtual: Bool

    public init(_ info: EqDeviceInfo) {
        uid = string(fromCCharArray: info.uid)
        name = string(fromCCharArray: info.name)
        connection = Connection(transportType: info.transport_type)
        sampleRate = info.sample_rate
        isVirtual = info.is_virtual
    }

    /// True for loopback-style devices that add a second audio engine to the path.
    public var isVirtualRoute: Bool {
        isVirtual || ["eqMac", "BlackHole"].contains(where: name.localizedCaseInsensitiveContains)
    }
}
