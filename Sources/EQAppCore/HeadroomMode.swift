import EQCoreC

/// How the engine keeps a boosted curve from clipping.
public enum HeadroomMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Exact automatic preamp from the combined cascade peak.
    case clean
    /// Partial automatic preamp plus a gentle soft clipper.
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
