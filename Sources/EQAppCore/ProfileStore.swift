import Foundation

/// Owns every profile and the output-device bindings, and persists them as JSON.
///
/// Bindings are keyed by CoreAudio `DeviceUID`. Structural changes (create, bind,
/// rename, delete) are written immediately; `updateProfile(_:)` is debounced
/// because faders call it continuously. Call `flush()` before quitting.
@MainActor
public final class ProfileStore: ObservableObject {
    @Published public private(set) var profiles: [EQProfile]
    @Published public private(set) var deviceBindings: [String: UUID]
    /// The latest load or save problem, if any.
    @Published public private(set) var persistenceError: String?

    public let fileURL: URL

    private let saveDelay: Duration
    private var pendingSave: Task<Void, Never>?
    private var hasUnsavedChanges = false
    /// Set when an existing file couldn't be read or moved aside, so it's never overwritten.
    private var isWritingBlocked = false

    public nonisolated static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Contour", directoryHint: .isDirectory)
            .appending(path: "profiles.json", directoryHint: .notDirectory)
    }

    public init(fileURL: URL = ProfileStore.defaultFileURL, saveDelay: Duration = .milliseconds(400)) {
        self.fileURL = fileURL
        self.saveDelay = saveDelay
        profiles = EQProfile.builtIns
        deviceBindings = [:]
        load()
    }

    // MARK: - Lookup

    public func profile(id: UUID) -> EQProfile? {
        profiles.first { $0.id == id }
    }

    public var flatProfile: EQProfile {
        profile(id: EQProfile.flatID) ?? .flat
    }

    // MARK: - Device bindings

    /// Returns the profile bound to a device, auto-detecting and binding one for unseen devices.
    public func profileForDevice(uid: String, name: String) -> EQProfile {
        guard !uid.isEmpty else { return flatProfile }

        if let boundID = deviceBindings[uid], let bound = profile(id: boundID) {
            return bound
        }

        let detected: EQProfile
        if name.localizedCaseInsensitiveContains("AP6") {
            detected = restoredBuiltIn(.ap6S15)
        } else if ["MacBook", "Built-in", "Speakers"].contains(where: name.localizedCaseInsensitiveContains) {
            detected = restoredBuiltIn(.macBookSpeakers)
        } else {
            detected = EQProfile(name: uniqueName(for: name, fallback: "Output Device"))
            profiles.append(detected)
        }

        deviceBindings[uid] = detected.id
        saveNow()
        return detected
    }

    /// Assigns an existing profile to a device.
    public func bindProfile(_ profileId: UUID, toDeviceUID uid: String) {
        guard !uid.isEmpty, profile(id: profileId) != nil, deviceBindings[uid] != profileId else { return }
        deviceBindings[uid] = profileId
        saveNow()
    }

    // MARK: - CRUD

    /// Saves edits to an existing profile. Returns `false` for unknown or protected profiles.
    @discardableResult
    public func updateProfile(_ profile: EQProfile) -> Bool {
        guard !profile.isProtected,
              let index = profiles.firstIndex(where: { $0.id == profile.id })
        else { return false }

        var updated = profile
        updated.isBuiltIn = profiles[index].isBuiltIn
        guard updated != profiles[index] else { return true }
        profiles[index] = updated
        scheduleSave()
        return true
    }

    /// Creates a user profile, copying the settings of `source` or starting flat.
    @discardableResult
    public func createProfile(name: String, from source: EQProfile? = nil) -> EQProfile {
        var created = source ?? .flat
        created.id = UUID()
        created.name = uniqueName(for: name, fallback: "New Profile")
        created.isBuiltIn = false
        profiles.append(created)
        saveNow()
        return created
    }

    @discardableResult
    public func duplicateProfile(_ profile: EQProfile) -> EQProfile {
        createProfile(name: "\(profile.name) copy", from: profile)
    }

    @discardableResult
    public func renameProfile(id: UUID, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != EQProfile.flatID, !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id })
        else { return false }

        profiles[index].name = uniqueName(for: trimmed, fallback: trimmed, excluding: id)
        saveNow()
        return true
    }

    /// Deletes a profile. Devices bound to it are auto-detected again when next seen.
    @discardableResult
    public func deleteProfile(id: UUID) -> Bool {
        guard id != EQProfile.flatID, profiles.contains(where: { $0.id == id }) else { return false }
        profiles.removeAll { $0.id == id }
        deviceBindings = deviceBindings.filter { $0.value != id }
        saveNow()
        return true
    }

    /// Zeroes the curve and restores default headroom settings, keeping identity and bindings.
    @discardableResult
    public func resetProfileToFlat(id: UUID) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        var reset = EQProfile.flat
        reset.id = id
        reset.name = profiles[index].name
        reset.isBuiltIn = profiles[index].isBuiltIn
        profiles[index] = reset
        saveNow()
        return true
    }

    // MARK: - Persistence

    /// Writes any pending changes atomically.
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges, !isWritingBlocked else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let document = ProfileDocument(
                version: ProfileDocument.currentVersion,
                profiles: profiles,
                deviceBindings: deviceBindings
            )
            let data = try encoder.encode(document)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            hasUnsavedChanges = false
            persistenceError = nil
        } catch {
            persistenceError = "Couldn't save profiles: \(error.localizedDescription)"
        }
    }

    private func saveNow() {
        hasUnsavedChanges = true
        flush()
    }

    private func scheduleSave() {
        hasUnsavedChanges = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self, saveDelay] in
            do {
                try await Task.sleep(for: saveDelay)
            } catch {
                return
            }
            self?.flush()
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            isWritingBlocked = true
            persistenceError = "Couldn't read profiles: \(error.localizedDescription)"
            return
        }

        do {
            let document = try JSONDecoder().decode(ProfileDocument.self, from: data)
            var loaded = document.profiles
            if let index = loaded.firstIndex(where: { $0.id == EQProfile.flatID }) {
                loaded[index] = .flat
            } else {
                loaded.append(.flat)
            }
            profiles = loaded
            deviceBindings = document.deviceBindings
        } catch {
            preserveUnreadableFile()
        }
    }

    /// Moves a damaged file aside so the user's curves can still be recovered by hand.
    private func preserveUnreadableFile() {
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("corrupt-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: backupURL)
            persistenceError = "Profiles were unreadable and saved as \(backupURL.lastPathComponent)."
        } catch {
            isWritingBlocked = true
            persistenceError = "Profiles are unreadable: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    /// Returns the stored built-in, re-adding its factory version if it was deleted.
    private func restoredBuiltIn(_ factory: EQProfile) -> EQProfile {
        if let existing = profile(id: factory.id) { return existing }
        profiles.insert(factory, at: 0)
        return factory
    }

    private func uniqueName(for proposed: String, fallback: String, excluding id: UUID? = nil) -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let taken = Set(profiles.filter { $0.id != id }.map { $0.name.lowercased() })

        var candidate = base
        var suffix = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        return candidate
    }
}
