import EQAppCore
import EQCoreC
import Foundation

private let presetNames = EQProfile.builtIns.map(\.id).joined(separator: "|")
private let bufferNames = BufferFrames.allCases.map { "\($0.rawValue)" }.joined(separator: "|")
private let modeNames = HeadroomMode.allCases.map(\.rawValue).joined(separator: "|")

private let usage = """
    ContourEQ — ultra-low-latency 10-band system-wide EQ CLI

    Usage: contoureq-cli [options]

      --list-devices                List output devices and exit
      --diagnose                    Run read-only health diagnostics and exit
      --window <duration>           Unified Log lookback for --diagnose (default: 10m)
      --tail <count>                Recent flight-recorder events for --diagnose (default: 30)
      --json                        Output as JSON (with --list-devices or --diagnose)
      --preset \(presetNames)
                                    EQ preset (default: flat)
      --buffer \(bufferNames)       IO buffer size in frames (default: 64)
      --mode \(modeNames)     Headroom mode (default: clean)
      --duration <seconds>          Stop automatically after this long
      -h, --help                    Show this help

    Ctrl+C stops ContourEQ and releases the system audio tap.
    """

private struct Options {
    var listDevices = false
    var diagnose = false
    var window = "10m"
    var tail = 30
    var json = false
    var preset: EQProfile = .flat
    var buffer: BufferFrames = .default
    var mode: HeadroomMode = .clean
    var duration: Double?
}

private struct DeviceListEntry: Encodable {
    let name: String
    let uid: String
    let sampleRate: Double
    let channels: UInt32
    let isDefault: Bool
    let isVirtual: Bool
}

private func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("ContourEQ: \(message)\n".utf8))
    exit(code)
}

private func parseOptions(_ arguments: [String]) -> Options {
    var options = Options()
    var iterator = arguments.makeIterator()

    func value(for flag: String) -> String {
        guard let next = iterator.next() else { fail("\(flag) needs a value\n\n\(usage)") }
        return next
    }

    while let argument = iterator.next() {
        switch argument {
        case "--list-devices":
            options.listDevices = true
        case "--diagnose":
            options.diagnose = true
        case "--window":
            let text = value(for: argument).trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.range(of: #"^[1-9][0-9]*[smhd]$"#, options: .regularExpression) != nil else {
                fail("window must look like 30s, 10m, 2h, or 1d, not '\(text)'")
            }
            options.window = text
        case "--tail":
            let text = value(for: argument)
            guard let count = Int(text), count > 0 else {
                fail("tail must be a positive integer, not '\(text)'")
            }
            options.tail = count
        case "--json":
            options.json = true
        case "--preset":
            let raw = value(for: argument).lowercased()
            guard let preset = EQProfile.builtIns.first(where: { $0.id == raw }) else {
                fail("unknown preset '\(raw)' (expected \(presetNames))")
            }
            options.preset = preset
        case "--buffer":
            let text = value(for: argument)
            guard let raw = Int(text), let buffer = BufferFrames(rawValue: raw) else {
                fail("buffer must be \(bufferNames), not '\(text)'")
            }
            options.buffer = buffer
        case "--mode":
            let raw = value(for: argument).lowercased()
            guard let mode = HeadroomMode(rawValue: raw) else {
                fail("unknown mode '\(raw)' (expected \(modeNames))")
            }
            options.mode = mode
        case "--duration":
            let text = value(for: argument)
            guard let seconds = Double(text), seconds.isFinite, seconds > 0 else {
                fail("duration must be a positive number of seconds, not '\(text)'")
            }
            options.duration = seconds
        case "-h", "--help":
            print(usage)
            exit(0)
        default:
            fail("unknown option '\(argument)'\n\n\(usage)")
        }
    }
    if options.listDevices && options.diagnose {
        fail("--list-devices and --diagnose cannot be combined")
    }
    if options.json && !options.listDevices && !options.diagnose {
        fail("--json is only valid with --list-devices or --diagnose")
    }
    return options
}

private func transportName(_ transport: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: transport >> $0) }
    guard bytes.allSatisfy({ (32..<127).contains($0) }) else { return "unknown" }
    return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
}

