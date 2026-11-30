import Foundation
import EQCoreC

let usage = """
    Contour — ultra-low-latency 10-band system-wide EQ CLI

    Usage: eqrs-cli [options]

      --list-devices                List output devices and exit
      --preset flat|bass-boost|warm EQ preset (default: flat)
      --buffer 64|128|256           IO buffer size in frames (default: 64)
      --mode clean|punch|manual     Headroom mode (default: clean)
      --duration <seconds>          Stop automatically after this long
      -h, --help                    Show this help

    Ctrl+C stops Contour and releases the system audio tap.
    """

enum Preset: String {
    case flat
    case bassBoost = "bass-boost"
    case warm

    func makeParams(mode: EqHeadroomMode) -> EqParams {
        var params = eq_params_default_flat()
        params.headroom_mode = mode
        let gains: [Float]
        switch self {
        case .flat:
            return params
        case .bassBoost:
            gains = [5.0, 4.5, 3.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
        case .warm:
            gains = [2.5, 3.0, 2.0, 1.0, 0.0, -0.5, -1.0, -1.5, -2.0, -2.0]
        }
        precondition(gains.count == Int(EQ_NUM_BANDS))
        withUnsafeMutableBytes(of: &params.gains_db) { raw in
            let buffer = raw.bindMemory(to: Float.self)
            for i in 0..<Int(EQ_NUM_BANDS) { buffer[i] = gains[i] }
        }
        return params
    }
}

enum HeadroomArg: String {
    case clean
    case punch
    case manual

    var cValue: EqHeadroomMode {
        switch self {
        case .clean: return EQ_HEADROOM_CLEAN
        case .punch: return EQ_HEADROOM_PUNCH
        case .manual: return EQ_HEADROOM_MANUAL
        }
    }
}

struct Options {
    var listDevices = false
    var preset: Preset = .flat
    var buffer: UInt32 = 64
    var mode: HeadroomArg = .clean
    var duration: Double?
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("Contour: \(message)\n".utf8))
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
            let raw = value(for: argument)
            guard let preset = Preset(rawValue: raw) else {
                fail("unknown preset '\(raw)' (expected flat, bass-boost, or warm)")
            }
            options.preset = preset
        case "--buffer":
            let text = value(for: argument)
            guard let frames = UInt32(text), [64, 128, 256].contains(frames) else {
                fail("buffer must be 64, 128 or 256, not '\(text)'")
            }
            options.buffer = frames
        case "--mode":
            let raw = value(for: argument)
            guard let mode = HeadroomArg(rawValue: raw) else {
                fail("unknown mode '\(raw)' (expected clean, punch, or manual)")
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
        let rate = device.sample_rate.isFinite && device.sample_rate >= 0
            ? Int(device.sample_rate.rounded())
            : 0
        print("  \(string(fromCArray: device.name))\(tags)")
        print("    id: \(device.device_id)  transport: \(transportName(device.transport_type))  "
            + "rate: \(rate) Hz  channels: \(device.channels)")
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

guard let engine = eq_engine_create() else { fail("could not create the audio engine", code: 1) }

var params = options.preset.makeParams(mode: options.mode.cValue)
eq_engine_set_params(engine, &params)

let interactive = isatty(STDOUT_FILENO) != 0

func shutdown(_ reason: String) -> Never {
    eq_engine_stop(engine)
    eq_engine_destroy(engine)
    print("\(interactive ? "\n" : "")\(reason): Contour stopped, system audio tap released.")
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

print("Contour: starting (preset \(options.preset.rawValue), mode \(options.mode.rawValue), buffer \(options.buffer) frames). Press Ctrl+C to stop.")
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
