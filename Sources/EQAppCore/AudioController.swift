import Combine
import EQCoreC
import Foundation

// MARK: - Telemetry model (isolated 20 Hz updates)

/// Fast-changing engine readings, isolated from `AudioController` so 20 Hz meter ticks
/// only redraw the telemetry and preamp views.
@MainActor
public final class TelemetryModel: ObservableObject {
    @Published public private(set) var value = EngineTelemetry()

    private static let meterFallDbPerSecond: Float = 30
    private static let clipHold: TimeInterval = 1.5

    private var lastUpdate: TimeInterval?
    private var clipHoldUntil: TimeInterval = 0

    public init() {}

    func update(with metrics: EqMetrics, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let elapsed = Float(max(now - (lastUpdate ?? now), 0))
        lastUpdate = now

        let isRunning = EngineStatus(metrics.status) == .running
        var next = EngineTelemetry()
        next.sampleRate = metrics.sample_rate
        next.bufferFrames = Int(metrics.buffer_frames)
        next.outputLatencyMs = metrics.output_latency_ms
        next.totalLatencyMs = metrics.estimated_total_latency_ms
        next.effectivePreampDb = metrics.effective_preamp_db

        if isRunning {
            if metrics.clipping_prevented {
                clipHoldUntil = now + Self.clipHold
            }
            next.inputPeakDb = meterLevel(metrics.input_peak_dbfs, previous: value.inputPeakDb, elapsed: elapsed)
            next.outputPeakDb = meterLevel(metrics.output_peak_dbfs, previous: value.outputPeakDb, elapsed: elapsed)
            next.clippingPrevented = now < clipHoldUntil
        } else {
            clipHoldUntil = 0
        }

        if next != value {
            value = next
        }
    }

    /// Instant attack, smooth linear decay.
    private func meterLevel(_ peak: Float, previous: Float, elapsed: Float) -> Float {
        let current = peak.isFinite ? peak : EngineTelemetry.silenceDb
        let fallen = previous - Self.meterFallDbPerSecond * elapsed
        return max(current, fallen, EngineTelemetry.silenceDb)
    }
}

// MARK: - C callback bridge

/// Opaque `ctx` handed to the C engine. Held via one retained `Unmanaged` reference until
/// `eq_engine_destroy` completes, while holding only a weak reference to `AudioController`.
private final class EngineCallbackContext: @unchecked Sendable {
    @MainActor weak var controller: AudioController?
}

// File-scope `@convention(c)` trampolines carry no actor isolation because the C engine
// invokes them on its serial notification queue.

private let engineDeviceDidChange: @convention(c) (UnsafePointer<EqDeviceInfo>?, UnsafeMutableRawPointer?) -> Void = {
    devicePointer, opaque in
    guard let opaque else { return }
    let context = Unmanaged<EngineCallbackContext>.fromOpaque(opaque).takeUnretainedValue()
    // Copy the C struct immediately before hopping to the main actor.
    let device = devicePointer.map { OutputDevice($0.pointee) }

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            context.controller?.engineDidChangeDevice(device)
        }
    }
}

private let engineStatusDidChange: @convention(c) (EqEngineStatus, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = {
    status, messagePointer, opaque in
    guard let opaque else { return }
    let context = Unmanaged<EngineCallbackContext>.fromOpaque(opaque).takeUnretainedValue()
    let message = messagePointer.map { String(cString: $0) } ?? ""
    let newStatus = EngineStatus(status)

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            context.controller?.engineDidChangeStatus(newStatus, message: message)
        }
    }
}

// MARK: - AudioController

/// Bridges the C audio engine (`EqEngine`), `ProfileStore`, and the SwiftUI interface.
///
/// Call `start()` once at launch and `shutdown()` before process exit.
@MainActor
public final class AudioController: ObservableObject {
    private enum DefaultsKey {
        static let bufferFrames = "targetBufferFrames"
        static let bypass = "eqBypassed"
    }

