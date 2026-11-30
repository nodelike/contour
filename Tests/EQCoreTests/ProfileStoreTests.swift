import EQCoreC
import XCTest
@testable import EQAppCore

@MainActor
final class ProfileStoreTests: XCTestCase {
    private let s15Curve: [Float] = [12.7, 13.4, 11.1, 1.8, 3.4, 5.6, 5.6, 4.3, 1.7, 9.4]
    private let flatCurve = [Float](repeating: 0, count: 10)

    private var directory: URL!
    private var fileURL: URL { directory.appending(path: "nested/profiles.json") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "contour-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(saveDelay: Duration = .zero) -> ProfileStore {
        ProfileStore(fileURL: fileURL, saveDelay: saveDelay)
    }

    // MARK: - Defaults and auto-detection

    func testFreshStoreHasBuiltIns() {
        let store = makeStore()
        XCTAssertEqual(store.profiles.map(\.name), ["AP6 · Letshuoer S15", "MacBook Speakers", "Flat"])
        XCTAssertTrue(store.profiles.allSatisfy(\.isBuiltIn))
        XCTAssertTrue(store.deviceBindings.isEmpty)
        XCTAssertEqual(
            ProfileStore.defaultFileURL.pathComponents.suffix(3),
            ["Application Support", "Contour", "profiles.json"]
        )
    }

    func testAP6DetectionLoadsExactS15Curve() {
        let store = makeStore()
        for (uid, name) in [("usb:ap6", "AP6"), ("usb:ap6-lower", "TempoTec ap6 USB")] {
            let profile = store.profileForDevice(uid: uid, name: name)
            XCTAssertEqual(profile.id, EQProfile.ap6S15ID)
            XCTAssertEqual(profile.name, "AP6 · Letshuoer S15")
            XCTAssertEqual(profile.gainsDb, s15Curve)
            XCTAssertEqual(profile.bandwidthOct, 0.5)
            XCTAssertEqual(profile.headroomMode, .clean)
            XCTAssertEqual(store.deviceBindings[uid], profile.id)
        }
    }

    func testMacBookSpeakersBindSeparateFlatProfile() {
        let store = makeStore()
        for (uid, name) in [
            ("BuiltInSpeakerDevice", "MacBook Pro Speakers"),
            ("builtin-2", "Built-in Output"),
            ("ext", "External Speakers"),
        ] {
            let profile = store.profileForDevice(uid: uid, name: name)
            XCTAssertEqual(profile.id, EQProfile.macBookSpeakersID, name)
            XCTAssertEqual(profile.gainsDb, flatCurve)
            XCTAssertEqual(profile.headroomMode, .clean)
        }
    }

    func testUnknownDeviceGetsDedicatedProfile() {
        let store = makeStore()
        let first = store.profileForDevice(uid: "usb:1", name: "FiiO K7")
        XCTAssertEqual(first.name, "FiiO K7")
        XCTAssertEqual(first.gainsDb, flatCurve)
        XCTAssertFalse(first.isBuiltIn)
        XCTAssertEqual(store.profileForDevice(uid: "usb:1", name: "FiiO K7").id, first.id)

        let twin = store.profileForDevice(uid: "usb:2", name: "FiiO K7")
        XCTAssertNotEqual(twin.id, first.id)
        XCTAssertEqual(twin.name, "FiiO K7 2")

        XCTAssertEqual(store.profileForDevice(uid: "usb:3", name: "  ").name, "Output Device")
    }

    func testEmptyUIDIsNeverBound() {
        let store = makeStore()
        XCTAssertEqual(store.profileForDevice(uid: "", name: "AP6").id, EQProfile.flatID)
        store.bindProfile(EQProfile.ap6S15ID, toDeviceUID: "")
        XCTAssertTrue(store.deviceBindings.isEmpty)
    }

    // MARK: - Per-device independence

    func testSwitchingDevicesPreservesIndependentEdits() {
        let store = makeStore()

        var ap6 = store.profileForDevice(uid: "ap6", name: "AP6")
        ap6.gainsDb[0] = 10
        XCTAssertTrue(store.updateProfile(ap6))

        var speakers = store.profileForDevice(uid: "mbp", name: "MacBook Pro Speakers")
        XCTAssertEqual(speakers.gainsDb, flatCurve)
        speakers.gainsDb[9] = -4.5
        speakers.headroomMode = .punch
        XCTAssertTrue(store.updateProfile(speakers))

        var dac = store.profileForDevice(uid: "dac", name: "USB DAC")
        XCTAssertEqual(dac.gainsDb, flatCurve)
        dac.gainsDb[4] = 6
        dac.bandwidthOct = 1
        XCTAssertTrue(store.updateProfile(dac))

        let ap6Again = store.profileForDevice(uid: "ap6", name: "AP6")
        XCTAssertEqual(ap6Again.gainsDb, [10] + s15Curve.dropFirst())
        XCTAssertEqual(ap6Again.headroomMode, .clean)

        let speakersAgain = store.profileForDevice(uid: "mbp", name: "MacBook Pro Speakers")
        XCTAssertEqual(speakersAgain.gainsDb[9], -4.5)
        XCTAssertEqual(speakersAgain.gainsDb[0], 0)
        XCTAssertEqual(speakersAgain.headroomMode, .punch)

        let dacAgain = store.profileForDevice(uid: "dac", name: "USB DAC")
        XCTAssertEqual(dacAgain.gainsDb[4], 6)
        XCTAssertEqual(dacAgain.bandwidthOct, 1)
    }