private func listDevices(asJSON: Bool) {
    let total = eq_engine_list_output_devices(nil, 0)
    var devices = [EqDeviceInfo](repeating: EqDeviceInfo(), count: total + 4)
    let count = devices.withUnsafeMutableBufferPointer {
        eq_engine_list_output_devices($0.baseAddress, $0.count)
    }
    var current = EqDeviceInfo()
    let hasDefault = eq_engine_get_default_output_device(&current)

    if asJSON {
        let entries = devices.prefix(count).map { device in
            DeviceListEntry(
                name: string(fromCCharArray: device.name),
                uid: string(fromCCharArray: device.uid),
                sampleRate: device.sample_rate.isFinite ? device.sample_rate : 0,
                channels: device.channels,
                isDefault: hasDefault && device.device_id == current.device_id,
                isVirtual: device.is_virtual
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(entries)
            if let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } catch {
            fail("could not encode device list: \(error.localizedDescription)", code: 1)
        }
        return
    }

    print("\(count) output device(s):")
    for device in devices.prefix(count) {
        var tags = ""
        if hasDefault && device.device_id == current.device_id { tags += " [DEFAULT]" }
        if device.is_virtual { tags += " [VIRTUAL]" }
        let rate = device.sample_rate.isFinite && device.sample_rate >= 0
            ? Int(device.sample_rate.rounded())
            : 0
        print("  \(string(fromCCharArray: device.name))\(tags)")
        print("    id: \(device.device_id)  transport: \(transportName(device.transport_type))  "
            + "rate: \(rate) Hz  channels: \(device.channels)")
        print("    uid: \(string(fromCCharArray: device.uid))")
    }
}

private func statusName(_ status: EqEngineStatus) -> String {
    switch status {
    case EQ_STATUS_STOPPED: return "STOPPED"
    case EQ_STATUS_RUNNING: return "RUNNING"
    case EQ_STATUS_NO_PERMISSION: return "NO PERMISSION"
    case EQ_STATUS_RECOVERING: return "RECOVERING"
    default: return "ERROR"
    }
}

private func statusLine(_ m: EqMetrics) -> String {
    var line = String(
        format: "%@ | %@ | %.0f Hz | %u fr | out %.2f ms, total ~%.2f ms | preamp %+.1f dB | "
            + "peak in %.1f / out %.1f dBFS | cb %llu",
        statusName(m.status), string(fromCCharArray: m.active_device_name), m.sample_rate, m.buffer_frames,
        m.output_latency_ms, m.estimated_total_latency_ms, m.effective_preamp_db,
        m.input_peak_dbfs, m.output_peak_dbfs, m.callbacks_processed)
    if m.clipping_prevented { line += " | limited" }
    if m.recovery_count > 0 { line += " | recoveries \(m.recovery_count)" }
    let error = string(fromCCharArray: m.last_error)
    if !error.isEmpty { line += " | \(error)" }
    return line
}

private struct EngineHandle: @unchecked Sendable {
    let raw: OpaquePointer
}

private func runDiagnosticSession(_ options: Options) -> Never {
    guard let rawEngine = eq_engine_create() else {
        fail("could not create the audio engine", code: 1)
    }
    let engine = EngineHandle(raw: rawEngine)

    var profile = options.preset
    profile.headroomMode = options.mode
    var params = profile.toCParams(bypass: false)
    eq_engine_set_params(engine.raw, &params)

    let interactive = isatty(STDOUT_FILENO) != 0
    let shutdown: @Sendable (String) -> Never = { reason in
        eq_engine_stop(engine.raw)
        eq_engine_destroy(engine.raw)
        print("\(interactive ? "\n" : "")\(reason): ContourEQ stopped, system audio tap released.")
        exit(0)
    }

    // Installed before start so an early Ctrl+C is queued and still releases the tap.
    let signalSources: [any DispatchSourceSignal] = [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { shutdown("Signal \(number)") }
        source.resume()
        return source
    }

    eq_engine_set_status_change_callback(engine.raw, { status, message, _ in
        let text = message.map { String(cString: $0) } ?? ""
        FileHandle.standardError.write(Data("\n[status] \(statusName(status)): \(text)\n".utf8))
    }, nil)

    eq_engine_set_device_change_callback(engine.raw, { device, _, _ in
        if let device = device?.pointee {
            FileHandle.standardError.write(
                Data("\n[device] default output is now \(string(fromCCharArray: device.name))\n".utf8)
            )
        }
        return false
    }, nil)

    print("ContourEQ: starting (preset \(options.preset.id), mode \(options.mode.rawValue), buffer \(options.buffer.rawValue) frames). Press Ctrl+C to stop.")
    guard eq_engine_start(engine.raw, UInt32(options.buffer.rawValue)) else {
        var metrics = EqMetrics()
        eq_engine_get_metrics(engine.raw, &metrics)
        let reason = "\(statusName(metrics.status)): \(string(fromCCharArray: metrics.last_error))"
        eq_engine_destroy(engine.raw)
        fail("could not start. \(reason)", code: 1)
    }

    let ticker = DispatchSource.makeTimerSource(queue: .main)
    ticker.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
    ticker.setEventHandler {
        var metrics = EqMetrics()
        eq_engine_get_metrics(engine.raw, &metrics)
        if interactive {
            // Clear and redraw in place, with terminal line wrapping off while writing.
            print("\r\u{1B}[2K\u{1B}[?7l\(statusLine(metrics))\u{1B}[?7h", terminator: "")
            fflush(stdout)
        } else {
            print(statusLine(metrics))
        }
    }
    ticker.resume()

    if let duration = options.duration {
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            shutdown("Duration elapsed")
        }
    }

    // A real run loop (not dispatchMain) so NSWorkspace sleep/wake notifications can be delivered.
    withExtendedLifetime((signalSources, ticker)) {
        RunLoop.main.run()
    }
    exit(0)
}

private let options = parseOptions(Array(CommandLine.arguments.dropFirst()))
setvbuf(stdout, nil, _IOLBF, 0)

if options.listDevices {
    listDevices(asJSON: options.json)
    exit(0)
}

if options.diagnose {
    DiagnosticRunner.run(window: options.window, tail: options.tail, asJSON: options.json)
    exit(0)
}

runDiagnosticSession(options)
