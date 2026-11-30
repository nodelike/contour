import EQCoreC
import XCTest
@testable import EQAppCore

@MainActor
final class ProfileStoreTests: XCTestCase {
    private let flatCurve = [Float](repeating: 0, count: EQBands.count)

    private var directory: URL!
    private var fileURL: URL { directory.appending(path: "nested/profiles.json") }
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "contoureq-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defaultsSuiteName = "com.nodelike.contoureq.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        if let defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
    }

    private func makeStore(
        saveDelay: Duration = .zero,
        reloadDebounce: Duration = .milliseconds(30),
        watchForChanges: Bool = false
    ) -> ProfileStore {
        ProfileStore(
            fileURL: fileURL,
            saveDelay: saveDelay,
            reloadDebounce: reloadDebounce,
            watchForChanges: watchForChanges
        )
    }

    private func makeController(
        saveDelay: Duration = .zero,
        watchForChanges: Bool = false
    ) -> AudioController {
        AudioController(
            profileStore: makeStore(saveDelay: saveDelay, watchForChanges: watchForChanges),
            defaults: defaults
        )
    }

    private func writeConfig(_ json: String, atomically: Bool = true) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(json.utf8).write(to: fileURL, options: atomically ? .atomic : [])
    }

    private func makeCDeviceInfo(uid: String, name: String, sampleRate: Double = 48_000) -> EqDeviceInfo {
        var info = EqDeviceInfo()
        info.sample_rate = sampleRate
        info.channels = 2
        withUnsafeMutableBytes(of: &info.uid) { raw in
            let bytes = Array(uid.utf8.prefix(raw.count - 1))
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        withUnsafeMutableBytes(of: &info.name) { raw in
            let bytes = Array(name.utf8.prefix(raw.count - 1))
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return info
    }

    // MARK: - Universal built-ins & config path

    func testFreshStoreHasUniversalBuiltInsWithReadableIDs() {
        let store = makeStore()
        XCTAssertEqual(store.profiles.map(\.id), ["flat", "bass-boost", "warm", "vocal-clarity"])
        XCTAssertEqual(store.profiles.map(\.name), ["Flat", "Bass Boost", "Warm", "Vocal Clarity"])
        XCTAssertTrue(store.profiles.allSatisfy(\.isBuiltIn))
        XCTAssertTrue(store.profiles.allSatisfy(\.isProtected))
        XCTAssertTrue(store.customProfiles.isEmpty)
        XCTAssertTrue(store.deviceBindings.isEmpty)
        XCTAssertTrue(store.deviceNameBindings.isEmpty)
    }

    func testDefaultFileURLHonorsXDGConfigHomeAndFallsBackToDotConfig() {
        let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)

        let fallback = ProfileStore.defaultFileURL(environment: [:], homeDirectory: home)
        XCTAssertEqual(fallback.path(percentEncoded: false), "/Users/example/.config/contoureq/profiles.json")
        let legacyFallback = ProfileStore.legacyFileURL(environment: [:], homeDirectory: home)
        XCTAssertEqual(legacyFallback.path(percentEncoded: false), "/Users/example/.config/contour/profiles.json")

        let xdg = ProfileStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg"],
            homeDirectory: home
        )
        XCTAssertEqual(xdg.path(percentEncoded: false), "/tmp/custom-xdg/contoureq/profiles.json")
        let legacyXdg = ProfileStore.legacyFileURL(
            environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg"],
            homeDirectory: home
        )
        XCTAssertEqual(legacyXdg.path(percentEncoded: false), "/tmp/custom-xdg/contour/profiles.json")

        let blankXdg = ProfileStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "   "],
            homeDirectory: home
        )
        XCTAssertEqual(blankXdg.path(percentEncoded: false), "/Users/example/.config/contoureq/profiles.json")
    }

    func testMigratesLegacyContourConfigWhenNewConfigDoesNotExist() throws {
        let legacyURL = directory.appending(path: "contour/profiles.json", directoryHint: .notDirectory)
        let newURL = directory.appending(path: "contoureq/profiles.json", directoryHint: .notDirectory)

        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let legacyJSON = """
        {
          "version": 1,
          "profiles": [
            { "id": "legacy-dac", "name": "Legacy DAC", "gainsDb": [4, 3, 1, 0, 0, 0, 0, 1, 2, 1], "headroomMode": "punch" }
          ],
          "deviceBindings": { "uid:legacy": "legacy-dac" },
          "deviceNameBindings": { "USB DAC": "legacy-dac" }
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyURL, options: .atomic)

        let store = ProfileStore(
            fileURL: newURL,
            legacyFileURL: legacyURL,
            saveDelay: .zero,
            watchForChanges: false
        )

        XCTAssertNil(store.persistenceError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: newURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path(percentEncoded: false)))
        let migrated = try XCTUnwrap(store.profile(id: "legacy-dac"))
        XCTAssertEqual(migrated.name, "Legacy DAC")
        XCTAssertEqual(migrated.gainsDb[0], 4)
        XCTAssertEqual(migrated.headroomMode, .punch)
        XCTAssertEqual(store.deviceBindings["uid:legacy"], "legacy-dac")
        XCTAssertEqual(store.deviceNameBindings["USB DAC"], "legacy-dac")
    }

    func testMigrationDoesNotOverwriteExistingContourEQConfig() throws {
        let legacyURL = directory.appending(path: "contour/profiles.json", directoryHint: .notDirectory)
        let newURL = directory.appending(path: "contoureq/profiles.json", directoryHint: .notDirectory)

        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: newURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("""
        {
          "profiles": [{ "id": "from-legacy", "name": "From Legacy", "gainsDb": [9] }]
        }
        """.utf8).write(to: legacyURL, options: .atomic)
        try Data("""
        {
          "profiles": [{ "id": "from-new", "name": "From New", "gainsDb": [2] }]
        }
        """.utf8).write(to: newURL, options: .atomic)

        let store = ProfileStore(
            fileURL: newURL,
            legacyFileURL: legacyURL,
            saveDelay: .zero,
            watchForChanges: false
        )

        XCTAssertNil(store.persistenceError)
        XCTAssertNotNil(store.profile(id: "from-new"))
        XCTAssertNil(store.profile(id: "from-legacy"))
    }

    func testUnseenDevicesStartOnFlatWithoutCreatingClutter() {
        let store = makeStore()
        for (uid, name) in [
            ("BuiltInSpeakerDevice", "MacBook Pro Speakers"),
            ("usb:dac-1", "USB DAC"),
            ("bt:airpods", "AirPods Pro"),
        ] {
            let profile = store.profileForDevice(uid: uid, name: name)
            XCTAssertEqual(profile.id, EQProfile.flatID)
            XCTAssertEqual(profile.gainsDb, flatCurve)
            XCTAssertEqual(profile.headroomMode, .clean)
        }
        XCTAssertEqual(store.profiles.count, EQProfile.builtIns.count)
        XCTAssertTrue(store.deviceBindings.isEmpty)
    }

    func testEmptyUIDIsNeverBound() {
        let store = makeStore()
        XCTAssertEqual(store.profileForDevice(uid: "", name: "USB DAC").id, EQProfile.flatID)
        store.bindProfile(EQProfile.bassBoostID, toDeviceUID: "")
        XCTAssertTrue(store.deviceBindings.isEmpty)
    }

    func testManualBindingOverridesDefaultAndRejectsUnknownID() {
        let store = makeStore()
        store.bindProfile(EQProfile.warmID, toDeviceUID: "mbp")
        XCTAssertEqual(store.profileForDevice(uid: "mbp", name: "MacBook Pro Speakers").id, EQProfile.warmID)

        store.bindProfile("does-not-exist", toDeviceUID: "mbp")
        XCTAssertEqual(store.deviceBindings["mbp"], EQProfile.warmID)
    }

    // MARK: - Agent-friendly JSON schema & deviceNameBindings

    func testAgentMinimalJSONSchemaAndSlugDerivation() throws {
        try writeConfig("""
        {
          "profiles": [
            { "name": "My USB DAC", "gainsDb": [5, 4, 2, 0, 0, 0, 1, 2, 2.5, 1] },
            { "id": "late-night", "name": "Late Night", "gainsDb": [-3, -2], "headroomMode": "Punch" }
          ],
          "deviceNameBindings": {
            "USB DAC": "my-usb-dac",
            "MacBook Pro Speakers": "warm"
          }
        }
        """)

        let store = makeStore()
        XCTAssertNil(store.persistenceError)

        let dac = try XCTUnwrap(store.profile(id: "my-usb-dac"))
        XCTAssertEqual(dac.name, "My USB DAC")
        XCTAssertEqual(dac.gainsDb, [5, 4, 2, 0, 0, 0, 1, 2, 2.5, 1])
        XCTAssertEqual(dac.bandwidthOct, EQ_DEFAULT_BANDWIDTH_OCT)
        XCTAssertEqual(dac.headroomMode, .clean)
        XCTAssertEqual(dac.manualPreampDb, 0)
        XCTAssertTrue(dac.safetyCeilingEnabled)
        XCTAssertFalse(dac.isBuiltIn)

        let lateNight = try XCTUnwrap(store.profile(id: "late-night"))
        XCTAssertEqual(lateNight.gainsDb, [-3, -2, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(lateNight.headroomMode, .punch)

        // Device resolution via deviceNameBindings works without knowing CoreAudio DeviceUID.
        XCTAssertEqual(store.profileForDevice(uid: "uid:any-dac", name: "FiiO USB DAC Pro").id, "my-usb-dac")
        XCTAssertEqual(store.profileForDevice(uid: "uid:mbp", name: "macbook pro speakers").id, EQProfile.warmID)
    }

    func testDeviceNameBindingsPrecedenceVsDeviceBindingsAndSubstringSpecificity() throws {
        try writeConfig("""
        {
          "profiles": [
            { "id": "generic-usb", "name": "Generic USB", "gainsDb": [1] },
            { "id": "studio-usb", "name": "Studio USB", "gainsDb": [3] },
            { "id": "exact-name", "name": "Exact Name", "gainsDb": [5] }
          ],
          "deviceBindings": {
            "uid:exact-override": "vocal-clarity"
          },
          "deviceNameBindings": {
            "USB": "generic-usb",
            "Studio USB DAC": "studio-usb",
            "Studio USB DAC Mk2": "exact-name"
          }
        }
        """)

        let store = makeStore()
        // 1. Exact DeviceUID beats everything.
        XCTAssertEqual(
            store.profileForDevice(uid: "uid:exact-override", name: "Studio USB DAC Mk2").id,
            EQProfile.vocalClarityID
        )
        // 2. Exact case-insensitive device name match beats shorter substrings.
        XCTAssertEqual(
            store.profileForDevice(uid: "uid:other", name: "studio usb dac mk2").id,
            "exact-name"
        )
        // 3. Longest matching substring beats shorter generic substring.
        XCTAssertEqual(
            store.profileForDevice(uid: "uid:other2", name: "My Studio USB DAC Pro").id,
            "studio-usb"
        )
        // 4. Generic substring catches remaining matches.
        XCTAssertEqual(
            store.profileForDevice(uid: "uid:other3", name: "USB Headphones").id,
            "generic-usb"
        )
        // 5. Unmatched output defaults cleanly to Flat.
        XCTAssertEqual(
            store.profileForDevice(uid: "uid:other4", name: "HDMI Monitor").id,
            EQProfile.flatID
        )
    }

    func testExactDeviceNameBindingIsDeterministicAndSkipsDanglingMatches() {
        let alpha = EQProfile(id: "alpha", name: "Alpha", gainsDb: [2])
        let beta = EQProfile(id: "beta", name: "Beta", gainsDb: [4])
        let snapshot = ProfileResolverSnapshot(
            profiles: EQProfile.builtIns + [alpha, beta],
            deviceBindings: [:],
            deviceNameBindings: [
                "usb dac": "missing-id",
                "USB DAC": "alpha",
                "Usb Dac": "beta",
            ]
        )

        // Skips dangling "missing-id" and picks lexicographically first valid key ("USB DAC" < "Usb Dac").
        for _ in 0..<10 {
            XCTAssertEqual(snapshot.profileForDevice(uid: "uid:x", name: "usb dac").id, "alpha")
        }
    }

    // MARK: - Live hot-reload & malformed JSON resilience

    func testLiveHotReloadUpdatesControllerAndIgnoresMalformedJSON() async throws {
        let controller = makeController(watchForChanges: true)
        let dac = OutputDevice(uid: "uid:dac-live", name: "Reference USB DAC", connection: .usb)
        controller.adopt(dac)
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)

        // 1. External agent writes a minimal config binding this device by name.
        try writeConfig("""
        {
          "profiles": [
            { "name": "Agent Tune", "gainsDb": [6, 5, 3, 0, 0, 0, 0, 1, 2, 1] }
          ],
          "deviceNameBindings": {
            "USB DAC": "agent-tune"
          }
        }
        """)

        let deadline1 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.id != "agent-tune", ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.id, "agent-tune")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 6)

        // 2. Half-written / malformed JSON arrives: must NOT crash, clobber the file, or drop active EQ.
        let malformed = "{ \"profiles\": [ { \"name\": \"Broken"
        try writeConfig(malformed, atomically: false)
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(controller.activeProfile.id, "agent-tune")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 6)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), malformed)

        // 3. Agent finishes writing updated valid JSON: hot-reload recovers and applies new curve.
        try writeConfig("""
        {
          "profiles": [
            { "name": "Agent Tune", "gainsDb": [2, 1.5, 1, 0, 0, 0, 0, 0, 0, 0] }
          ],
          "deviceNameBindings": {
            "USB DAC": "agent-tune"
          }
        }
        """)

        let deadline2 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.gainsDb[0] != 2, ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 2)

        // 4. Agent renames active profile and binds a new profile by exact DeviceUID.
        try writeConfig("""
        {
          "profiles": [
            { "id": "agent-tune", "name": "Agent Tune Renamed", "gainsDb": [2, 1.5, 1] },
            { "id": "uid-override", "name": "UID Override", "gainsDb": [9, 6, 3] }
          ],
          "deviceBindings": {
            "uid:dac-live": "uid-override"
          },
          "deviceNameBindings": {
            "USB DAC": "agent-tune"
          }
        }
        """)

        let deadline3 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.id != "uid-override", ContinuousClock.now < deadline3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.id, "uid-override")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 9)
        XCTAssertEqual(controller.profileStore.profile(id: "agent-tune")?.name, "Agent Tune Renamed")
        let resolvedParams = controller.invokeDeviceChangeCallback(
            for: makeCDeviceInfo(uid: "uid:dac-live", name: "Reference USB DAC")
        ).params
        XCTAssertEqual(floats(fromCArray: resolvedParams.gains_db)[0], 9)

        // 5. Agent deletes the active UID-bound profile and removes name binding: falls back cleanly to Flat.
        try writeConfig("""
        {
          "profiles": [],
          "deviceBindings": {},
          "deviceNameBindings": {}
        }
        """)

        let deadline4 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.id != EQProfile.flatID, ContinuousClock.now < deadline4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)
        XCTAssertEqual(controller.activeProfile.gainsDb, flatCurve)
    }

    func testLiveHotReloadFollowsSymlinkedConfigAndRecreatedDirectory() async throws {
        let dotfilesDir = directory.appending(path: "dotfiles", directoryHint: .isDirectory)
        let targetFile = dotfilesDir.appending(path: "profiles.json", directoryHint: .notDirectory)
        let configDir = fileURL.deletingLastPathComponent()

        try FileManager.default.createDirectory(at: dotfilesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try Data("""
        {
          "profiles": [{ "id": "linked", "name": "Linked", "gainsDb": [3] }],
          "deviceNameBindings": { "Studio DAC": "linked" }
        }
        """.utf8).write(to: targetFile, options: .atomic)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: targetFile)

        let controller = makeController(watchForChanges: true)
        controller.adopt(OutputDevice(uid: "uid:studio", name: "Studio DAC", connection: .usb))
        XCTAssertEqual(controller.activeProfile.id, "linked")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 3)

        // Atomic write in the external symlink target directory triggers hot-reload.
        try Data("""
        {
          "profiles": [{ "id": "linked", "name": "Linked Updated", "gainsDb": [7] }],
          "deviceNameBindings": { "Studio DAC": "linked" }
        }
        """.utf8).write(to: targetFile, options: .atomic)

        let deadline1 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.gainsDb[0] != 7, ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.name, "Linked Updated")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 7)

        // Deleting and recreating the config directory reattaches the directory watcher cleanly.
        try FileManager.default.removeItem(at: configDir)
        try writeConfig("""
        {
          "profiles": [{ "id": "reborn", "name": "Reborn", "gainsDb": [4] }],
          "deviceNameBindings": { "Studio DAC": "reborn" }
        }
        """)

        let deadline2 = ContinuousClock.now + .seconds(3)
        while controller.activeProfile.id != "reborn", ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.activeProfile.id, "reborn")
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 4)
    }

    // MARK: - Synchronous zero-transient device switch resolution

    func testSynchronousDeviceChangeCallbackResolvesParamsOffMainThread() async throws {
        try writeConfig("""
        {
          "profiles": [
            { "id": "dac-boost", "name": "DAC Boost", "gainsDb": [10, 8, 4, 0, 0, 0, 0, 0, 0, 0], "headroomMode": "punch" }
          ],
          "deviceBindings": {
            "uid:dac": "dac-boost"
          },
          "deviceNameBindings": {
            "MacBook Pro Speakers": "warm"
          }
        }
        """)

        let controller = makeController()
        let dacInfo = makeCDeviceInfo(uid: "uid:dac", name: "USB DAC")
        let speakersInfo = makeCDeviceInfo(uid: "uid:mbp", name: "MacBook Pro Speakers")
        let unknownInfo = makeCDeviceInfo(uid: "uid:hdmi", name: "Studio Display")

        // Invoke from a background thread (mirroring TapEngine's serial control queue) while
        // MainActor is idle, proving synchronous param resolution with zero deadlock.
        let results = await Task.detached { () -> (EqParams, EqParams, EqParams) in
            let r1 = controller.invokeDeviceChangeCallback(for: dacInfo)
            let r2 = controller.invokeDeviceChangeCallback(for: speakersInfo)
            let r3 = controller.invokeDeviceChangeCallback(for: unknownInfo)
            XCTAssertTrue(r1.applied)
            XCTAssertTrue(r2.applied)
            XCTAssertTrue(r3.applied)
            return (r1.params, r2.params, r3.params)
        }.value

        XCTAssertEqual(floats(fromCArray: results.0.gains_db)[0], 10)
        XCTAssertEqual(results.0.headroom_mode, EQ_HEADROOM_PUNCH)
        XCTAssertFalse(results.0.bypass)

        XCTAssertEqual(floats(fromCArray: results.1.gains_db), EQProfile.warm.gainsDb)
        XCTAssertEqual(results.1.headroom_mode, EQ_HEADROOM_CLEAN)

        XCTAssertEqual(floats(fromCArray: results.2.gains_db), flatCurve)

        // Bypass state propagates immediately to the synchronous resolver as well.
        controller.isBypassed = true
        let bypassedResult = await Task.detached {
            controller.invokeDeviceChangeCallback(for: dacInfo)
        }.value
        XCTAssertTrue(bypassedResult.applied)
        XCTAssertTrue(bypassedResult.params.bypass)
    }

    // MARK: - Controller per-device auto-fork & switching

    func testEditingBuiltInForksPersonalProfilePerOutputDevice() {
        let controller = makeController()
        let speakers = OutputDevice(uid: "uid:speakers", name: "MacBook Pro Speakers", connection: .builtIn)
        let dac = OutputDevice(uid: "uid:dac", name: "USB DAC", connection: .usb)

        // Speakers start on Flat; first slider tweak forks and binds a "MacBook Pro Speakers" profile.
        controller.adopt(speakers)
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)

        controller.setGain(4.5, band: 0)
        let speakersProfile = controller.activeProfile
        XCTAssertFalse(speakersProfile.isProtected)
        XCTAssertEqual(speakersProfile.id, "macbook-pro-speakers")
        XCTAssertEqual(speakersProfile.name, "MacBook Pro Speakers")
        XCTAssertEqual(speakersProfile.gainsDb[0], 4.5)
        XCTAssertEqual(controller.profileStore.deviceBindings[speakers.uid], speakersProfile.id)

        // Switching to a second unseen output starts cleanly on Flat; tweaking forks "USB DAC".
        controller.adopt(dac)
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)

        controller.selectProfile(id: EQProfile.bassBoostID)
        controller.setGain(6.0, band: 1)
        let dacProfile = controller.activeProfile
        XCTAssertEqual(dacProfile.id, "usb-dac")
        XCTAssertEqual(dacProfile.name, "USB DAC")
        XCTAssertEqual(dacProfile.gainsDb[0], EQProfile.bassBoost.gainsDb[0])
        XCTAssertEqual(dacProfile.gainsDb[1], 6.0)
        XCTAssertEqual(controller.profileStore.deviceBindings[dac.uid], dacProfile.id)

        // Switching back restores each output device's independent EQ profile.
        controller.adopt(speakers)
        XCTAssertEqual(controller.activeProfile.id, speakersProfile.id)
        XCTAssertEqual(controller.activeProfile.gainsDb[0], 4.5)

        controller.adopt(dac)
        XCTAssertEqual(controller.activeProfile.id, dacProfile.id)
        XCTAssertEqual(controller.activeProfile.gainsDb[1], 6.0)
    }

    func testDeletingActiveCustomProfileReturnsDeviceToFlat() {
        let controller = makeController()
        let dac = OutputDevice(uid: "uid:dac", name: "USB DAC", connection: .usb)
        controller.adopt(dac)
        controller.setGain(3.0, band: 2)
        let customID = controller.activeProfile.id

        controller.deleteActiveProfile()
        XCTAssertNil(controller.profileStore.profile(id: customID))
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)
        XCTAssertEqual(controller.profileStore.deviceBindings[dac.uid], EQProfile.flatID)
    }

    func testVirtualDeviceTipVisibilityAndDismissal() {
        let controller = makeController()
        let physical = OutputDevice(uid: "uid:hw", name: "USB DAC", connection: .usb, isVirtual: false)
        let virtual = OutputDevice(uid: "uid:virt", name: "BlackHole 2ch", connection: .virtual, isVirtual: true)

        controller.adopt(physical)
        XCTAssertFalse(controller.isUsingVirtualDevice)
        XCTAssertFalse(controller.showsVirtualDeviceTip)

        controller.adopt(virtual)
        XCTAssertTrue(controller.isUsingVirtualDevice)
        XCTAssertTrue(controller.showsVirtualDeviceTip)

        controller.dismissVirtualDeviceTip()
        XCTAssertFalse(controller.showsVirtualDeviceTip)
    }

    // MARK: - Persistence

    func testPersistenceReloadsFromDisk() {
        let store = makeStore()
        var dac = store.createProfile(name: "USB DAC")
        dac.gainsDb[2] = -7.3
        dac.headroomMode = .manual
        dac.manualPreampDb = -9
        dac.safetyCeilingEnabled = false
        store.updateProfile(dac)
        store.bindProfile(dac.id, toDeviceUID: "dac")

        let night = store.createProfile(name: "Night", from: .warm)
        store.bindProfile(night.id, toDeviceUID: "hdmi")
        store.flush()

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.profiles, store.profiles)
        XCTAssertEqual(reloaded.deviceBindings, store.deviceBindings)
        XCTAssertEqual(reloaded.profile(id: dac.id), dac)
        XCTAssertEqual(reloaded.profileForDevice(uid: "hdmi", name: "TV").id, night.id)
        XCTAssertNil(reloaded.persistenceError)
    }

    func testDebouncedEditsAreWrittenOnFlush() {
        let store = makeStore(saveDelay: .seconds(60))
        var profile = store.createProfile(name: "USB DAC")
        profile.gainsDb[0] = 3
        store.updateProfile(profile)
        XCTAssertEqual(makeStore().profile(id: profile.id)?.gainsDb[0], 0)

        store.flush()
        XCTAssertEqual(makeStore().profile(id: profile.id)?.gainsDb[0], 3)
    }

    func testDebouncedEditsAreWrittenAfterDelay() async throws {
        let store = makeStore(saveDelay: .milliseconds(20))
        var profile = store.createProfile(name: "USB DAC")
        profile.gainsDb[0] = 5
        store.updateProfile(profile)

        let deadline = ContinuousClock.now + .seconds(5)
        while makeStore().profile(id: profile.id)?.gainsDb[0] != 5, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(makeStore().profile(id: profile.id)?.gainsDb[0], 5)
    }

    func testCorruptFileIsPreservedAndReplacedByDefaults() throws {
        try writeConfig("not json")

        let store = makeStore()
        XCTAssertEqual(store.profiles, EQProfile.builtIns)
        XCTAssertNotNil(store.persistenceError)

        let parent = fileURL.deletingLastPathComponent()
        let backups = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))
            .filter { $0.contains("corrupt") }
        XCTAssertEqual(backups.count, 1)
        let backup = parent.appending(path: try XCTUnwrap(backups.first))
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "not json")
    }

    func testHandEditedValuesAreSanitizedAndBuiltInsStayCanonical() throws {
        try writeConfig("""
        {"version":1,"deviceBindings":{"gone":"missing","":"wild"},"deviceNameBindings":{"":"wild","Ghost":"missing"},"profiles":[
          {"id":"wild","name":"Wild","gainsDb":[99,-99,3],"bandwidthOct":0,"manualPreampDb":-99},
          {"id":"wild","name":"Duplicate","gainsDb":[1]},
          {"id":"flat","name":"Tampered","gainsDb":[9]},
          {"id":"bass-boost","name":"Tampered Bass","gainsDb":[-9]}
        ]}
        """)

        let store = makeStore()
        let wild = try XCTUnwrap(store.profile(id: "wild"))
        XCTAssertEqual(wild.name, "Wild")
        XCTAssertEqual(wild.gainsDb, [EQ_MAX_GAIN_DB, EQ_MIN_GAIN_DB, 3, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(wild.bandwidthOct, EQ_MIN_BANDWIDTH_OCT)
        XCTAssertEqual(wild.manualPreampDb, EQ_MIN_MANUAL_PREAMP_DB)
        XCTAssertEqual(wild.headroomMode, .clean)
        XCTAssertTrue(wild.safetyCeilingEnabled)
        XCTAssertFalse(wild.isBuiltIn)

        // Duplicates are dropped, built-ins remain canonical, and dangling/empty bindings are pruned.
        XCTAssertEqual(store.profiles.filter { $0.id == "wild" }.count, 1)
        XCTAssertEqual(store.builtInProfiles, EQProfile.builtIns)
        XCTAssertTrue(store.deviceBindings.isEmpty)
        XCTAssertTrue(store.deviceNameBindings.isEmpty)
        XCTAssertEqual(store.profileForDevice(uid: "gone", name: "USB DAC").id, EQProfile.flatID)
    }

    // MARK: - Profile values & DSP bridge

    func testGainsAreAlwaysTenClampedValues() {
        var profile = EQProfile(name: "x", gainsDb: [30, -30, .nan])
        XCTAssertEqual(profile.gainsDb, [EQ_MAX_GAIN_DB, EQ_MIN_GAIN_DB, 0, 0, 0, 0, 0, 0, 0, 0])
        profile.gainsDb = [Float](repeating: 100, count: 14)
        XCTAssertEqual(profile.gainsDb, [Float](repeating: EQ_MAX_GAIN_DB, count: 10))
        profile.gainsDb[3] = -.infinity
        XCTAssertEqual(profile.gainsDb[3], 0)
    }

    func testToCParams() {
        var profile = EQProfile.bassBoost
        profile.headroomMode = .punch
        profile.manualPreampDb = -3
        profile.safetyCeilingEnabled = false

        let params = profile.toCParams(bypass: true)
        XCTAssertEqual(floats(fromCArray: params.gains_db), EQProfile.bassBoost.gainsDb)
        XCTAssertEqual(params.bandwidth_oct, EQ_DEFAULT_BANDWIDTH_OCT)
        XCTAssertEqual(params.manual_preamp_db, -3)
        XCTAssertEqual(params.headroom_mode, EQ_HEADROOM_PUNCH)
        XCTAssertTrue(params.bypass)
        XCTAssertFalse(params.safety_ceiling_enabled)
    }

    func testBandsComeFromCHeader() {
        XCTAssertEqual(EQBands.frequenciesHz, [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        XCTAssertEqual(
            EQBands.labels,
            ["32Hz", "64Hz", "125Hz", "250Hz", "500Hz", "1kHz", "2kHz", "4kHz", "8kHz", "16kHz"]
        )
        XCTAssertEqual(EQBands.bandwidthRange, EQ_MIN_BANDWIDTH_OCT...EQ_MAX_BANDWIDTH_OCT)
        XCTAssertEqual(EQBands.manualPreampRange, EQ_MIN_MANUAL_PREAMP_DB...EQ_MAX_MANUAL_PREAMP_DB)
        XCTAssertEqual(EQProfile.vocalClarity.bands.map(\.gainDb), EQProfile.vocalClarity.gainsDb)
    }

    func testCurveSamplesLineUpWithFaderColumns() {
        // 201 points over 10 columns puts column centers at indices 10, 30, … 190.
        let frequencies = ResponseCurve.frequencies(count: 201)
        for (band, frequency) in EQBands.frequenciesHz.enumerated() {
            XCTAssertEqual(frequencies[10 + band * 20], frequency, accuracy: frequency * 0.001)
        }
        XCTAssertEqual(frequencies, frequencies.sorted())
    }

    // MARK: - CRUD & built-in protection

    func testCreateAndDuplicateUseUniqueNamesAndIDs() {
        let store = makeStore()
        let blank = store.createProfile(name: "   ")
        XCTAssertEqual(blank.id, "new-profile")
        XCTAssertEqual(blank.name, "New Profile")
        XCTAssertEqual(blank.gainsDb, flatCurve)
        XCTAssertFalse(blank.isBuiltIn)

        let copy = store.duplicateProfile(.bassBoost)
        let secondCopy = store.duplicateProfile(.bassBoost)
        XCTAssertEqual(copy.id, "bass-boost-copy")
        XCTAssertEqual(secondCopy.id, "bass-boost-copy-2")
        XCTAssertEqual(copy.name, "Bass Boost copy")
        XCTAssertEqual(secondCopy.name, "Bass Boost copy 2")
        XCTAssertEqual(copy.gainsDb, EQProfile.bassBoost.gainsDb)
        XCTAssertNotEqual(copy.id, EQProfile.bassBoostID)
        XCTAssertFalse(copy.isBuiltIn)
    }

    func testRename() {
        let store = makeStore()
        let profile = store.createProfile(name: "Old")
        XCTAssertTrue(store.renameProfile(id: profile.id, name: "  New  "))
        XCTAssertEqual(store.profile(id: profile.id)?.name, "New")
        XCTAssertTrue(store.renameProfile(id: profile.id, name: "new"))
        XCTAssertEqual(store.profile(id: profile.id)?.name, "new")
        XCTAssertTrue(store.renameProfile(id: profile.id, name: "flat"))
        XCTAssertEqual(store.profile(id: profile.id)?.name, "flat 2")
        XCTAssertFalse(store.renameProfile(id: profile.id, name: " "))
        XCTAssertFalse(store.renameProfile(id: EQProfile.flatID, name: "Nope"))
        XCTAssertFalse(store.renameProfile(id: EQProfile.warmID, name: "Nope"))
        XCTAssertFalse(store.renameProfile(id: "unknown-id", name: "Nope"))
    }

    func testBuiltInsAreProtectedFromMutationResetAndDelete() {
        let store = makeStore()
        for preset in EQProfile.builtIns {
            var edited = preset
            edited.gainsDb[0] = 12
            XCTAssertFalse(store.updateProfile(edited))
            XCTAssertFalse(store.renameProfile(id: preset.id, name: "Renamed"))
            XCTAssertFalse(store.resetProfileToFlat(id: preset.id))
            XCTAssertFalse(store.deleteProfile(id: preset.id))
            XCTAssertEqual(store.profile(id: preset.id), preset)
        }
    }

    func testResetCustomProfileKeepsIdentityAndBinding() {
        let store = makeStore()
        var custom = store.createProfile(name: "Studio Monitors", from: .bassBoost)
        custom.headroomMode = .manual
        custom.manualPreampDb = -6
        custom.bandwidthOct = 1
        store.updateProfile(custom)
        store.bindProfile(custom.id, toDeviceUID: "monitors")

        XCTAssertTrue(store.resetProfileToFlat(id: custom.id))
        let reset = store.profileForDevice(uid: "monitors", name: "Studio Monitors")
        XCTAssertEqual(reset.id, custom.id)
        XCTAssertEqual(reset.name, custom.name)
        XCTAssertFalse(reset.isBuiltIn)
        XCTAssertEqual(reset.gainsDb, flatCurve)
        XCTAssertEqual(reset.bandwidthOct, EQBands.defaultBandwidthOct)
        XCTAssertEqual(reset.headroomMode, .clean)
        XCTAssertEqual(reset.manualPreampDb, 0)
        XCTAssertFalse(store.resetProfileToFlat(id: "missing"))
    }

    func testDeleteDropsUIDAndNameBindingsAndFallsBackToFlat() throws {
        try writeConfig("""
        {
          "profiles": [{ "id": "usb-dac", "name": "USB DAC", "gainsDb": [4] }],
          "deviceBindings": { "dac": "usb-dac", "other": "usb-dac" },
          "deviceNameBindings": { "USB DAC": "usb-dac" }
        }
        """)
        let store = makeStore()

        XCTAssertTrue(store.deleteProfile(id: "usb-dac"))
        XCTAssertNil(store.deviceBindings["dac"])
        XCTAssertNil(store.deviceBindings["other"])
        XCTAssertNil(store.deviceNameBindings["USB DAC"])
        XCTAssertEqual(store.profileForDevice(uid: "dac", name: "USB DAC").id, EQProfile.flatID)
        XCTAssertFalse(store.deleteProfile(id: "usb-dac"))
    }

    func testUpdateRejectsUnknownProfile() {
        let store = makeStore()
        XCTAssertFalse(store.updateProfile(EQProfile(name: "stranger")))
        XCTAssertEqual(store.profiles.count, EQProfile.builtIns.count)
    }
}
