import EQCoreC

/// The band layout and value limits from `eq_core.h`, shared by the model and the UI.
public enum EQBands {
    public static let frequenciesHz: [Float] = floats(fromCArray: EQ_BAND_FREQUENCIES)

    public static let labels: [String] = frequenciesHz.map { frequency in
        frequency < 1_000 ? "\(Int(frequency))Hz" : "\(Int(frequency / 1_000))kHz"
    }

    public static let gainRange: ClosedRange<Float> = EQ_MIN_GAIN_DB...EQ_MAX_GAIN_DB
    public static let bandwidthRange: ClosedRange<Float> = 0.1...4
    public static let manualPreampRange: ClosedRange<Float> = -36...12
    public static let defaultBandwidthOct: Float = EQ_DEFAULT_BANDWIDTH_OCT

    /// Clamps `value` into `range`, mapping NaN and infinities to `fallback`.
    static func sanitize(_ value: Float, in range: ClosedRange<Float>, fallback: Float = 0) -> Float {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Always returns one clamped gain per band, padding with 0 dB or truncating.
    static func sanitizeGains(_ gains: [Float]) -> [Float] {
        (0..<EQAppCoreInfo.bandCount).map { index in
            index < gains.count ? sanitize(gains[index], in: gainRange) : 0
        }
    }
}