    private static let visiblePollInterval: TimeInterval = 1.0 / 20.0
    private static let hiddenPollInterval: TimeInterval = 1.0

    public let profileStore: ProfileStore
    public let telemetry = TelemetryModel()

    @Published public private(set) var activeProfile: EQProfile
    @Published public private(set) var currentDevice: OutputDevice?
    @Published public private(set) var engineStatus: EngineStatus = .stopped
    @Published public private(set) var lastError = ""
    /// Combined filter response in dB, aligned with the 10 fader columns.
    @Published public private(set) var responseCurve: [Float] = []
    @Published public private(set) var isPopoverVisible = false
    /// Name of a physical AP6 output, when one is connected alongside a virtual route.
    @Published public private(set) var preferredPhysicalDeviceName: String?
    @Published private var dismissedVirtualDeviceUIDs: Set<String> = []

    @Published public var isBypassed: Bool {
        didSet {
            guard isBypassed != oldValue else { return }
            defaults.set(isBypassed, forKey: DefaultsKey.bypass)
            applyActiveProfile()
        }
    }

    @Published public var bufferFrames: BufferFrames {
        didSet {
            guard bufferFrames != oldValue else { return }
            defaults.set(bufferFrames.rawValue, forKey: DefaultsKey.bufferFrames)
            if let engine {
                eq_engine_set_buffer_frames(engine, UInt32(bufferFrames.rawValue))
            }
        }
    }

    private let defaults: UserDefaults
    private var engine: OpaquePointer?
    private var callbackContext: Unmanaged<EngineCallbackContext>?
    private var pollTimer: Timer?
    private var curveSampleRate: Double = 48_000
    private var storeObservation: AnyCancellable?

    public init(profileStore: ProfileStore? = nil, defaults: UserDefaults = .standard) {
        let store = profileStore ?? ProfileStore()
        self.profileStore = store
        self.defaults = defaults

        bufferFrames = BufferFrames(rawValue: defaults.integer(forKey: DefaultsKey.bufferFrames)) ?? .default
        isBypassed = defaults.bool(forKey: DefaultsKey.bypass)
        activeProfile = store.flatProfile

        storeObservation = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        refreshResponseCurve()
    }

    // MARK: - Derived state

    public var isEnabled: Bool {
        get { !isBypassed }
        set { isBypassed = !newValue }
    }

    public var isUsingVirtualDevice: Bool {
        currentDevice?.isVirtualRoute ?? false
    }

    public var showsVirtualDeviceTip: Bool {
        guard isUsingVirtualDevice, let uid = currentDevice?.uid else { return false }
        return !dismissedVirtualDeviceUIDs.contains(uid)
    }

    public func dismissVirtualDeviceTip() {
        guard let uid = currentDevice?.uid else { return }
        dismissedVirtualDeviceUIDs.insert(uid)
    }

    // MARK: - Lifecycle

    public func start() {
        guard engine == nil else { return }
        guard let created = eq_engine_create() else {
            engineStatus = .error
            lastError = "The audio engine couldn't be created."
            return
        }
        engine = created

        let context = EngineCallbackContext()
        context.controller = self
        let retained = Unmanaged.passRetained(context)
        callbackContext = retained
        eq_engine_set_device_change_callback(created, engineDeviceDidChange, retained.toOpaque())
        eq_engine_set_status_change_callback(created, engineStatusDidChange, retained.toOpaque())

        // Push initial parameters before starting IO so the first buffer is already equalised.
        refreshOutputDevice()
        applyActiveProfile()
        startEngine()
        schedulePolling()
    }

    /// Stops and destroys the engine and flushes pending profile edits. Safe to call twice.
    public func shutdown() {
        pollTimer?.invalidate()
        pollTimer = nil

        if let engine {
            eq_engine_set_device_change_callback(engine, nil, nil)
            eq_engine_set_status_change_callback(engine, nil, nil)
            eq_engine_stop(engine)
            eq_engine_destroy(engine)
            self.engine = nil
        }
        callbackContext?.release()
        callbackContext = nil

        engineStatus = .stopped
        profileStore.flush()
    }

