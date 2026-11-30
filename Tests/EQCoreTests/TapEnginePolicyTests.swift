import CoreAudio
import EQCoreC
import XCTest

final class TapEnginePolicyTests: XCTestCase {

    // MARK: - Wireless transport classification & buffer floor

    func testWirelessTransportClassification() {
        XCTAssertTrue(eq_transport_is_wireless(kAudioDeviceTransportTypeBluetooth))
        XCTAssertTrue(eq_transport_is_wireless(kAudioDeviceTransportTypeBluetoothLE))
        XCTAssertTrue(eq_transport_is_wireless(kAudioDeviceTransportTypeAirPlay))

        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeBuiltIn))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeUSB))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeHDMI))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeDisplayPort))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeThunderbolt))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypePCI))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeVirtual))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeAggregate))
        XCTAssertFalse(eq_transport_is_wireless(kAudioDeviceTransportTypeUnknown))
    }

    func testWirelessDevicesEnforce512FrameMinimumFloor() {
        XCTAssertEqual(EQ_WIRELESS_MIN_BUFFER_FRAMES, 512)

        for transport in [
            kAudioDeviceTransportTypeBluetooth,
            kAudioDeviceTransportTypeBluetoothLE,
            kAudioDeviceTransportTypeAirPlay,
        ] {
            // SA-D40M2-style range (14..1024): 64/128/256 all clamp up to 512.
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 14, 1024), 512)
            XCTAssertEqual(eq_engine_effective_buffer_frames(128, transport, 14, 1024), 512)
            XCTAssertEqual(eq_engine_effective_buffer_frames(256, transport, 14, 1024), 512)
            XCTAssertEqual(eq_engine_effective_buffer_frames(512, transport, 14, 1024), 512)
            // Requests above the floor are preserved up to device max.
            XCTAssertEqual(eq_engine_effective_buffer_frames(1024, transport, 14, 1024), 1024)
            XCTAssertEqual(eq_engine_effective_buffer_frames(2048, transport, 14, 1024), 1024)
            // Hardware max below 512 is still respected.
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 14, 256), 256)
            // Missing HAL range (0..0) still enforces wireless floor.
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 0, 0), 512)
            // Zero target defaults cleanly and respects wireless floor.
            XCTAssertEqual(eq_engine_effective_buffer_frames(0, transport, 14, 1024), 512)
        }
    }

    func testWiredDevicesPreserveLowLatencyBufferTargets() {
        for transport in [
            kAudioDeviceTransportTypeUSB,
            kAudioDeviceTransportTypeBuiltIn,
            kAudioDeviceTransportTypeHDMI,
            kAudioDeviceTransportTypeDisplayPort,
            kAudioDeviceTransportTypeThunderbolt,
        ] {
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 14, 4096), 64)
            XCTAssertEqual(eq_engine_effective_buffer_frames(128, transport, 14, 4096), 128)
            XCTAssertEqual(eq_engine_effective_buffer_frames(256, transport, 14, 4096), 256)
            // Hardware min/max still clamp wired devices.
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 128, 4096), 128)
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 0, 0), 64)
            // Zero target defaults to 64.
            XCTAssertEqual(eq_engine_effective_buffer_frames(0, transport, 14, 4096), 64)
            // Inverted/malformed HAL range does not trap.
            XCTAssertEqual(eq_engine_effective_buffer_frames(64, transport, 2048, 512), 512)
        }
    }

    // MARK: - Overload recovery backoff & stability reset

    func testOverloadBackoffEscalatesAndResetsAfterStablePeriod() {
        var backoff = EqOverloadBackoff()
        eq_overload_backoff_reset(&backoff)

        // First overload recovers quickly after the 150 ms burst debounce.
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, 10_000), 150)
        eq_overload_backoff_record_recovery(&backoff, 10_150)

        // Immediate consecutive overloads back off: 2s -> 4s -> 8s -> 16s -> 30s -> 30s.
        let expectedCooldowns: [Int64] = [2_000, 4_000, 8_000, 16_000, 30_000, 30_000]
        var now: Int64 = 10_150
        for cooldown in expectedCooldowns {
            let overloadAt = now + 50
            let delay = eq_overload_backoff_next_delay_ms(&backoff, overloadAt)
            XCTAssertEqual(delay, cooldown - 50, "expected cooldown \(cooldown) ms")
            now = overloadAt + delay
            eq_overload_backoff_record_recovery(&backoff, now)
        }

        // Overload right before 30 s stability window still enforces 30 s cap.
        let almostStable = now + 29_900
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, almostStable), 150)
        XCTAssertEqual(backoff.consecutive_count, 5)

        // Once 30 s passes without an overload, backoff resets cleanly to immediate 150 ms recovery.
        let afterStable = now + 30_000
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, afterStable), 150)
        XCTAssertEqual(backoff.consecutive_count, 0)
        eq_overload_backoff_record_recovery(&backoff, afterStable + 150)

        // Next rapid overload starts back at the 2 s first backoff step.
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, afterStable + 650), 1_500)
    }

    func testOverloadBackoffRespectsMinimumDebounceWhenCooldownElapsed() {
        var backoff = EqOverloadBackoff()
        eq_overload_backoff_reset(&backoff)
        eq_overload_backoff_record_recovery(&backoff, 1_000)

        // 5 s elapsed (> 2 s cooldown, < 30 s reset): still applies 150 ms burst debounce,
        // and does not reset consecutive_count.
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, 6_000), 150)
        XCTAssertEqual(backoff.consecutive_count, 1)

        // Defensive: non-monotonic timestamp never underflows.
        XCTAssertEqual(eq_overload_backoff_next_delay_ms(&backoff, 500), 2_000)
    }

    // MARK: - Latency estimation (no Bluetooth A2DP double counting)

    func testBluetoothA2DPLatencyIsNotDoubleCounted() {
        // Live SA-D40M2 metrics: 44.1 kHz, 9900-frame A2DP output latency mirrored onto aggregate input.
        var bt512 = EqLatencyInput(
            sample_rate: 44_100,
            buffer_frames: 512,
            output_device_latency: 9_900,
            output_stream_latency: 0,
            output_safety_offset: 0,
            target_input_latency: 9_900,
            aggregate_input_latency: 9_900,
            tap_stream_latency: 0,
            aggregate_input_safety_offset: 0
        )
        let est512 = eq_engine_compute_latency(&bt512)
        // Output: (9900 + 512) / 44100 = 236.10 ms; Total: (10412 + 512) / 44100 = 247.71 ms.
        XCTAssertEqual(est512.output_latency_ms, 10_412.0 * 1000.0 / 44_100.0, accuracy: 0.01)
        XCTAssertEqual(est512.estimated_total_latency_ms, 10_924.0 * 1000.0 / 44_100.0, accuracy: 0.01)
        XCTAssertLessThan(est512.estimated_total_latency_ms, 255.0)

        // Even if target_input_latency reports 0 while aggregate mirrors output_device_latency:
        bt512.target_input_latency = 0
        let estMirrored = eq_engine_compute_latency(&bt512)
        XCTAssertEqual(estMirrored.estimated_total_latency_ms, est512.estimated_total_latency_ms, accuracy: 0.001)
    }

    func testWiredDacAndBuiltInSpeakerLatencyStayAccurate() {
        // Wired USB DAC (e.g. AP6 @ 44.1 kHz, 64 frames): ~4.74 ms total (131 out + 78 capture frames).
        var dac = EqLatencyInput(
            sample_rate: 44_100,
            buffer_frames: 64,
            output_device_latency: 20,
            output_stream_latency: 0,
            output_safety_offset: 47,
            target_input_latency: 0,
            aggregate_input_latency: 0,
            tap_stream_latency: 0,
            aggregate_input_safety_offset: 14
        )
        let dacEst = eq_engine_compute_latency(&dac)
        XCTAssertEqual(dacEst.output_latency_ms, 131.0 * 1000.0 / 44_100.0, accuracy: 0.01)
        XCTAssertEqual(dacEst.estimated_total_latency_ms, 209.0 * 1000.0 / 44_100.0, accuracy: 0.01)

        // Genuine extra tap latency above mirrored device latency is preserved.
        var extraTap = EqLatencyInput(
            sample_rate: 48_000,
            buffer_frames: 128,
            output_device_latency: 100,
            output_stream_latency: 0,
            output_safety_offset: 0,
            target_input_latency: 0,
            aggregate_input_latency: 300,
            tap_stream_latency: 32,
            aggregate_input_safety_offset: 16
        )
        let extraEst = eq_engine_compute_latency(&extraTap)
        // Output: 228 frames; Capture: 128 + (300 - 100) + 32 + 16 = 376 frames; Total: 604 frames.
        XCTAssertEqual(extraEst.output_latency_ms, 228.0 * 1000.0 / 48_000.0, accuracy: 0.01)
        XCTAssertEqual(extraEst.estimated_total_latency_ms, 604.0 * 1000.0 / 48_000.0, accuracy: 0.01)

        // Invalid sample rates fail safely to 0 without NaN/Inf.
        var badRate = dac
        badRate.sample_rate = 0
        let zeroEst = eq_engine_compute_latency(&badRate)
        XCTAssertEqual(zeroEst.output_latency_ms, 0)
        XCTAssertEqual(zeroEst.estimated_total_latency_ms, 0)
    }
}
