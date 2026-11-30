import CoreAudio
import EQCoreC
import Foundation

// MARK: - C interop helpers

/// Reads a NUL-terminated UTF-8 string out of a fixed-size C `char` array imported as a tuple.
func string<Tuple>(fromCCharArray tuple: Tuple) -> String {
    withUnsafeBytes(of: tuple) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Copies a fixed-size C `float` array imported as a tuple.
func floats<Tuple>(fromCArray tuple: Tuple) -> [Float] {
    withUnsafeBytes(of: tuple) { bytes in
        Array(bytes.bindMemory(to: Float.self))
    }
}

// MARK: - Band geometry & bounds

/// Compatibility shim keeping `SmokeTests` passing until Pass 2 removes it.
public enum EQAppCoreInfo {
    public static let bandCount = Int(EQ_NUM_BANDS)
}

/// Band frequencies and parameter bounds sourced from `eq_core.h`.
public enum EQBands {
    public static let count = Int(EQ_NUM_BANDS)
    public static let frequenciesHz: [Float] = floats(fromCArray: EQ_BAND_FREQUENCIES)

    public static let labels: [String] = frequenciesHz.map { frequency in
        frequency < 1_000 ? "\(Int(frequency))Hz" : "\(Int(frequency / 1_000))kHz"
    }

    public static let gainRange: ClosedRange<Float> = EQ_MIN_GAIN_DB...EQ_MAX_GAIN_DB
    public static let bandwidthRange: ClosedRange<Float> = 0.1...4
    /// Matches the DSP kernel's clamp (`DspKernel.cpp`).
    public static let manualPreampRange: ClosedRange<Float> = -30...12
    public static let defaultBandwidthOct: Float = EQ_DEFAULT_BANDWIDTH_OCT

    /// Clamps `value` into `range`, mapping NaN and infinities to `fallback`.
    static func sanitize(_ value: Float, in range: ClosedRange<Float>, fallback: Float = 0) -> Float {
        guard value.isFinite else { return fallback }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return clamped == 0 ? 0 : clamped
    }

    /// Always returns one clamped gain per band, padding with 0 dB or truncating.
    static func sanitizeGains(_ gains: [Float]) -> [Float] {
        (0..<count).map { index in
            index < gains.count ? sanitize(gains[index], in: gainRange) : 0
        }
    }
}

// MARK: - Typed engine enums

/// How the engine keeps a boosted curve from clipping.
public enum HeadroomMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Exact automatic preamp from the combined cascade peak.
    case clean
    /// Partial automatic preamp plus a gentle zero-latency soft clipper.
    case punch
    /// User-chosen preamp.
    case manual

    public var id: Self { self }

    public var title: String {
        switch self {
        case .clean: "Clean"
        case .punch: "Punch"
        case .manual: "Manual"
        }
    }

    init(_ cValue: EqHeadroomMode) {
        switch cValue {
        case EQ_HEADROOM_PUNCH: self = .punch
        case EQ_HEADROOM_MANUAL: self = .manual
        default: self = .clean
        }
    }

    var cValue: EqHeadroomMode {
        switch self {
        case .clean: EQ_HEADROOM_CLEAN
        case .punch: EQ_HEADROOM_PUNCH
        case .manual: EQ_HEADROOM_MANUAL
        }
    }
}

/// Swift view of `EqEngineStatus`.
public enum EngineStatus: Equatable, Sendable {
    case stopped
    case running
    case noPermission
    case recovering
    case error

    public init(_ status: EqEngineStatus) {
        switch status {
        case EQ_STATUS_RUNNING: self = .running
        case EQ_STATUS_NO_PERMISSION: self = .noPermission
        case EQ_STATUS_RECOVERING: self = .recovering
        case EQ_STATUS_ERROR: self = .error
        default: self = .stopped
        }
    }

    /// Shown in place of live readings while audio isn't flowing.
    public var idleSummary: String {
        switch self {
        case .stopped: "Engine stopped"
        case .running: "Starting…"
        case .noPermission: "Waiting for permission"
        case .recovering: "Recovering…"
        case .error: "Engine error"
        }
    }

    public var title: String {
        switch self {
        case .stopped: "Stopped"
        case .running: "Running"
        case .noPermission: "Permission needed"
        case .recovering: "Recovering"
        case .error: "Error"
        }
    }

    /// Whether the engine stopped due to an error or missing permission and needs another start.
    var hasFailed: Bool {
        self == .noPermission || self == .error
    }
}

