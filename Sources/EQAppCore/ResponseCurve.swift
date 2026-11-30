import EQCoreC
import Foundation

/// Samples the combined filter response for drawing.
///
/// The horizontal axis is measured in fader columns: band `i` sits at the centre of
/// column `i`, so a plot spanning all columns lines up with the faders below it.
public enum ResponseCurve {
    public static let pointCount = 201

    /// Frequencies for `count` evenly spaced positions from the left edge of the
    /// first column to the right edge of the last one.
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

    /// Magnitude in dB at each of `frequencies(count:)`.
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
