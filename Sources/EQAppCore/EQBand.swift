/// One band of a profile, ready to display.
public struct EQBand: Identifiable, Equatable, Sendable {
    /// The band index, low to high.
    public let id: Int
    public let label: String
    public let gainDb: Float
}

extension EQProfile {
    public var bands: [EQBand] {
        zip(EQBands.labels, gainsDb).enumerated().map { index, pair in
            EQBand(id: index, label: pair.0, gainDb: pair.1)
        }
    }
}
