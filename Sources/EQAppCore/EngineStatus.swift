import EQCoreC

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

    /// Whether the engine gave up and needs another start.
    var hasFailed: Bool {
        self == .noPermission || self == .error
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
}
