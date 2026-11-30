import EQAppCore
import Foundation
import XCTest

final class DiagnosticsRecorderTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContourEQDiagnosticsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func sampleState(status: String = "running", callbacks: UInt64 = 1200) -> DiagnosticStateSnapshot {
        DiagnosticStateSnapshot(
            pid: 4242,
            appVersion: "0.2.0",
            updatedAt: "2026-12-01T02:36:57.151Z",
            status: status,
            lastError: "",
            device: .init(
                uid: "bt-sa-d40m2",
                name: "SA-D40M2",
                connection: "bluetooth",
                sampleRate: 44_100,
                isVirtual: false
            ),
            latency: .init(
                sampleRate: 44_100,
                requestedBufferFrames: 64,
                effectiveBufferFrames: 512,
                outputMs: 236.10,
                totalMs: 247.71
            ),
            health: .init(
                callbacks: callbacks,
                nonzeroCallbacks: callbacks > 0 ? callbacks - 5 : 0,
                overloadCount: 1,
                recoveryCount: 0,
                silentRecoveryCount: 0,
                signalActive: true,
                inputPeakDb: -12.5,
                outputPeakDb: -13.0,
                clippingPrevented: false
            ),
            profile: .init(
                id: "flat",
                name: "Flat",
                headroomMode: "clean",
                isBypassed: false,
                effectivePreampDb: 0
            )
        )
    }

    private func sampleEvent(index: Int, kind: EngineEventKind = .overloadIgnored, detail: String? = nil) -> DiagnosticEvent {
        DiagnosticEvent(
            timestamp: String(format: "2026-12-01T02:36:%02d.000Z", index % 60),
            kind: kind,
            deviceUid: "bt-sa-d40m2",
            bufferFrames: 512,
            latencyMs: 247.71,
            overloadCount: UInt64(index),
            recoveryCount: 0,
            detail: detail ?? "event-\(index)"
        )
    }

    func testStateJsonAtomicWriteAndRoundTripDecoding() throws {
        let recorder = DiagnosticsRecorder(directoryURL: tempDir)
        let initial = sampleState(status: "running", callbacks: 100)
        recorder.writeState(initial)
        recorder.flush()

        let decoded1 = DiagnosticsRecorder.readState(from: tempDir)
        XCTAssertEqual(decoded1, initial)

        // Subsequent write atomically replaces state.json with updated values.
        let updated = sampleState(status: "stopped", callbacks: 500)
        recorder.writeState(updated)
        recorder.flush()

        let decoded2 = DiagnosticsRecorder.readState(from: tempDir)
        XCTAssertEqual(decoded2, updated)
    }

    func testEventsJsonlAppendAndSizeRotation() throws {
        // Small threshold triggers deterministic rotation into events.1.jsonl while retaining
        // >= 5 recent events across events.1.jsonl + events.jsonl.
        let limitBytes: UInt64 = 1_200
        let recorder = DiagnosticsRecorder(directoryURL: tempDir, maxEventsFileBytes: limitBytes)
        let padding = String(repeating: "x", count: 80)

        for i in 1...10 {
            recorder.recordEvent(sampleEvent(index: i, detail: "entry-\(i)-\(padding)"))
        }
        recorder.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.eventsFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.rotatedEventsFileURL.path))

        let currentSize = try FileManager.default.attributesOfItem(atPath: recorder.eventsFileURL.path)[.size] as? UInt64 ?? 0
        let rotatedSize = try FileManager.default.attributesOfItem(atPath: recorder.rotatedEventsFileURL.path)[.size] as? UInt64 ?? 0
        XCTAssertGreaterThan(currentSize, 0)
        XCTAssertLessThanOrEqual(currentSize, limitBytes)
        XCTAssertGreaterThan(rotatedSize, 0)
        XCTAssertLessThanOrEqual(rotatedSize, limitBytes)

        // Reader merges events.1.jsonl + events.jsonl in chronological order.
        let tail = DiagnosticsRecorder.readRecentEvents(limit: 5, from: tempDir)
        XCTAssertEqual(tail.count, 5)
        XCTAssertEqual(tail.map(\.overloadCount), [6, 7, 8, 9, 10])
    }

    func testRecentEventsRingCappedAtThirtyInStateJson() throws {
        let recorder = DiagnosticsRecorder(directoryURL: tempDir)
        let baseState = sampleState()
        recorder.writeState(baseState)

        for i in 1...45 {
            recorder.recordEvent(sampleEvent(index: i, kind: i == 45 ? .overloadBurst : .overloadIgnored))
        }
        recorder.flush()

        let state = try XCTUnwrap(DiagnosticsRecorder.readState(from: tempDir))
        XCTAssertEqual(state.recentEvents.count, DiagnosticsRecorder.maxRecentEvents)
        XCTAssertEqual(state.recentEvents.first?.overloadCount, 16)
        XCTAssertEqual(state.recentEvents.last?.overloadCount, 45)
        XCTAssertEqual(state.recentEvents.last?.kind, .overloadBurst)
    }

    func testDefaultLogDirectoryRespectsEnvironmentOverride() {
        let custom = DiagnosticsRecorder.defaultLogDirectory(
            environment: [DiagnosticsRecorder.logDirEnvironmentKey: tempDir.path]
        )
        XCTAssertEqual(custom.standardizedFileURL.path, tempDir.standardizedFileURL.path)

        let fallback = DiagnosticsRecorder.defaultLogDirectory(environment: [:])
        XCTAssertTrue(fallback.path.hasSuffix("/Library/Logs/ContourEQ"))
    }
}
