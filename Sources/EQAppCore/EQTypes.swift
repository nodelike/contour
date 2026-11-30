import CoreAudio
import EQCoreC
import Foundation

// MARK: - C interop helpers

/// Reads a NUL-terminated UTF-8 string out of a fixed-size C `char` array imported as a tuple.
public func string<Tuple>(fromCCharArray tuple: Tuple) -> String {
    withUnsafeBytes(of: tuple) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Copies a fixed-size C `float` array imported as a tuple.
public func floats<Tuple>(fromCArray tuple: Tuple) -> [Float] {
    withUnsafeBytes(of: tuple) { bytes in
        Array(bytes.bindMemory(to: Float.self))
    }
}

// MARK: - Band geometry & bounds

/// Band frequencies and parameter bounds sourced exclusively from `eq_core.h`.
public enum EQBands {
    public static let count = Int(EQ_NUM_BANDS)
    public static let frequenciesHz: [Float] = floats(fromCArray: EQ_BAND_FREQUENCIES)

    public static let labels: [String] = frequenciesHz.map { frequency in
        frequency < 1_000 ? "\(Int(frequency))Hz" : "\(Int(frequency / 1_000))kHz"
    }

    public static let gainRange: ClosedRange<Float> = EQ_MIN_GAIN_DB...EQ_MAX_GAIN_DB
    public static let bandwidthRange: ClosedRange<Float> = EQ_MIN_BANDWIDTH_OCT...EQ_MAX_BANDWIDTH_OCT
    public static let manualPreampRange: ClosedRange<Float> = EQ_MIN_MANUAL_PREAMP_DB...EQ_MAX_MANUAL_PREAMP_DB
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

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let mode = Self(rawValue: raw) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unknown headroomMode '\(raw)'")
            )
        }
        self = mode
    }

    public init(_ cValue: EqHeadroomMode) {
        switch cValue {
        case EQ_HEADROOM_PUNCH: self = .punch
        case EQ_HEADROOM_MANUAL: self = .manual
        default: self = .clean
        }
    }

    public var cValue: EqHeadroomMode {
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

    public var diagnosticName: String {
        switch self {
        case .stopped: "stopped"
        case .running: "running"
        case .noPermission: "no_permission"
        case .recovering: "recovering"
        case .error: "error"
        }
    }

    /// Whether the engine stopped due to an error or missing permission and may need a manual retry.
    var hasFailed: Bool {
        self == .noPermission || self == .error
    }
}

/// Engine buffer sizes offered in Settings and the CLI.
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

        public var diagnosticName: String {
            switch self {
            case .builtIn: "built_in"
            case .usb: "usb"
            case .bluetooth: "bluetooth"
            case .display: "display"
            case .airPlay: "airplay"
            case .virtual: "virtual"
            case .other: "other"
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

    public init(uid: String, name: String, connection: Connection = .other, sampleRate: Double = 48_000, isVirtual: Bool = false) {
        self.uid = uid
        self.name = name
        self.connection = connection
        self.sampleRate = sampleRate
        self.isVirtual = isVirtual
    }

    /// True for loopback-style or virtual devices that add an extra engine to the audio path.
    public var isVirtualRoute: Bool {
        isVirtual || connection == .virtual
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
    public var bandLevelsDbfs: [Float] = [Float](repeating: silenceDb, count: EQBands.count)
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
    public var id: String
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
        id: String? = nil,
        name: String,
        gainsDb: [Float] = [],
        bandwidthOct: Float = EQBands.defaultBandwidthOct,
        headroomMode: HeadroomMode = .clean,
        manualPreampDb: Float = 0,
        safetyCeilingEnabled: Bool = true,
        isBuiltIn: Bool = false
    ) {
        let trimmedID = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.id = trimmedID.isEmpty ? Self.slug(from: name) : trimmedID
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

    private enum CodingKeys: String, CodingKey {
        case id, name, gainsDb, bandwidthOct, headroomMode, manualPreampDb, safetyCeilingEnabled, isBuiltIn
    }

    /// Forgiving decoder for hand-edited and agent-authored JSON: `id` (derived from `name`),
    /// `gainsDb`, `bandwidthOct`, `headroomMode`, `manualPreampDb`, and `safetyCeilingEnabled`
    /// are all optional, and every numeric field is clamped to canonical bounds.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try values.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedName = try values.decodeIfPresent(String.self, forKey: .name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedName: String
        if let decodedName, !decodedName.isEmpty {
            resolvedName = decodedName
        } else if let decodedID, !decodedID.isEmpty {
            resolvedName = decodedID
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.name,
                .init(codingPath: decoder.codingPath, debugDescription: "Profile requires a 'name' or 'id'")
            )
        }

        self.init(
            id: (decodedID?.isEmpty == false) ? decodedID : nil,
            name: resolvedName,
            gainsDb: try values.decodeIfPresent([Float].self, forKey: .gainsDb) ?? [],
            bandwidthOct: try values.decodeIfPresent(Float.self, forKey: .bandwidthOct)
                ?? EQBands.defaultBandwidthOct,
            headroomMode: try values.decodeIfPresent(HeadroomMode.self, forKey: .headroomMode) ?? .clean,
            manualPreampDb: try values.decodeIfPresent(Float.self, forKey: .manualPreampDb) ?? 0,
            safetyCeilingEnabled: try values.decodeIfPresent(Bool.self, forKey: .safetyCeilingEnabled) ?? true,
            isBuiltIn: try values.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(gainsDb, forKey: .gainsDb)
        try container.encode(bandwidthOct, forKey: .bandwidthOct)
        try container.encode(headroomMode, forKey: .headroomMode)
        try container.encode(manualPreampDb, forKey: .manualPreampDb)
        try container.encode(safetyCeilingEnabled, forKey: .safetyCeilingEnabled)
    }

    /// Derives a clean URL/JSON-friendly slug from a human profile name, falling back to a UUID.
    public static func slug(from name: String) -> String {
        var parts: [String] = []
        var current = ""
        for scalar in name.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts.isEmpty ? UUID().uuidString.lowercased() : parts.joined(separator: "-")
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
    public static let flatID = "flat"
    public static let bassBoostID = "bass-boost"
    public static let warmID = "warm"
    public static let vocalClarityID = "vocal-clarity"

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