    func testManualBindingOverridesAutoDetection() {
        let store = makeStore()
        _ = store.profileForDevice(uid: "mbp", name: "MacBook Pro Speakers")
        store.bindProfile(EQProfile.ap6S15ID, toDeviceUID: "mbp")
        XCTAssertEqual(store.profileForDevice(uid: "mbp", name: "MacBook Pro Speakers").id, EQProfile.ap6S15ID)

        store.bindProfile(UUID(), toDeviceUID: "mbp")
        XCTAssertEqual(store.deviceBindings["mbp"], EQProfile.ap6S15ID)
    }

    // MARK: - Persistence

    func testPersistenceReloadsFromDisk() throws {
        let store = makeStore()
        var dac = store.profileForDevice(uid: "dac", name: "USB DAC")
        dac.gainsDb[2] = -7.3
        dac.headroomMode = .manual
        dac.manualPreampDb = -9
        dac.safetyCeilingEnabled = false
        store.updateProfile(dac)
        let custom = store.createProfile(name: "Night", from: .ap6S15)
        store.bindProfile(custom.id, toDeviceUID: "hdmi")

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.profiles, store.profiles)
        XCTAssertEqual(reloaded.deviceBindings, store.deviceBindings)
        XCTAssertEqual(reloaded.profile(id: dac.id), dac)
        XCTAssertEqual(reloaded.profileForDevice(uid: "hdmi", name: "TV").id, custom.id)
        XCTAssertNil(reloaded.persistenceError)
    }

    func testDebouncedEditsAreWrittenOnFlush() {
        let store = makeStore(saveDelay: .seconds(60))
        var profile = store.profileForDevice(uid: "dac", name: "USB DAC")
        profile.gainsDb[0] = 3
        store.updateProfile(profile)
        XCTAssertEqual(makeStore().profile(id: profile.id)?.gainsDb[0], 0)

        store.flush()
        XCTAssertEqual(makeStore().profile(id: profile.id)?.gainsDb[0], 3)
    }

    func testDebouncedEditsAreWrittenAfterTheDelay() async throws {
        let store = makeStore(saveDelay: .milliseconds(20))
        var profile = store.profileForDevice(uid: "dac", name: "USB DAC")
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

    func testHandEditedValuesAreClampedAndFlatStaysFlat() throws {
        let id = UUID()
        let json = """
        {"version":1,"deviceBindings":{"gone":"\(UUID().uuidString)"},"profiles":[
          {"id":"\(id.uuidString)","name":"Wild","gainsDb":[99,-99,3],"bandwidthOct":0},
          {"id":"\(EQProfile.flatID.uuidString)","name":"Tampered","gainsDb":[9]}
        ]}
        """
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(json.utf8).write(to: fileURL)

        let store = makeStore()
        let wild = try XCTUnwrap(store.profile(id: id))
        XCTAssertEqual(wild.gainsDb, [24, -24, 3, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(wild.bandwidthOct, EQBands.bandwidthRange.lowerBound)
        XCTAssertEqual(wild.headroomMode, .clean)
        XCTAssertTrue(wild.safetyCeilingEnabled)
        XCTAssertEqual(store.flatProfile, .flat)
        // A binding to a missing profile falls back to auto-detection.
        XCTAssertEqual(store.profileForDevice(uid: "gone", name: "AP6").id, EQProfile.ap6S15ID)
    }

    // MARK: - Profile values

    func testGainsAreAlwaysTenClampedValues() {
        var profile = EQProfile(name: "x", gainsDb: [30, -30, .nan])
        XCTAssertEqual(profile.gainsDb, [24, -24, 0, 0, 0, 0, 0, 0, 0, 0])
        profile.gainsDb = [Float](repeating: 100, count: 14)
        XCTAssertEqual(profile.gainsDb, [Float](repeating: 24, count: 10))
        profile.gainsDb[3] = -.infinity
        XCTAssertEqual(profile.gainsDb[3], 0)
    }

    func testToCParams() {
        var profile = EQProfile.ap6S15
        profile.headroomMode = .punch
        profile.manualPreampDb = -3
        profile.safetyCeilingEnabled = false

        let params = profile.toCParams(bypass: true)
        XCTAssertEqual(floats(fromCArray: params.gains_db), s15Curve)
        XCTAssertEqual(params.bandwidth_oct, 0.5)
        XCTAssertEqual(params.manual_preamp_db, -3)
        XCTAssertEqual(params.headroom_mode, EQ_HEADROOM_PUNCH)
        XCTAssertTrue(params.bypass)
        XCTAssertFalse(params.safety_ceiling_enabled)
    }

    func testBandsComeFromTheCHeader() {
        XCTAssertEqual(EQBands.frequenciesHz, [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        XCTAssertEqual(
            EQBands.labels,
            ["32Hz", "64Hz", "125Hz", "250Hz", "500Hz", "1kHz", "2kHz", "4kHz", "8kHz", "16kHz"]
        )
        XCTAssertEqual(EQProfile.ap6S15.bands.map(\.gainDb), s15Curve)
    }

    func testCurveSamplesLineUpWithFaderColumns() {
        // 201 points over 10 columns puts column centres at indices 10, 30, … 190.
        let frequencies = ResponseCurve.frequencies(count: 201)
        for (band, frequency) in EQBands.frequenciesHz.enumerated() {
            XCTAssertEqual(frequencies[10 + band * 20], frequency, accuracy: frequency * 0.001)
        }
        XCTAssertEqual(frequencies, frequencies.sorted())
    }

    // MARK: - CRUD edge cases

    func testCreateAndDuplicateUseUniqueNames() {
        let store = makeStore()
        let blank = store.createProfile(name: "   ")
        XCTAssertEqual(blank.name, "New Profile")
        XCTAssertEqual(blank.gainsDb, flatCurve)
        XCTAssertFalse(blank.isBuiltIn)

        let copy = store.duplicateProfile(.ap6S15)
        let secondCopy = store.duplicateProfile(.ap6S15)
        XCTAssertEqual(copy.name, "AP6 · Letshuoer S15 copy")
        XCTAssertEqual(secondCopy.name, "AP6 · Letshuoer S15 copy 2")
        XCTAssertEqual(copy.gainsDb, s15Curve)
        XCTAssertNotEqual(copy.id, EQProfile.ap6S15ID)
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
        XCTAssertFalse(store.renameProfile(id: UUID(), name: "Nope"))
    }

    func testFlatIsProtected() {
        let store = makeStore()
        var flat = store.flatProfile
        flat.gainsDb[0] = 6
        XCTAssertFalse(store.updateProfile(flat))
        XCTAssertFalse(store.deleteProfile(id: EQProfile.flatID))
        XCTAssertEqual(store.flatProfile, .flat)
    }

    func testResetKeepsIdentityAndBinding() {
        let store = makeStore()
        var ap6 = store.profileForDevice(uid: "ap6", name: "AP6")
        ap6.headroomMode = .manual
        ap6.manualPreampDb = -6
        ap6.bandwidthOct = 1
        store.updateProfile(ap6)

        XCTAssertTrue(store.resetProfileToFlat(id: ap6.id))
        let reset = store.profileForDevice(uid: "ap6", name: "AP6")
        XCTAssertEqual(reset.id, ap6.id)
        XCTAssertEqual(reset.name, ap6.name)
        XCTAssertTrue(reset.isBuiltIn)
        XCTAssertEqual(reset.gainsDb, flatCurve)
        XCTAssertEqual(reset.bandwidthOct, 0.5)
        XCTAssertEqual(reset.headroomMode, .clean)
        XCTAssertEqual(reset.manualPreampDb, 0)
        XCTAssertFalse(store.resetProfileToFlat(id: UUID()))
    }

    func testDeleteDropsBindingsAndRedetects() {
        let store = makeStore()
        let dedicated = store.profileForDevice(uid: "dac", name: "USB DAC")
        store.bindProfile(dedicated.id, toDeviceUID: "other")

        XCTAssertTrue(store.deleteProfile(id: dedicated.id))
        XCTAssertNil(store.deviceBindings["dac"])
        XCTAssertNil(store.deviceBindings["other"])
        XCTAssertNotEqual(store.profileForDevice(uid: "dac", name: "USB DAC").id, dedicated.id)
        XCTAssertFalse(store.deleteProfile(id: dedicated.id))
    }

    func testDeletedDefaultStaysDeletedUntilItsDeviceNeedsIt() {
        let store = makeStore()
        XCTAssertTrue(store.deleteProfile(id: EQProfile.ap6S15ID))
        XCTAssertNil(makeStore().profile(id: EQProfile.ap6S15ID))

        let restored = store.profileForDevice(uid: "ap6", name: "AP6")
        XCTAssertEqual(restored, .ap6S15)
    }

    func testUpdateRejectsUnknownProfile() {
        let store = makeStore()
        XCTAssertFalse(store.updateProfile(EQProfile(name: "stranger")))
        XCTAssertEqual(store.profiles.count, 3)
    }
}