/// Engine buffer sizes offered in Settings.
public enum BufferFrames: Int, CaseIterable, Identifiable, Sendable {
    case frames64 = 64
    case frames128 = 128
    case frames256 = 256

    public static let `default` = BufferFrames.frames64

    public var id: Self { self }
}

/// Filter bandwidth presets offered in Settings.
public enum BandwidthPreset: CaseIterable, Identifiable, Sendable {
    case classic
    case smooth

    public var id: Self { self }

    public var octaves: Float {
        switch self {
        case .classic: EQBands.defaultBandwidthOct
        case .smooth: 1
        }
    }

    public var title: String {
        switch self {
        case .classic: "0.5 Classic"
        case .smooth: "1.0 Smooth"
        }
    }
}

// MARK: - Output device & telemetry

/// A Swift-owned copy of `EqDeviceInfo`, safe to pass across threads.
public struct OutputDevice: Equatable, Sendable {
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

    private static let knownVirtualNames = ["eqMac", "BlackHole", "Soundflower", "Loopback"]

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

    public init(uid: String, name: String, connection: Connection = .other, sampleRate: Double = 48_000, isVirtual: Bool = false) {
        self.uid = uid
        self.name = name
        self.connection = connection
        self.sampleRate = sampleRate
        self.isVirtual = isVirtual
    }

    /// True for loopback-style devices that insert an extra audio engine into the path.
    public var isVirtualRoute: Bool {
        isVirtual || Self.knownVirtualNames.contains(where: name.localizedCaseInsensitiveContains)
    }
}

/// The slice of `EqMetrics` displayed in the UI.
public struct EngineTelemetry: Equatable, Sendable {
    public static let silenceDb: Float = -120

    public var sampleRate: Double = 0
    public var bufferFrames: Int = 0
    public var outputLatencyMs: Double = 0
    public var totalLatencyMs: Double = 0
    public var effectivePreampDb: Float = 0
    public var inputPeakDb: Float = silenceDb
    public var outputPeakDb: Float = silenceDb
    /// Held briefly after the safety ceiling catches a transient so it can be seen.
    public var clippingPrevented = false

    public init() {}
}

// MARK: - EQ band & profile

/// One band of a profile, ready to render.
public struct EQBand: Identifiable, Equatable, Sendable {
    public let id: Int
    public let label: String
    public let gainDb: Float
}

/// A named 10-band EQ profile that can be bound to any number of output devices.
public struct EQProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Always `EQBands.count` values, each within `EQBands.gainRange`.
    public var gainsDb: [Float] {
        didSet { gainsDb = EQBands.sanitizeGains(gainsDb) }
    }
    public var bandwidthOct: Float {
        didSet {
            bandwidthOct = EQBands.sanitize(
                bandwidthOct,
                in: EQBands.bandwidthRange,
                fallback: EQBands.defaultBandwidthOct
            )
        }
    }
    public var headroomMode: HeadroomMode
    public var manualPreampDb: Float {
        didSet { manualPreampDb = EQBands.sanitize(manualPreampDb, in: EQBands.manualPreampRange) }
    }
    public var safetyCeilingEnabled: Bool
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        gainsDb: [Float] = [],
        bandwidthOct: Float = EQBands.defaultBandwidthOct,
        headroomMode: HeadroomMode = .clean,
        manualPreampDb: Float = 0,
        safetyCeilingEnabled: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.gainsDb = EQBands.sanitizeGains(gainsDb)
        self.bandwidthOct = EQBands.sanitize(
            bandwidthOct,
            in: EQBands.bandwidthRange,
            fallback: EQBands.defaultBandwidthOct
        )
        self.headroomMode = headroomMode
        self.manualPreampDb = EQBands.sanitize(manualPreampDb, in: EQBands.manualPreampRange)
        self.safetyCeilingEnabled = safetyCeilingEnabled
        self.isBuiltIn = isBuiltIn
    }

    /// Tolerates missing optional keys and clamps every field when decoding hand-edited JSON.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            gainsDb: try values.decodeIfPresent([Float].self, forKey: .gainsDb) ?? [],
            bandwidthOct: try values.decodeIfPresent(Float.self, forKey: .bandwidthOct)
                ?? EQBands.defaultBandwidthOct,
            headroomMode: try values.decodeIfPresent(HeadroomMode.self, forKey: .headroomMode) ?? .clean,
            manualPreampDb: try values.decodeIfPresent(Float.self, forKey: .manualPreampDb) ?? 0,
            safetyCeilingEnabled: try values.decodeIfPresent(Bool.self, forKey: .safetyCeilingEnabled) ?? true,
            isBuiltIn: try values.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        )
    }

    public var bands: [EQBand] {
        zip(EQBands.labels, gainsDb).enumerated().map { index, pair in
            EQBand(id: index, label: pair.0, gainDb: pair.1)
        }
    }

    /// Built-in factory presets are immutable; editing one forks a device-specific custom profile.
    public var isProtected: Bool {
        Self.builtInIDs.contains(id)
    }

    /// Builds the C parameter struct handed to the DSP engine.
    public func toCParams(bypass: Bool) -> EqParams {
        var params = eq_params_default_flat()
        withUnsafeMutableBytes(of: &params.gains_db) { raw in
            let gains = raw.bindMemory(to: Float.self)
            for (index, gain) in gainsDb.prefix(gains.count).enumerated() {
                gains[index] = gain
            }
        }
        params.bandwidth_oct = bandwidthOct
        params.manual_preamp_db = manualPreampDb
        params.headroom_mode = headroomMode.cValue
        params.bypass = bypass
        params.safety_ceiling_enabled = safetyCeilingEnabled
        return params
    }
}

