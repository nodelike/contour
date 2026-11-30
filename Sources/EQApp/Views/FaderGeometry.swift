import EQAppCore

/// Maps gains to vertical positions along a fader's travel.
enum FaderGeometry {
    /// 0 at the bottom of the travel, 1 at the top.
    static func fraction(for gainDb: Float) -> Double {
        let range = EQBands.gainRange
        return Double((gainDb - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    /// The distance from the top of a track of `height` to the thumb centre.
    static func y(for gainDb: Float, height: Double, thumbHeight: Double) -> Double {
        thumbHeight / 2 + (1 - fraction(for: gainDb)) * (height - thumbHeight)
    }
}
