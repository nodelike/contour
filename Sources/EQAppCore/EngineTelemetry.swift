/// The slice of `EqMetrics` the UI displays.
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
