import Foundation
import EQCoreC

let usage = """
    Usage: eqrs-cli [options]

      --list-devices              List output devices and exit
      --preset s15|flat           EQ preset (default: s15)
      --buffer 64|128|256         IO buffer size in frames (default: 64)
      --mode clean|punch|manual   Headroom mode (default: clean)
      --duration <seconds>        Stop automatically after this long
      -h, --help                  Show this help

    Ctrl+C stops the engine and releases the system audio tap.
    """

struct Options {
    var listDevices = false
    var preset = "s15"
    var buffer: UInt32 = 64
    var mode = EQ_HEADROOM_CLEAN
    var duration: Double?
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("eqrs-cli: \(message)\n".utf8))
    exit(code)
}

func parseOptions(_ arguments: [String]) -> Options {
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
        case "--preset":
            let preset = value(for: argument)
            guard ["s15", "flat"].contains(preset) else { fail("unknown preset '\(preset)'") }
            options.preset = preset
        case "--buffer":
            let text = value(for: argument)
            guard let frames = UInt32(text), [64, 128, 256].contains(frames) else {
                fail("buffer must be 64, 128 or 256, not '\(text)'")
            }
            options.buffer = frames
        case "--mode":
            let mode = value(for: argument)
            switch mode {
            case "clean": options.mode = EQ_HEADROOM_CLEAN
            case "punch": options.mode = EQ_HEADROOM_PUNCH
            case "manual": options.mode = EQ_HEADROOM_MANUAL
            default: fail("unknown mode '\(mode)'")
            }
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
    return options
}

/// Reads a fixed-size, NUL-terminated C char array (imported as a tuple).
func string<T>(fromCArray array: T) -> String {
    withUnsafeBytes(of: array) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

func transportName(_ transport: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: transport >> $0) }
    guard bytes.allSatisfy({ (32..<127).contains($0) }) else { return "unknown" }
    return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
}

func listDevices() {
    let total = eq_engine_list_output_devices(nil, 0)
    var devices = [EqDeviceInfo](repeating: EqDeviceInfo(), count: total + 4)
    let count = devices.withUnsafeMutableBufferPointer {
        eq_engine_list_output_devices($0.baseAddress, $0.count)
    }
    var current = EqDeviceInfo()
    let hasDefault = eq_engine_get_default_output_device(&current)

    print("\(count) output device(s):")
    for device in devices.prefix(count) {
        var tags = ""
        if hasDefault && device.device_id == current.device_id { tags += " [DEFAULT]" }
        if device.is_virtual { tags += " [VIRTUAL]" }
        print("  \(string(fromCArray: device.name))\(tags)")
        print("    id: \(device.device_id)  transport: \(transportName(device.transport_type))  "
            + "rate: \(Int(device.sample_rate)) Hz  channels: \(device.channels)")
        print("    uid: \(string(fromCArray: device.uid))")
    }
}

func statusName(_ status: EqEngineStatus) -> String {
    switch status {
    case EQ_STATUS_STOPPED: return "STOPPED"
    case EQ_STATUS_RUNNING: return "RUNNING"
    case EQ_STATUS_NO_PERMISSION: return "NO PERMISSION"
    case EQ_STATUS_RECOVERING: return "RECOVERING"
    default: return "ERROR"
    }
}

func statusLine(_ m: EqMetrics) -> String {
    var line = String(
        format: "%@ | %@ | %.0f Hz | %u fr | out %.2f ms, total ~%.2f ms | preamp %+.1f dB | "
            + "peak in %.1f / out %.1f dBFS | cb %llu",
        statusName(m.status), string(fromCArray: m.active_device_name), m.sample_rate, m.buffer_frames,
        m.output_latency_ms, m.estimated_total_latency_ms, m.effective_preamp_db,
        m.input_peak_dbfs, m.output_peak_dbfs, m.callbacks_processed)
    if m.clipping_prevented { line += " | limited" }
    if m.recovery_count > 0 { line += " | recoveries \(m.recovery_count)" }
    let error = string(fromCArray: m.last_error)
    if !error.isEmpty { line += " | \(error)" }
    return line
}

let options = parseOptions(Array(CommandLine.arguments.dropFirst()))
setvbuf(stdout, nil, _IOLBF, 0)

if options.listDevices {
    listDevices()
    exit(0)
}

guard let engine = eq_engine_create() else { fail("could not create the engine", code: 1) }

var params = options.preset == "flat" ? eq_params_default_flat() : eq_params_default_s15_ap6()
params.headroom_mode = options.mode
eq_engine_set_params(engine, &params)

let interactive = isatty(STDOUT_FILENO) != 0

func shutdown(_ reason: String) -> Never {
    eq_engine_stop(engine)
    eq_engine_destroy(engine)
    print("\(interactive ? "\n" : "")\(reason): engine stopped, system audio tap released.")
    exit(0)
}

// Installed before start so an early Ctrl+C is queued and still releases the tap.
let signalSources: [DispatchSourceSignal] = [SIGINT, SIGTERM, SIGHUP].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { shutdown("Signal \(number)") }
    source.resume()
    return source
}

eq_engine_set_status_change_callback(engine, { status, message, _ in
    let text = message.map { String(cString: $0) } ?? ""
    FileHandle.standardError.write(Data("\n[status] \(statusName(status)): \(text)\n".utf8))
}, nil)

eq_engine_set_device_change_callback(engine, { device, _ in
    guard let device = device?.pointee else { return }
    FileHandle.standardError.write(Data("\n[device] default output is now \(string(fromCArray: device.name))\n".utf8))
}, nil)

print("Starting: preset \(options.preset), buffer \(options.buffer) frames. Press Ctrl+C to stop.")
guard eq_engine_start(engine, options.buffer) else {
    var metrics = EqMetrics()
    eq_engine_get_metrics(engine, &metrics)
    let reason = "\(statusName(metrics.status)): \(string(fromCArray: metrics.last_error))"
    eq_engine_destroy(engine)
    fail("could not start. \(reason)", code: 1)
}

let ticker = DispatchSource.makeTimerSource(queue: .main)
ticker.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
ticker.setEventHandler {
    var metrics = EqMetrics()
    eq_engine_get_metrics(engine, &metrics)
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
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { shutdown("Duration elapsed") }
}

// A real run loop (not dispatchMain) so NSWorkspace sleep/wake notifications can be delivered.
withExtendedLifetime((signalSources, ticker)) {
    RunLoop.main.run()
}
