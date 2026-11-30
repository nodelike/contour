/// The filter widths offered in settings.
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
