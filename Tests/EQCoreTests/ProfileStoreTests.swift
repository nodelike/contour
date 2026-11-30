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
            .appending(path: "contour-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defaultsSuiteName = "com.nodelike.contour.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        if let defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
    }

    private func makeStore(saveDelay: Duration = .zero) -> ProfileStore {
        ProfileStore(fileURL: fileURL, saveDelay: saveDelay)
    }

    private func makeController(saveDelay: Duration = .zero) -> AudioController {
        AudioController(profileStore: makeStore(saveDelay: saveDelay), defaults: defaults)
    }

    // MARK: - Universal built-ins & default device behavior

    func testFreshStoreHasUniversalBuiltIns() {
        let store = makeStore()
        XCTAssertEqual(
            store.profiles.map(\.name),
            ["Flat", "Bass Boost", "Warm", "Vocal Clarity"]
        )
        XCTAssertTrue(store.profiles.allSatisfy(\.isBuiltIn))
        XCTAssertTrue(store.profiles.allSatisfy(\.isProtected))
        XCTAssertTrue(store.customProfiles.isEmpty)
        XCTAssertTrue(store.deviceBindings.isEmpty)
        XCTAssertEqual(
            ProfileStore.defaultFileURL.pathComponents.suffix(3),
            ["Application Support", "Contour", "profiles.json"]
        )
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

        store.bindProfile(UUID(), toDeviceUID: "mbp")
        XCTAssertEqual(store.deviceBindings["mbp"], EQProfile.warmID)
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
        XCTAssertEqual(speakersProfile.name, "MacBook Pro Speakers")
        XCTAssertEqual(speakersProfile.gainsDb[0], 4.5)
        XCTAssertEqual(controller.profileStore.deviceBindings[speakers.uid], speakersProfile.id)

        // Switching to a second unseen output starts cleanly on Flat; tweaking forks "USB DAC".
        controller.adopt(dac)
        XCTAssertEqual(controller.activeProfile.id, EQProfile.flatID)

        controller.selectProfile(id: EQProfile.bassBoostID)
        controller.setGain(6.0, band: 1)
        let dacProfile = controller.activeProfile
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
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: fileURL)

        let store = makeStore()
        XCTAssertEqual(store.profiles, EQProfile.builtIns)
        XCTAssertNotNil(store.persistenceError)

        let backups = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))
            .filter { $0.contains("corrupt") }
        XCTAssertEqual(backups.count, 1)
        let backup = parent.appending(path: try XCTUnwrap(backups.first))
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "not json")
    }

    func testHandEditedValuesAreSanitizedAndBuiltInsStayCanonical() throws {
        let customID = UUID()
        let json = """
        {"version":1,"deviceBindings":{"gone":"\(UUID().uuidString)","":"\(customID.uuidString)"},"profiles":[
          {"id":"\(customID.uuidString)","name":"Wild","gainsDb":[99,-99,3],"bandwidthOct":0,"manualPreampDb":-99},
          {"id":"\(customID.uuidString)","name":"Duplicate","gainsDb":[1]},
          {"id":"\(EQProfile.flatID.uuidString)","name":"Tampered","gainsDb":[9]},
          {"id":"\(EQProfile.bassBoostID.uuidString)","name":"Tampered Bass","gainsDb":[-9]}
        ]}
        """
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(json.utf8).write(to: fileURL)

        let store = makeStore()
        let wild = try XCTUnwrap(store.profile(id: customID))
        XCTAssertEqual(wild.name, "Wild")
        XCTAssertEqual(wild.gainsDb, [24, -24, 3, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(wild.bandwidthOct, EQBands.bandwidthRange.lowerBound)
        XCTAssertEqual(wild.manualPreampDb, EQBands.manualPreampRange.lowerBound)
        XCTAssertEqual(wild.headroomMode, .clean)
        XCTAssertTrue(wild.safetyCeilingEnabled)
        XCTAssertFalse(wild.isBuiltIn)

        // Duplicates are dropped, built-ins remain canonical, and dangling/empty bindings are pruned.
        XCTAssertEqual(store.profiles.filter { $0.id == customID }.count, 1)
        XCTAssertEqual(store.builtInProfiles, EQProfile.builtIns)
        XCTAssertTrue(store.deviceBindings.isEmpty)
        XCTAssertEqual(store.profileForDevice(uid: "gone", name: "USB DAC").id, EQProfile.flatID)
    }

    // MARK: - Profile values & DSP bridge

    func testGainsAreAlwaysTenClampedValues() {
        var profile = EQProfile(name: "x", gainsDb: [30, -30, .nan])
        XCTAssertEqual(profile.gainsDb, [24, -24, 0, 0, 0, 0, 0, 0, 0, 0])
        profile.gainsDb = [Float](repeating: 100, count: 14)
        XCTAssertEqual(profile.gainsDb, [Float](repeating: 24, count: 10))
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

    func testCreateAndDuplicateUseUniqueNames() {
        let store = makeStore()
        let blank = store.createProfile(name: "   ")
        XCTAssertEqual(blank.name, "New Profile")
        XCTAssertEqual(blank.gainsDb, flatCurve)
        XCTAssertFalse(blank.isBuiltIn)

        let copy = store.duplicateProfile(.bassBoost)
        let secondCopy = store.duplicateProfile(.bassBoost)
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
        XCTAssertFalse(store.renameProfile(id: UUID(), name: "Nope"))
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
        XCTAssertFalse(store.resetProfileToFlat(id: UUID()))
    }

    func testDeleteDropsBindingsAndFallsBackToFlat() {
        let store = makeStore()
        let custom = store.createProfile(name: "USB DAC")
        store.bindProfile(custom.id, toDeviceUID: "dac")
        store.bindProfile(custom.id, toDeviceUID: "other")

        XCTAssertTrue(store.deleteProfile(id: custom.id))
        XCTAssertNil(store.deviceBindings["dac"])
        XCTAssertNil(store.deviceBindings["other"])
        XCTAssertEqual(store.profileForDevice(uid: "dac", name: "USB DAC").id, EQProfile.flatID)
        XCTAssertFalse(store.deleteProfile(id: custom.id))
    }

    func testUpdateRejectsUnknownProfile() {
        let store = makeStore()
        XCTAssertFalse(store.updateProfile(EQProfile(name: "stranger")))
        XCTAssertEqual(store.profiles.count, EQProfile.builtIns.count)
    }
}