// MARK: - Universal built-in presets

extension EQProfile {
    public static let flatID = UUID(uuid: (
        0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03
    ))
    public static let bassBoostID = UUID(uuid: (
        0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10
    ))
    public static let warmID = UUID(uuid: (
        0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x11
    ))
    public static let vocalClarityID = UUID(uuid: (
        0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x12
    ))

    /// Neutral 0 dB reference preset — default for every unseen output device.
    public static let flat = EQProfile(
        id: flatID,
        name: "Flat",
        gainsDb: [Float](repeating: 0, count: EQBands.count),
        isBuiltIn: true
    )

    /// Musical sub-bass and bass lift with clean low-mids.
    public static let bassBoost = EQProfile(
        id: bassBoostID,
        name: "Bass Boost",
        gainsDb: [5.0, 4.5, 3.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.5, 1.0],
        isBuiltIn: true
    )

    /// Full low end with relaxed, fatigue-free upper mids and treble.
    public static let warm = EQProfile(
        id: warmID,
        name: "Warm",
        gainsDb: [2.5, 3.0, 2.0, 1.0, 0.5, 0.0, -0.5, -1.5, -2.0, -1.5],
        isBuiltIn: true
    )

    /// Tight bass roll-off with clear vocal presence across 1–4 kHz.
    public static let vocalClarity = EQProfile(
        id: vocalClarityID,
        name: "Vocal Clarity",
        gainsDb: [-2.0, -1.5, -0.5, 0.0, 1.0, 2.5, 3.5, 2.5, 1.0, 0.5],
        isBuiltIn: true
    )

    public static let builtIns = [flat, bassBoost, warm, vocalClarity]
    public static let builtInIDs = Set(builtIns.map(\.id))
}

// MARK: - Frequency response sampling

/// Samples the combined filter response aligned with the 10 fader columns.
public enum ResponseCurve {
    public static let pointCount = 201

    /// Frequencies for `count` evenly spaced positions across the fader columns,
    /// placing band `i` at the exact horizontal center of column `i`.
    public static func frequencies(count: Int = pointCount) -> [Float] {
        let bands = EQBands.frequenciesHz.map { log2($0) }
        let lastBand = bands.count - 1

        return (0..<count).map { index in
            let fraction = count > 1 ? Float(index) / Float(count - 1) : 0.5
            let position = fraction * Float(bands.count) - 0.5
            let lower = min(max(Int(position.rounded(.down)), 0), lastBand - 1)
            let step = bands[lower + 1] - bands[lower]
            return exp2(bands[lower] + (position - Float(lower)) * step)
        }
    }

    /// Combined EQ magnitude in dB at each frequency in `frequencies(count:)`.
    public static func magnitudes(params: EqParams, sampleRate: Double, count: Int = pointCount) -> [Float] {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let nyquistGuard = Float(rate * 0.499)
        let points = frequencies(count: count).map { min($0, nyquistGuard) }
        var output = [Float](repeating: 0, count: points.count)
        var input = params

        points.withUnsafeBufferPointer { freqs in
            output.withUnsafeMutableBufferPointer { out in
                eq_dsp_compute_magnitude_curve(&input, rate, freqs.baseAddress, out.baseAddress, freqs.count)
            }
        }
        return output.map { $0.isFinite ? $0 : 0 }
    }
}
