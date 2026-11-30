import Combine
import EQCoreC
import Foundation

/// Connects the C audio engine, the profile store and the UI.
///
/// Call `start()` once at launch and `shutdown()` before the app exits.
@MainActor
public final class AudioController: ObservableObject {
    private enum DefaultsKey {
        static let bufferFrames = "targetBufferFrames"
        static let bypass = "eqBypassed"
    }

    private static let visiblePollInterval: TimeInterval = 1.0 / 20.0
    private static let hiddenPollInterval: TimeInterval = 1

    public let profileStore: ProfileStore
    public let telemetry = TelemetryModel()

    @Published public private(set) var activeProfile: EQProfile
    @Published public private(set) var currentDevice: OutputDevice?
    @Published public private(set) var engineStatus: EngineStatus = .stopped
    @Published public private(set) var lastError = ""
    /// Combined response in dB, sampled as described by `ResponseCurve`.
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

        // Parameters go in before the engine starts so the first buffer is already equalised.
        refreshOutputDevice()
        applyActiveProfile()
        startEngine()
        schedulePolling()
    }

    /// Stops and destroys the engine and saves pending profile edits. Safe to call twice.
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

    // MARK: - Popover visibility and metrics

    public func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible

        if visible {
            refreshOutputDevice()
            // Retries a failed engine, picking up a permission granted since the last attempt.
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
        // `.common` keeps meters moving while a menu is open or a fader is being dragged.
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
        // A failed start leaves the engine deaf to device changes, so watch for a new output here.
        if status.hasFailed, refreshOutputDevice() {
            restartEngine()
        }
    }

    // MARK: - Engine callbacks

    func engineDidChangeDevice(_ device: OutputDevice?) {
        guard engine != nil else { return }
        if let device {
            adopt(device)
        } else {
            refreshOutputDevice()
        }
        pollMetrics()
    }

    func engineDidChangeStatus(_ status: EngineStatus, message: String) {
        guard engine != nil else { return }
        engineStatus = status
        if status == .running {
            lastError = ""
        } else if !message.isEmpty {
            lastError = message
        }
    }

    // MARK: - Output device

    /// Reads the default output and returns whether it is now a different device.
    @discardableResult
    private func refreshOutputDevice() -> Bool {
        var info = EqDeviceInfo()
        guard eq_engine_get_default_output_device(&info) else { return false }
        let previousUID = currentDevice?.uid
        adopt(OutputDevice(info))
        return currentDevice?.uid != previousUID
    }

    /// Switches to the device's bound profile whenever the active output changes.
    private func adopt(_ device: OutputDevice) {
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

    /// `nil` when the profile's bandwidth matches no preset.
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

    /// Applies an edit. Editing the protected Flat profile forks a new profile for this device.
    private func editActiveProfile(_ change: (inout EQProfile) -> Void) {
        var edited = activeProfile
        change(&edited)
        guard edited != activeProfile else { return }

        if edited.isProtected {
            let created = profileStore.createProfile(name: currentDevice?.name ?? "Custom", from: edited)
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
        guard profileStore.renameProfile(id: activeProfile.id, name: name) else { return }
        reloadActiveProfile()
    }

    public func resetActiveProfile() {
        guard profileStore.resetProfileToFlat(id: activeProfile.id) else { return }
        reloadActiveProfile()
    }

    /// Deletes the active profile and leaves the current device on Flat.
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

    private func reloadActiveProfile() {
        guard let stored = profileStore.profile(id: activeProfile.id) else { return }
        activeProfile = stored
        applyActiveProfile()
    }

    // MARK: - Parameters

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
