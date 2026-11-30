import EQCoreC
import Foundation

/// Fast-changing engine readings, kept apart from `AudioController` so that
/// 20 Hz meter updates only redraw the views that show them.
@MainActor
public final class TelemetryModel: ObservableObject {
    @Published public private(set) var value = EngineTelemetry()

    private static let meterFallDbPerSecond: Float = 30
    private static let clipHold: TimeInterval = 1.5

    private var lastUpdate: TimeInterval?
    private var clipHoldUntil: TimeInterval = 0

    public init() {}

    func update(with metrics: EqMetrics, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let elapsed = Float(now - (lastUpdate ?? now))
        lastUpdate = now
        if metrics.clipping_prevented {
            clipHoldUntil = now + Self.clipHold
        }

        let isRunning = EngineStatus(metrics.status) == .running
        var next = EngineTelemetry()
        next.sampleRate = metrics.sample_rate
        next.bufferFrames = Int(metrics.buffer_frames)
        next.outputLatencyMs = metrics.output_latency_ms
        next.totalLatencyMs = metrics.estimated_total_latency_ms
        next.effectivePreampDb = metrics.effective_preamp_db
        if isRunning {
            next.inputPeakDb = meterLevel(metrics.input_peak_dbfs, previous: value.inputPeakDb, elapsed: elapsed)
            next.outputPeakDb = meterLevel(metrics.output_peak_dbfs, previous: value.outputPeakDb, elapsed: elapsed)
            next.clippingPrevented = now < clipHoldUntil
        }

        if next != value {
            value = next
        }
    }

    /// Instant attack, linear fall.
    private func meterLevel(_ peak: Float, previous: Float, elapsed: Float) -> Float {
        let current = peak.isFinite ? peak : EngineTelemetry.silenceDb
        let fallen = previous - Self.meterFallDbPerSecond * elapsed
        return max(current, fallen, EngineTelemetry.silenceDb)
    }
}