    public func restartEngine() {
        guard let engine else {
            start()
            return
        }
        eq_engine_stop(engine)
        applyActiveProfile()
        startEngine()
    }

    private func startEngine() {
        guard let engine else { return }
        _ = eq_engine_start(engine, UInt32(bufferFrames.rawValue))
        pollMetrics()
    }

    // MARK: - Popover visibility & metrics

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible

        if visible {
            refreshOutputDevice()
            // Retries a failed engine, picking up Audio Capture permission granted in System Settings.
            if engineStatus.hasFailed {
                restartEngine()
            }
            pollMetrics()
        } else {
            profileStore.flush()
        }

        if engine != nil {
            schedulePolling()
        }
    }

    private func schedulePolling() {
        pollTimer?.invalidate()
        let interval = isPopoverVisible ? Self.visiblePollInterval : Self.hiddenPollInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollMetrics()
            }
        }
        timer.tolerance = interval * (isPopoverVisible ? 0.1 : 0.5)
        // `.common` keeps meters responsive while a menu is open or a fader is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollMetrics() {
        guard let engine else { return }
        var metrics = EqMetrics()
        eq_engine_get_metrics(engine, &metrics)

        telemetry.update(with: metrics)

        let status = EngineStatus(metrics.status)
        if status != engineStatus {
            engineStatus = status
        }

        let error = string(fromCCharArray: metrics.last_error)
        if !error.isEmpty {
            if error != lastError { lastError = error }
        } else if status == .running, !lastError.isEmpty {
            lastError = ""
        }

        if metrics.sample_rate > 0, metrics.sample_rate != curveSampleRate {
            curveSampleRate = metrics.sample_rate
            refreshResponseCurve()
        }

        // If the engine failed on the prior device, watch for a new output and retry automatically.
        if status.hasFailed, refreshOutputDevice() {
            restartEngine()
        }
    }

    // MARK: - Engine callbacks

    fileprivate func engineDidChangeDevice(_ device: OutputDevice?) {
        guard engine != nil else { return }
        if let device {
            adopt(device)
        } else {
            refreshOutputDevice()
        }
        pollMetrics()
    }

    fileprivate func engineDidChangeStatus(_ status: EngineStatus, message: String) {
        guard engine != nil else { return }
        if status != engineStatus {
            engineStatus = status
        }
        if status == .running {
            if !lastError.isEmpty { lastError = "" }
        } else if !message.isEmpty, message != lastError {
            lastError = message
        }
    }

    // MARK: - Output device

    /// Reads the default output device and returns whether its UID changed.
    @discardableResult
    private func refreshOutputDevice() -> Bool {
        var info = EqDeviceInfo()
        guard eq_engine_get_default_output_device(&info) else { return false }
        let previousUID = currentDevice?.uid
        adopt(OutputDevice(info))
        return currentDevice?.uid != previousUID
    }

    /// Switches to the device's bound profile (or Flat for unseen devices) whenever output changes.
    func adopt(_ device: OutputDevice) {
        guard device != currentDevice else { return }
        let isNewOutput = device.uid != currentDevice?.uid
        currentDevice = device

        if device.sampleRate > 0 {
            curveSampleRate = device.sampleRate
        }
        preferredPhysicalDeviceName = device.isVirtualRoute ? physicalAP6Name() : nil

        if isNewOutput {
            activeProfile = profileStore.profileForDevice(uid: device.uid, name: device.name)
            applyActiveProfile()
        } else {
            refreshResponseCurve()
        }
    }

    private func physicalAP6Name() -> String? {
        var infos = [EqDeviceInfo](repeating: EqDeviceInfo(), count: 32)
        let found = infos.withUnsafeMutableBufferPointer { buffer in
            eq_engine_list_output_devices(buffer.baseAddress, buffer.count)
        }
        return infos.prefix(min(found, infos.count))
            .map(OutputDevice.init)
            .first { !$0.isVirtualRoute && $0.name.localizedCaseInsensitiveContains("AP6") }?
            .name
    }

    // MARK: - Editing the active profile

    public var activeProfileID: UUID {
        get { activeProfile.id }
        set { selectProfile(id: newValue) }
    }

    public var headroomMode: HeadroomMode {
        get { activeProfile.headroomMode }
        set { editActiveProfile { $0.headroomMode = newValue } }
    }

    public var manualPreampDb: Float {
        get { activeProfile.manualPreampDb }
        set { editActiveProfile { $0.manualPreampDb = newValue } }
    }

    /// `nil` when the active profile's bandwidth matches no preset.
    public var bandwidthPreset: BandwidthPreset? {
        get { BandwidthPreset.allCases.first { $0.octaves == activeProfile.bandwidthOct } }
        set {
            guard let newValue else { return }
            editActiveProfile { $0.bandwidthOct = newValue.octaves }
        }
    }

    public func setGain(_ gainDb: Float, band: Int) {
        guard activeProfile.gainsDb.indices.contains(band) else { return }
        editActiveProfile { $0.gainsDb[band] = gainDb }
    }

    /// Applies an edit. Editing a built-in preset smoothly forks a personal profile named after
    /// the current output device and binds it so that output remembers its curve automatically.
    private func editActiveProfile(_ change: (inout EQProfile) -> Void) {
        var edited = activeProfile
        change(&edited)
        guard edited != activeProfile else { return }

        if edited.isProtected {
            let forkName = currentDevice?.name ?? "Custom"
            let created = profileStore.createProfile(name: forkName, from: edited)
            activate(created)
        } else {
            profileStore.updateProfile(edited)
            activeProfile = edited
            applyActiveProfile()
        }
    }

    // MARK: - Profile management

    /// Selects a profile and binds it to the current output device.
    public func selectProfile(id: UUID) {
        guard let profile = profileStore.profile(id: id) else { return }
        activate(profile)
    }

    public func createProfile(named name: String) {
        activate(profileStore.createProfile(name: name))
    }

    public func duplicateActiveProfile() {
        activate(profileStore.duplicateProfile(activeProfile))
    }

    public func renameActiveProfile(to name: String) {
        guard profileStore.renameProfile(id: activeProfile.id, name: name),
              let updated = profileStore.profile(id: activeProfile.id)
        else { return }
        activeProfile = updated
    }

    public func resetActiveProfile() {
        guard profileStore.resetProfileToFlat(id: activeProfile.id),
              let updated = profileStore.profile(id: activeProfile.id)
        else { return }
        activeProfile = updated
        applyActiveProfile()
    }

    /// Deletes the active custom profile and returns the current output to Flat.
    public func deleteActiveProfile() {
        guard profileStore.deleteProfile(id: activeProfile.id) else { return }
        activate(profileStore.flatProfile)
    }

    private func activate(_ profile: EQProfile) {
        if let uid = currentDevice?.uid {
            profileStore.bindProfile(profile.id, toDeviceUID: uid)
        }
        activeProfile = profile
        applyActiveProfile()
    }

    // MARK: - DSP parameters & curve

    private func applyActiveProfile() {
        if let engine {
            var params = activeProfile.toCParams(bypass: isBypassed)
            eq_engine_set_params(engine, &params)
        }
        refreshResponseCurve()
    }

    private func refreshResponseCurve() {
        let curve = ResponseCurve.magnitudes(
            params: activeProfile.toCParams(bypass: isBypassed),
            sampleRate: curveSampleRate
        )
        if curve != responseCurve {
            responseCurve = curve
        }
    }
}
